import AVKit
import ImageIO
import SwiftUI

struct OfflinePhotosView: View {
    @Environment(AppModel.self) private var app
    let launch: OfflineLaunch
    @State private var additional: [OfflinePhoto] = []
    @State private var loadingPage = false
    @State private var selected: OfflinePhoto?

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 5)], spacing: 5) {
                ForEach(launch.initialPage + additional) { photo in
                    Button { selected = photo } label: {
                        OfflineArtwork(url: launch.snapshot.file(photo.imageName), maxPixelSize: 300, fills: true)
                            .frame(height: 130)
                            .clipped()
                            .overlay(alignment: .bottomTrailing) {
                                if photo.isVideo {
                                    Image(systemName: "play.fill").padding(8).foregroundStyle(.white).shadow(radius: 3)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(photo.isVideo ? "Open cached video" : "Open cached photo")
                }
            }
            .padding(15)
            let count = launch.initialPage.count + additional.count
            if count < launch.snapshot.count {
                Button("Show More") {
                    loadingPage = true
                    Task {
                        additional += (try? await launch.store.page(launch.snapshot, from: count)) ?? []
                        loadingPage = false
                    }
                }
                .disabled(loadingPage)
                .padding(.bottom)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Offline Photos", systemImage: "wifi.slash").font(.headline)
                    Text("Saved \(launch.snapshot.date, format: .dateTime.month().day().hour().minute())")
                        .font(.caption).foregroundStyle(.secondary)
                }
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
        .sheet(item: $selected) { photo in
            VStack(spacing: 10) {
                if let video = launch.snapshot.file(photo.playbackName) {
                    OfflinePlayback(file: video)
                } else {
                    OfflineArtwork(url: launch.snapshot.file(photo.imageName), maxPixelSize: 1600, fills: false)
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

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Rectangle().fill(.quaternary)
                if let image {
                    Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: fills ? .fill : .fit)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                } else { Image(systemName: "photo").foregroundStyle(.secondary) }
            }
            .clipped()
        }
        .task(id: url) {
            guard let url else { return }
            image = await OfflineArtworkDecoder.shared.image(at: url, maxPixelSize: maxPixelSize)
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
