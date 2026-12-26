import AVKit
import ImageIO
import SwiftUI

struct OfflinePhotosView: View {
    @Environment(AppModel.self) private var app
    @AppStorage(GridMetrics.thumbnailSizeKey) private var thumbnailSize = GridMetrics.defaultSize
    let launch: OfflineLaunch
    @State private var scope = OfflinePhotoStore.Scope.photos
    @State private var photos: [OfflinePhoto]
    @State private var loadingPage = false
    @State private var hasMore: Bool
    @State private var pagingTicket = UUID()
    @State private var selected: OfflinePhoto?

    init(launch: OfflineLaunch) {
        self.launch = launch
        _photos = State(initialValue: launch.initialPage)
        _hasMore = State(initialValue: launch.initialPage.count < launch.snapshot.count)
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridMetrics.tileColumn(size: thumbnailSize)], spacing: GridMetrics.tileSpacing) {
                ForEach(photos) { photo in
                    Button { selected = photo } label: {
                        Color.clear.aspectRatio(1, contentMode: .fit)
                            .overlay {
                                OfflineArtwork(url: launch.snapshot.file(photo.imageName), maxPixelSize: 300, fills: true)
                            }
                            .mimichMediaZoom()
                            .clipped()
                            .contentShape(Rectangle())
                            .overlay(alignment: .bottomTrailing) {
                                if photo.isVideo {
                                    Image(systemName: "play.fill").padding(8).foregroundStyle(.white).shadow(radius: 3)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .mimichMediaTarget(enabled: selected == nil)
                    .accessibilityLabel(photo.isVideo ? "Open cached video" : "Open cached photo")
                }
            }
            .padding(.horizontal, GridMetrics.tileInset)
            .padding(.vertical, 15)
            if hasMore {
                Button("Show More") {
                    loadingPage = true
                    let requested = scope
                    let start = photos.count
                    let ticket = pagingTicket
                    Task {
                        let page = (try? await launch.store.page(launch.snapshot, in: requested, from: start)) ?? []
                        guard scope == requested, pagingTicket == ticket else { return }
                        photos += page
                        hasMore = page.count == OfflinePhotoStore.pageSize && photos.count < launch.snapshot.count
                        loadingPage = false
                    }
                }
                .disabled(loadingPage)
                .padding(.bottom)
            }
            if photos.isEmpty && !loadingPage {
                ContentUnavailableView("No Saved Items in This View", systemImage: "wifi.slash")
            }
        }
        .suppressHoverWhileScrolling()
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Offline Photos", systemImage: "wifi.slash").font(.headline)
                    Text("Saved \(launch.snapshot.date, format: .dateTime.month().day().hour().minute())")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Offline View", selection: $scope) {
                    ForEach(OfflinePhotoStore.Scope.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 205)
                .mimichPickerHover()
                Spacer()
                if case .launching = app.phase {
                    ProgressView("Connecting…").controlSize(.small)
                } else {
                    Button("Reconnect") { Task { await app.retryOfflineValidation() } }
                }
            }
            .padding(12)
            .background(.bar)
        }
        .task(id: scope) {
            let requested = scope
            pagingTicket = UUID()
            if requested == .photos {
                photos = launch.initialPage
                hasMore = photos.count < launch.snapshot.count
                loadingPage = false
            } else {
                loadingPage = true
                let page = (try? await launch.store.page(launch.snapshot, in: requested)) ?? []
                guard !Task.isCancelled, scope == requested else { return }
                photos = page
                hasMore = page.count == OfflinePhotoStore.pageSize && photos.count < launch.snapshot.count
                loadingPage = false
            }
        }
        .sheet(item: $selected) { photo in
            VStack(spacing: 10) {
                if let video = launch.snapshot.file(photo.playbackName) {
                    OfflinePlayback(file: video)
                } else {
                    OfflineArtwork(url: launch.snapshot.file(photo.previewName ?? photo.imageName), maxPixelSize: 1600, fills: false)
                    if photo.isVideo { Text("Playback wasn’t saved for this video.").foregroundStyle(.secondary) }
                }
                Button("Done") { selected = nil }.keyboardShortcut(.cancelAction)
            }
            .padding(12).frame(width: 640, height: 420)
        }
    }
}

private struct OfflinePlayback: View {
    let file: URL
    @State private var player: AVPlayer?

    var body: some View {
        VideoPlayer(player: player)
            .task { player = AVPlayer(url: file) }
            .onDisappear {
                player?.pause()
                player?.replaceCurrentItem(with: nil)
                player = nil
            }
    }
}

private struct OfflineArtwork: View {
    let url: URL?
    let maxPixelSize: Int
    let fills: Bool
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                TimelineTilePlaceholder()
                if let image {
                    Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: fills ? .fill : .fit)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                } else if failed || url == nil { Image(systemName: "photo").foregroundStyle(.secondary) }
            }
            .clipped()
        }
        .task(id: url) {
            image = nil
            failed = false
            guard let url else { return }
            let loaded = await OfflineArtworkDecoder.shared.image(at: url, maxPixelSize: maxPixelSize)
            guard !Task.isCancelled else { return }
            image = loaded
            failed = loaded == nil
        }
    }
}

private actor OfflineArtworkDecoder {
    static let shared = OfflineArtworkDecoder()

    func image(at url: URL, maxPixelSize: Int) -> CGImage? {
        guard !Task.isCancelled,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ] as CFDictionary)
    }
}
