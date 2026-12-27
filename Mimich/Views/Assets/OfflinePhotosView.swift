import AVKit
import SwiftUI

/// The account popover can restrict the normal grid to a manually saved snapshot.
struct SavedMediaView: View {
    let launch: AppModel.CatalogLaunch
    let saved: OfflineLaunch
    @State private var session: LibrarySession?
    @State private var scope = OfflinePhotoStore.Scope.photos

    private var source: GridSource {
        switch scope {
        case .photos: .library
        case .videos: .videos
        case .favorites: .favorites
        }
    }

    var body: some View {
        Group {
            if let session {
                AssetGridContainer(source: source, title: String(localized: "Saved Media"))
                    .environment(session)
                    .onDisappear { session.endSession() }
            } else { TimelineLoadingView() }
        }
        .toolbar {
            Picker("Offline View", selection: $scope) {
                ForEach(OfflinePhotoStore.Scope.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .mimichPickerHover()
        }
        .task {
            let services = AccountServices(catalog: launch, savedOnly: true)
            await services.catalog?.attach(saved)
            guard launch.lease.valid, !Task.isCancelled else { return }
            session = LibrarySession(services: services)
        }
    }
}

struct OfflinePlayback: View {
    let file: URL
    var autoplay = false
    var toggle = false
    var finished: (@MainActor @Sendable () -> Void)?
    @State private var player: AVPlayer?

    var body: some View {
        VideoPlayer(player: player)
            .task {
                player = AVPlayer(url: file)
                if autoplay { player?.play() }
            }
            .onChange(of: autoplay) {
                if autoplay { player?.play() } else { player?.pause() }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { event in
                if let item = event.object as? AVPlayerItem, item === player?.currentItem { finished?() }
            }
            .onChange(of: toggle) {
                if player?.timeControlStatus == .playing { player?.pause() } else { player?.play() }
            }
            .onDisappear {
                player?.pause()
                player?.replaceCurrentItem(with: nil)
                player = nil
            }
    }
}
