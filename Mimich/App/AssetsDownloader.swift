import AppKit
import Foundation

@MainActor
private final class AssetsDownloadCancellation: NSObject {
    var task: Task<Void, Never>?
    @objc func cancel() { task?.cancel() }
}

@MainActor
enum AssetsDownloader {
    static func start(ids: [String]? = nil, album: String? = nil, session: LibrarySession,
                      requireChoice: Bool = false, onQueued: () -> Void = {}) {
        guard session.services.catalog == nil, album != nil || ids?.isEmpty == false else { return }
        let key = session.services.libraryIndex?.store.downloadFolderKey
        guard let folder = DownloadFolder.destination(key: key, prompt: String(localized: "Download ZIP"),
                                                      requireChoice: requireChoice || session.lockedFolder != nil) else { return }
        if !requireChoice, session.lockedFolder == nil {
            let source: DownloadArchive
            if let album { source = .album(album) }
            else if let ids { source = .selection(ids) }
            else { return }
            let accepted = session.services.downloads.enqueueArchive(source, folder: folder) { saved, failures in
                if failures == 0, !saved.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(saved) }
            }
            if accepted { onQueued() }
            return
        }
        // Protected selections must use the current unlock's client and leave no account history.
        let scoped = folder.startAccessingSecurityScopedResource()
        let progress = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 150),
                               styleMask: [.titled], backing: .buffered, defer: false)
        progress.isReleasedWhenClosed = false
        progress.title = String(localized: "Downloading ZIP")
        let label = NSTextField(labelWithString: String(localized: "Preparing archives…"))
        label.frame = NSRect(x: 20, y: 85, width: 360, height: 24)
        let bar = NSProgressIndicator(frame: NSRect(x: 20, y: 60, width: 360, height: 16))
        bar.isIndeterminate = true
        bar.startAnimation(nil)
        progress.contentView?.addSubview(label)
        progress.contentView?.addSubview(bar)
        let cancellation = AssetsDownloadCancellation()
        let cancel = NSButton(title: String(localized: "Cancel"), target: cancellation, action: #selector(AssetsDownloadCancellation.cancel))
        cancel.frame = NSRect(x: 280, y: 15, width: 100, height: 30)
        progress.contentView?.addSubview(cancel)
        progress.center()
        progress.makeKeyAndOrderFront(nil)
        cancellation.task = Task {
            defer { cancellation.task = nil; progress.close(); if scoped { folder.stopAccessingSecurityScopedResource() } }
            var saved: [URL] = []
            do {
                let preferences: AssetsPreferences? = try? await session.client.get("users/me/preferences")
                let info = try await session.client.assetsDownloadInfo(ids: ids, album: album, archiveSize: preferences?.download.archiveSize)
                let timestamp = Date.now.formatted(.iso8601).replacingOccurrences(of: ":", with: "-")
                let baseName = album == nil ? "Mimich-Selection" : "Mimich-Album"
                var completedBytes: Int64 = 0
                for (index, archive) in info.archives.enumerated() {
                    try Task.checkCancellation()
                    let part = String(localized: "Part \(index + 1) of \(info.archives.count)")
                    label.stringValue = part
                    let previousBytes = completedBytes
                    let delegate = AssetsDownloadProgress { written, _ in
                        Task { @MainActor in
                            bar.isIndeterminate = info.totalSize <= 0
                            if info.totalSize > 0 { bar.doubleValue = min(100, Double(previousBytes + written) / Double(info.totalSize) * 100) }
                            label.stringValue = String(localized: "\(part) · \(ImmichByteCount.format(previousBytes + written)) of \(ImmichByteCount.format(info.totalSize))")
                        }
                    }
                    let file = try await DownloadDelivery.prepareArchive(ids: archive.assetIds,
                        name: "\(baseName)-\(timestamp)-\(index + 1).zip", client: session.client, folder: folder, progress: delegate)
                    saved.append(try file.publish(in: folder))
                    completedBytes += archive.size
                }
                NSWorkspace.shared.activateFileViewerSelecting(saved)
            } catch {
                if Task.isCancelled || error.isCancellation { return }
                session.handle(error)
                let alert = NSAlert()
                alert.messageText = String(localized: "Download Failed")
                alert.informativeText = error.localizedDescription + (saved.isEmpty ? "" : String(localized: " Already completed ZIP parts remain in the chosen folder."))
                alert.runModal()
            }
        }
    }
}
