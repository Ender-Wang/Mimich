import AppKit

/// Original quality is independent of the account's normal download quality.
@MainActor
enum Exporter {
    static func isRestricted(_ ids: [String], from model: AssetGridModel, session: LibrarySession) -> Bool {
        model.source == .locked || model.source == .trash || model.isTrashPreview ||
            session.lockedFolder != nil || ids.contains { id in
                guard let item = model.item(id) else { return false }
                return item.isTrashed || item.visibility == "hidden" || item.visibility == "locked"
            }
    }

    static func exportOriginals(_ ids: [String], from model: AssetGridModel, session: LibrarySession?) {
        guard let session, session.services.catalog == nil, !ids.isEmpty else { return }
        let queue = session.services.downloads
        let restricted = isRestricted(ids, from: model, session: session)
        let key = session.services.libraryIndex?.store.downloadFolderKey
        guard let folder = DownloadFolder.destination(key: key, prompt: String(localized: "Export Originals"),
                                                      requireChoice: restricted || ids.contains { model.item($0) == nil }),
              !queue.stopped else { return }

        if !restricted {
            let requests = ids.map { DownloadRequest(asset: $0, quality: .original, motionID: model.item($0)?.livePhotoVideoID) }
            if queue.enqueue(requests, folder: folder, onFinish: finished) {
                model.didQueueDownload(ids)
            }
            return
        }

        // Never persist protected asset IDs, filenames or destinations in ordinary download history.
        Task {
            var saved: [URL] = []
            var failures = 0
            for id in ids {
                do {
                    let asset = try await session.client.asset(id)
                    if asset.type == .image, let motionID = asset.livePhotoVideoId, !asset.isTrashed, asset.visibility != "locked" {
                        let request = DownloadRequest(asset: id, quality: .original, motionID: motionID)
                        let package = try await DownloadDelivery.prepare(request, client: session.client, store: nil, owner: nil,
                                                                         folder: folder, progress: AssetsDownloadProgress { _, _ in }) { _ in }
                        saved.append(try package.publish(in: folder))
                        continue
                    }
                    let (temp, response) = try await session.client.download(for: session.client.originalRequest(id))
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else { failures += 1; continue }
                    let destination = uniqueURL(in: folder, name: asset.originalFileName)
                    try FileManager.default.moveItem(at: temp, to: destination)
                    saved.append(destination)
                } catch {
                    session.handle(error)
                    failures += 1
                }
            }
            finished(saved, failures)
            if failures > 0 {
                let alert = NSAlert()
                alert.messageText = String(localized: "\(failures) items couldn't be exported.")
                alert.runModal()
            }
        }
    }

    private static func finished(_ saved: [URL], _ failures: Int) {
        if !saved.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(saved) }
        Task {
            await SystemNotifier.completed(title: String(localized: "Export Finished"), body: String(localized: "\(saved.count) files exported; \(failures) failed."))
        }
    }

    private static func uniqueURL(in folder: URL, name: String) -> URL {
        var url = folder.appendingPathComponent(name)
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var n = 1
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) (\(n))").appendingPathExtension(ext)
            n += 1
        }
        return url
    }
}
