import AVKit
import SwiftUI

/// The library window owns the active PiP player while its inline viewer is absent.
extension VideoPlayerView.Coordinator: WindowPictureInPicture, @preconcurrency AVPlayerViewPictureInPictureDelegate {
    var restoring: Bool { restoreCompletion != nil }

    func playerViewShouldAutomaticallyDismissAtPicture(inPictureStart playerView: AVPlayerView) -> Bool { false }

    func playerViewWillStartPicture(inPicture playerView: AVPlayerView) {
        guard let session else { return }
        if session.pictureInPicture !== self { session.pictureInPicture?.stopPictureInPicture() }
        session.pictureInPicture = self
        if let window = playerView.window {
            NotificationCenter.default.addObserver(self, selector: #selector(windowClosing),
                                                   name: NSWindow.willCloseNotification, object: window)
        }
    }

    func playerView(_ playerView: AVPlayerView, failedToStartPictureInPictureWithError error: Error) {
        stopPictureInPicture()
    }

    func playerViewDidStopPicture(inPicture playerView: AVPlayerView) {
        stopPictureInPicture()
    }

    @objc private func windowClosing(_ notification: Notification) { stopPictureInPicture() }

    func stopPictureInPicture() {
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
        if session?.pictureInPicture === self { session?.pictureInPicture = nil }
        finishRestore(false)
        // A restored player belongs to the viewer again. Only a detached player needs teardown.
        guard let view = detachedView else { return }
        detachedView = nil
        view.pictureInPictureDelegate = nil
        view.player?.pause()
        stop()
        view.player = nil
        traceLifecycle("videoDetached")
    }

    func playerView(_ playerView: AVPlayerView,
                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping @Sendable (Bool) -> Void) {
        guard let session, session.pictureInPicture === self, let grid,
              grid.item(assetID) != nil else { completion(false); return }
        session.macWindow?.makeKeyAndOrderFront(nil)
        if detachedView == nil, navigation?.item == route {
            completion(canRestore(to: playerView))
            return
        }

        finishRestore(false)
        restoreCompletion = { [weak self, weak playerView] appeared in
            guard let self, let playerView else { completion(false); return }
            completion(appeared && canRestore(to: playerView))
        }
        // A detail page can disappear while PiP is open. Always answer AVKit if it can't be restored.
        restoreTimeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.finishRestore(false)
        }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let alreadyMounted = detachedView == nil
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) {
            if let route { navigation?.select(route) }
            grid.open(assetID)
        } completion: {
            if alreadyMounted { self.viewerDidAppear() }
        }
    }

    private func canRestore(to view: AVPlayerView) -> Bool {
        session?.pictureInPicture === self && grid?.viewerID == assetID && navigation?.item == route &&
            detachedView == nil && view.window != nil && !view.isHiddenOrHasHiddenAncestor && !view.visibleRect.isEmpty
    }

    func viewerDidAppear() {
        finishRestore(grid?.viewerID == assetID)
    }

    private func finishRestore(_ restored: Bool) {
        restoreTimeout?.cancel()
        restoreTimeout = nil
        let completion = restoreCompletion
        restoreCompletion = nil
        completion?(restored)
    }
}
