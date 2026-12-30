import AppKit
import AVFoundation
import Foundation
import CryptoKit
import ImageIO
import Synchronization

private struct LivePair {
    let still: Data
    let movie: Data

    // Attach the same content identifier to the tiny test image and movie without using a Photos library.
    static func make(in root: URL) async throws -> Self {
        let id = UUID().uuidString
        let source = root.appending(path: "source.mov")
        let output = root.appending(path: "paired.mov")
        try MediaFixture.movie.write(to: source)
        let item = AVMutableMetadataItem()
        item.identifier = .quickTimeMetadataContentIdentifier
        item.value = id as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        let session = AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetPassthrough)!
        session.metadata = [item]
        try await session.export(to: output, as: .mov)
        let image = CGImageSourceCreateWithData(DownloadProtocol.png as CFData, nil)!
        let still = NSMutableData()
        let destination = CGImageDestinationCreateWithData(still, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, CGImageSourceCreateImageAtIndex(image, 0, nil)!,
                                   [kCGImagePropertyMakerAppleDictionary: ["17": id]] as CFDictionary)
        precondition(CGImageDestinationFinalize(destination))
        return Self(still: still as Data, movie: try Data(contentsOf: output))
    }
}

private final class DownloadProtocol: URLProtocol, @unchecked Sendable {
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
    static let paths = Mutex<[String]>([])
    static let ranges = Mutex<[String: [Int]]>([:])
    static let content = Data(repeating: 42, count: 512 * 1024) + Data(repeating: 17, count: 123456)
    static let finishMovie = DispatchSemaphore(value: 0)
    static let finishPart = DispatchSemaphore(value: 0)
    static let zip = Data(base64Encoded: "UEsDBBQAAAAAAASmnl0y0U14BAAAAAQAAAAFAAAAYS50eHRUZXN0UEsBAhQDFAAAAAAABKaeXTLRTXgEAAAABAAAAAUAAAAAAAAAAAAAAIABAAAAAGEudHh0UEsFBgAAAAABAAEAMwAAACcAAAAAAA==")!
    static let live = Mutex<LivePair?>(nil)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let id = url.pathComponents[2]
        let reads = Self.paths.withLock { paths in
            paths.append(url.path)
            return paths.count { $0 == url.path }
        }
        if url.path.hasPrefix("/download/") || url.path == "/users/me/preferences" {
            serveArchive(url, reads: reads)
            return
        }
        let media = url.lastPathComponent != id
        if media && id.hasPrefix("range-") {
            serveRange(url, id: id)
            return
        }
        let movie = id == "video" || id == "invalid-video" || id == "motion"
        let same = request.value(forHTTPHeaderField: "If-None-Match") == "\"current\""
        var body: [String: Any] = [
            "id": id, "ownerId": "user", "type": movie ? "VIDEO" : "IMAGE",
            "originalFileName": movie ? "Clip.mov" : "Photo.png",
            "fileCreatedAt": "", "localDateTime": "", "updatedAt": "v1",
            "isFavorite": false, "isTrashed": id == "revoked" && reads > 1, "visibility": "timeline"
        ]
        let pair = Self.live.withLock { $0 }
        if id.hasPrefix("range-") {
            body["originalFileName"] = id + ".jpg"
            body["checksum"] = Data(Insecure.SHA1.hash(data: Self.content)).base64EncodedString()
        }
        if id == "motion" { body["visibility"] = "hidden" }
        if ["live", "invalid-live", "changed-live"].contains(id) {
            body["livePhotoVideoId"] = "motion"
            body["originalFileName"] = "Live.jpg"
            if id == "changed-live", reads > 1 { body["updatedAt"] = "v2" }
        }
        let bytes: Data
        if !media { bytes = try! JSONSerialization.data(withJSONObject: body) }
        else if id == "motion" { bytes = pair!.movie }
        else if (id == "live" || id == "changed-live") && url.lastPathComponent == "original" { bytes = pair!.still }
        else { bytes = movie && id != "invalid-video" ? MediaFixture.movie : Self.png }
        let responseURL = id == "fallback" && media
            ? URL(string: "https://download.invalid/assets/fallback/thumbnail?size=preview")! : url
        let mime = movie ? "video/quicktime" : (bytes == pair?.still ? "image/jpeg" : "image/png")
        let response = HTTPURLResponse(url: responseURL, statusCode: same ? 304 : 200, httpVersion: nil,
                                       headerFields: ["Content-Type": media ? mime : "application/json",
                                                      "Content-Length": same ? "0" : String(bytes.count)])!
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if id == "video" && url.lastPathComponent == "original" {
            let middle = bytes.count / 2
            client!.urlProtocol(self, didLoad: bytes.prefix(middle))
            _ = Self.finishMovie.wait(timeout: .now() + 3)
            client!.urlProtocol(self, didLoad: bytes.suffix(bytes.count - middle))
        } else if !same { client!.urlProtocol(self, didLoad: bytes) }
        client!.urlProtocolDidFinishLoading(self)
    }
}

private extension DownloadProtocol {
    func serveRange(_ url: URL, id: String) {
        let range = request.value(forHTTPHeaderField: "Range")!
        let start = Int(range.dropFirst(6).split(separator: "-")[0])!
        let reads = Self.ranges.withLock { seen in
            seen[id, default: []].append(start)
            return seen[id]!.count
        }
        let date = "Mon, 07 Dec 2026 15:16:33 GMT"
        let condition = request.value(forHTTPHeaderField: "If-Range")
        precondition(condition == (start == 0 ? nil : date))
        if reads == 2 {
            if id == "range-whole" {
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
                    "Content-Type": "image/jpeg", "Content-Length": String(Self.content.count)
                ])!
                client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client!.urlProtocol(self, didLoad: Self.content)
                client!.urlProtocolDidFinishLoading(self)
                return
            }
            if id == "range-pause" || id == "range-cancel" { return }
            if id == "range-loss" || id == "range-corrupt" {
                client!.urlProtocol(self, didFailWithError: NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost))
                return
            }
        }
        let end = min(Int(range.split(separator: "-").last!)!, Self.content.count - 1)
        let bytes = Self.content[start...end]
        let advertised = id == "range-invalid" && start > 0 ? 0 : start
        let tag = id == "range-changed" && start > 0 ? "new" : "old"
        let headers = ["ETag": "W/\"\(tag)\"", "Last-Modified": date,
                       "Content-Range": "bytes \(advertised)-\(end)/\(Self.content.count)",
                       "Content-Type": "image/jpeg", "Content-Length": String(bytes.count)]
        let response = HTTPURLResponse(url: url, statusCode: 206, httpVersion: nil, headerFields: headers)!
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: Data(bytes))
        client!.urlProtocolDidFinishLoading(self)
    }

    func serveArchive(_ url: URL, reads: Int) {
        var headers = ["Content-Type": "application/json"]
        let bytes: Data
        switch url.lastPathComponent {
        case "preferences":
            bytes = Data(#"{"download":{"archiveSize":4096}}"#.utf8)
        case "info":
            precondition(request.httpMethod == "POST")
            bytes = reads == 1
                ? Data(#"{"archives":[{"assetIds":["a"],"size":4},{"assetIds":["b"],"size":4}],"totalSize":8}"#.utf8)
                : Data(#"{"archives":[{"assetIds":["c"],"size":4}],"totalSize":4}"#.utf8)
        default:
            precondition(request.httpMethod == "POST")
            let payload = try! JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            let expected = reads == 1 ? "a" : reads == 5 ? "c" : "b"
            precondition(payload["assetIds"] as? [String] == [expected])
            precondition((payload["archiveName"] as? String)?.hasPrefix(reads == 5 ? "Mimich-Album-" : "Mimich-Selection-") == true)
            headers = ["Content-Type": "application/zip"]
            // Cancel part two, then simulate a truncated response on its first retry.
            bytes = reads == 3 ? Self.zip.dropLast(10) : Self.zip
            if reads == 2 { headers["Content-Length"] = String(bytes.count) }
            if reads == 5 { headers["Content-Disposition"] = "attachment; filename=Album.zip" }
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if url.lastPathComponent == "archive", reads == 2 {
            client!.urlProtocol(self, didLoad: bytes.prefix(40))
            _ = Self.finishPart.wait(timeout: .now() + 3)
            client!.urlProtocol(self, didLoad: bytes.dropFirst(40))
        } else { client!.urlProtocol(self, didLoad: bytes) }
        client!.urlProtocolDidFinishLoading(self)
    }
}

@main struct DownloadChecks {
    @MainActor static func main() async throws {
        let url = URL(string: "https://download.invalid")!
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DownloadProtocol.self]
        let client = ImmichClient(serverURL: url, apiURL: url, credential: nil, session: URLSession(configuration: config))
        defer { client.invalidateSession() }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let folder = root.appending(path: "Exports")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let existing = folder.appending(path: "Photo.png")
        try Data([42]).write(to: existing)
        let store = LibraryIndexStore(authorization: UUID(), account: "a", owner: "user", base: root,
                                      mediaSpace: { _ in (40 * MediaBudget.gb, 20 * MediaBudget.gb) })
        defer {
            for direction in ["uploads", "downloads"] {
                UserDefaults.standard.removeObject(forKey: store.downloadFolderKey + "." + direction)
            }
        }
        precondition(store.transferLimit(.uploads) == 2 && store.transferLimit(.downloads) == 2)
        store.saveTransferLimit(50, for: .downloads)
        store.saveTransferLimit(17, for: .uploads)
        precondition(store.transferLimit(.downloads) == 50 && store.transferLimit(.uploads) == 17)
        let wide = DownloadQueue(client: client, store: nil, owner: nil, limit: 0)
        precondition(wide.limit == 1)
        wide.setLimit(100)
        wide.enqueue(Array(repeating: .init(asset: "photo", quality: .original), count: 51), folder: folder)
        precondition(wide.items.count { $0.state == .running } == 50 && wide.items.last?.state == .waiting)
        wide.cancel()
        precondition(wide.pending == 0)
        let lease = IndexLease()
        let rows = ["local", "conditional", "stale"].map {
            IndexedAsset(id: $0, owner: "user", video: false, favorite: false, ratio: 1, projection: "unknown",
                         serverRevision: $0 == "conditional" ? nil : $0 == "local" ? "v1" : "v0")
        }
        try await store.publish(.library, units: [.init(key: "2026-12", rows: rows)], lease: lease)
        for candidate in try await store.mediaPage(after: nil) {
            let written = try await store.publishMedia(candidate, image: MediaImage(DownloadProtocol.png),
                                                       validator: "\"current\"", lease: lease)
            precondition(written)
        }
        let queue = DownloadQueue(client: client, store: store, owner: "user")
        queue.enqueue(rows.map { DownloadRequest(asset: $0.id, quality: .thumbnail) } + [
            .init(asset: "local", quality: .original), .init(asset: "fallback", quality: .full),
            .init(asset: "revoked", quality: .original), .init(asset: "invalid-video", quality: .playback),
            .init(asset: "video", quality: .playback)
        ], folder: folder)
        queue.togglePause()
        queue.cancel(queue.items.last!.id)
        precondition(queue.paused && queue.items.last?.state == .cancelled)
        queue.retry(queue.items.last!.id)
        queue.togglePause()
        for _ in 0..<500 where queue.pending > 0 { try await Task.sleep(for: .milliseconds(20)) }
        precondition(queue.pending == 0 && queue.failed == 3)
        precondition(queue.successfulRuns == 0)
        precondition(queue.items[6].state == .failed)
        precondition(queue.items.filter(\.cached).compactMap(\.request?.asset) == ["local", "conditional"])
        precondition(queue.items[4].state == .failed && queue.items[5].state == .failed)
        precondition(queue.items.last?.name == "Clip.mov")
        let paths = DownloadProtocol.paths.withLock { $0 }
        precondition(!paths.contains("/assets/local/thumbnail") && paths.contains("/assets/local/original"))
        precondition(paths.contains("/assets/stale/thumbnail"))
        try await store.clearMedia()
        let files = try fm.contentsOfDirectory(atPath: folder.path)
        precondition(files.count == 6 && files.contains("Photo (1).png"))
        precondition((try? Data(contentsOf: existing)) == Data([42]))
        precondition((try? Data(contentsOf: folder.appending(path: "Photo (1).png"))) == DownloadProtocol.png)
        queue.enqueue([.init(asset: "local", quality: .original)], folder: folder)
        queue.stop()
        let restored = DownloadQueue(client: client, store: store, owner: "user")
        precondition(restored.failed == 4 && restored.pending == 0)
        restored.retry(restored.items.last!.id)
        for _ in 0..<200 where restored.pending > 0 { try await Task.sleep(for: .milliseconds(20)) }
        precondition(restored.items.last?.state == .saved)
        precondition(restored.successfulRuns == 1)
        let other = LibraryIndexStore(authorization: UUID(), account: "b", owner: "other", base: root)
        precondition(DownloadQueue(client: client, store: other, owner: "other").items.isEmpty)
        try await checkOriginalExport(client: client, store: other, folder: root)
        let pair = try await LivePair.make(in: root)
        DownloadProtocol.live.withLock { $0 = pair }
        let liveFolder = root.appending(path: "Live")
        try fm.createDirectory(at: liveFolder, withIntermediateDirectories: true)
        restored.enqueue([
            .init(asset: "motion", quality: .original),
            .init(asset: "live", quality: .original, motionID: "wrong"),
            .init(asset: "invalid-live", quality: .original),
            .init(asset: "changed-live", quality: .original),
            .init(asset: "live", quality: .original, motionID: "motion"),
            .init(asset: "live", quality: .original)
        ], folder: liveFolder)
        for _ in 0..<200 where restored.pending > 0 { try await Task.sleep(for: .milliseconds(20)) }
        precondition(restored.items.suffix(6).map(\.state) == [.failed, .failed, .failed, .failed, .saved, .saved])
        precondition(restored.items.suffix(4).first?.error == DownloadIssue.invalidLivePhoto.message)
        precondition(restored.items.suffix(3).first?.error == DownloadIssue.changed.message)
        precondition(restored.successfulRuns == 1)
        let names = try fm.contentsOfDirectory(atPath: liveFolder.path).sorted()
        precondition(names == ["Live (1).pvt", "Live.pvt"])
        let package = liveFolder.appending(path: "Live.pvt")
        precondition(NSWorkspace.shared.isFilePackage(atPath: package.path))
        precondition((try? Data(contentsOf: package.appending(path: "Live.jpg"))) == pair.still)
        precondition((try? Data(contentsOf: package.appending(path: "Live.mov"))) == pair.movie)
        let metadata = try Data(contentsOf: package.appending(path: "metadata.plist"))
        let plist = try PropertyListDecoder().decode([String: String].self, from: metadata)
        precondition(plist["PFVideoComplementMetadataVersionKey"] == "1")
        let count = DownloadProtocol.paths.withLock { $0.count }
        restored.enqueue([.thumbnail, .preview, .full].map { DownloadRequest(asset: "live", quality: $0) }, folder: liveFolder)
        for _ in 0..<200 where restored.pending > 0 { try await Task.sleep(for: .milliseconds(20)) }
        precondition(restored.items.suffix(3).allSatisfy { $0.state == .saved && $0.name.hasSuffix(".png") })
        precondition(DownloadProtocol.paths.withLock { !$0.dropFirst(count).contains(where: { $0.hasPrefix("/assets/motion") }) })
        restored.remove(["motion"])
        precondition(restored.items.allSatisfy { $0.request?.motionID != "motion" })
        restored.clear()
        precondition(!fm.fileExists(atPath: store.downloadHistoryURL.path))
        precondition(fm.fileExists(atPath: existing.path))
        try await checkArchives(client: client, store: store, folder: root.appending(path: "Archives"))
        try await checkRecovery(client: client, store: store, folder: root.appending(path: "Ranges"))
        print("Download checks passed")
    }

    @MainActor private static func checkRecovery(client: ImmichClient, store: LibraryIndexStore, folder: URL) async throws {
        var rate = TransferRate()
        let start = ContinuousClock.now
        rate.record(100, at: start)
        rate.record(300, at: start + .seconds(1))
        rate.record(300, at: start + .seconds(1))
        precondition(rate.perSecond == 200)
        rate.record(400, at: start + .seconds(7))
        precondition(rate.perSecond == nil)

        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let queue = DownloadQueue(client: client, store: store, owner: "user")
        let names = ["range-pause", "range-cancel", "range-loss", "range-changed", "range-invalid", "range-corrupt"]
        queue.enqueue(names.map { DownloadRequest(asset: $0, quality: .original) }, folder: folder)
        precondition(queue.items.map(\.state) == [.running, .running, .waiting, .waiting, .waiting, .waiting])
        for _ in 0..<300 where DownloadProtocol.ranges.withLock({ $0["range-cancel"]?.count != 2 || $0["range-pause"]?.count != 2 }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        queue.togglePause()
        precondition(queue.items.allSatisfy { $0.state == .waiting })
        precondition(queue.items.prefix(2).allSatisfy { $0.canResume == true && $0.received == 524288 })
        precondition(queue.pausedProgress.count == 2)
        for item in queue.items.prefix(2) {
            let frozen = queue.pausedProgress[item.id]
            precondition(frozen?.received == 524288 && frozen?.total == Int64(DownloadProtocol.content.count))
        }
        let reopened = DownloadQueue(client: client, store: store, owner: "user")
        precondition(reopened.pausedProgress.isEmpty && reopened.items[0].state == .failed)
        precondition(reopened.items[0].received == 524288 && reopened.items[0].canResume == true)
        reopened.stop()
        queue.cancel(queue.items[1].id)
        precondition(queue.pausedProgress.count == 1 && queue.pausedProgress[queue.items[1].id] == nil)
        queue.togglePause()
        precondition(queue.pausedProgress.isEmpty)
        for _ in 0..<300 where queue.pending > 0 { try await Task.sleep(for: .milliseconds(10)) }
        precondition(queue.items.map(\.state) == [.saved, .cancelled, .failed, .failed, .failed, .failed])
        precondition(queue.items[2].canResume == true && queue.items[2].received == 524288)
        precondition(queue.items[2].error == String(localized: "Connection lost. Try again when you’re back online."))
        precondition(queue.items[3...4].allSatisfy { $0.restartRequired == true && $0.canResume == false })
        precondition((try? fm.contentsOfDirectory(atPath: folder.path)) == ["range-pause.jpg"])
        let corrupt = store.downloadPartials.appending(component: queue.items[5].id.uuidString).appending(component: "data")
        try Data(repeating: 0, count: 524288).write(to: corrupt)
        queue.stop()
        let restored = DownloadQueue(client: client, store: store, owner: "user")
        precondition(restored.items[2].canResume == true && restored.items[2].received == 524288)
        restored.retry(restored.items[2].id)
        precondition(restored.items[2].state == .running && restored.items[2].error == nil && restored.items[2].finishedAt == nil)
        restored.retry(restored.items[5].id)
        for _ in 0..<300 where restored.pending > 0 { try await Task.sleep(for: .milliseconds(10)) }
        precondition(restored.items[5].restartRequired == true && restored.items[5].canResume == false)
        precondition(DownloadProtocol.ranges.withLock { $0["range-corrupt"] } == [0, 524288])
        for id in ["range-loss", "range-pause"] {
            precondition(DownloadProtocol.ranges.withLock { $0[id] } == [0, 524288, 524288])
            precondition((try? Data(contentsOf: folder.appending(component: id + ".jpg"))) == DownloadProtocol.content)
        }
        precondition((try? fm.contentsOfDirectory(atPath: store.downloadPartials.path)) == [])
        restored.clear()
        restored.enqueue([.init(asset: "range-whole", quality: .original)], folder: folder)
        for _ in 0..<300 where restored.pending > 0 { try await Task.sleep(for: .milliseconds(10)) }
        precondition(restored.items.first?.state == .saved)
        precondition(DownloadProtocol.ranges.withLock { $0["range-whole"] } == [0, 524288])
        precondition((try? Data(contentsOf: folder.appending(component: "range-whole.jpg"))) == DownloadProtocol.content)
        restored.clear()
        var callbacks = 0
        restored.setLimit(1)
        restored.enqueue(Array(repeating: .init(asset: "photo", quality: .original), count: 4), folder: folder) { urls, failures in
            precondition(Set(urls).count == 4 && failures == 0)
            callbacks += 1
        }
        precondition(restored.items.count { $0.state == .running } == 1)
        restored.setLimit(3)
        precondition(restored.items.count { $0.state == .running } == 3)
        restored.setLimit(1)
        precondition(restored.items.count { $0.state == .running } == 3)
        for _ in 0..<300 where restored.pending > 0 { try await Task.sleep(for: .milliseconds(10)) }
        precondition(callbacks == 1 && restored.items.allSatisfy { $0.state == .saved })
        restored.clear()
    }

    @MainActor private static func checkArchives(client: ImmichClient, store: LibraryIndexStore, folder: URL) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let queue = DownloadQueue(client: client, store: store, owner: "user", limit: 1)
        queue.togglePause()
        let emptyFiles = queue.enqueue([], folder: folder)
        let emptyZip = queue.enqueueArchive(.selection([]), folder: folder)
        precondition(!emptyFiles && !emptyZip && queue.items.isEmpty)
        let acceptedZip = queue.enqueueArchive(.selection(["a", "b"]), folder: folder) { _, _ in
            preconditionFailure("Cancelled ZIP revealed files")
        }
        let first = queue.items[0].id
        let acceptedFile = queue.enqueue([DownloadRequest(asset: "photo", quality: .original)], folder: folder)
        precondition(acceptedZip && acceptedFile && queue.items.map(\.state) == [.waiting, .waiting])
        queue.togglePause()
        for _ in 0..<200 where queue.items.count < 3 || queue.items[1].received == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(queue.items.map(\.state) == [.saved, .running, .waiting])
        precondition(queue.items[0].id == first && queue.items[0].name.hasPrefix("Mimich-Selection-"))
        precondition(queue.items[1].received == 40 && queue.items[1].total == Int64(DownloadProtocol.zip.count))
        let part = queue.items[1]
        guard case .part(["b"], 2, 2) = part.archive else { preconditionFailure("Wrong archive part") }
        let interrupted = DownloadQueue(client: client, store: store, owner: "user")
        precondition(interrupted.items.map(\.state) == [.saved, .failed, .failed])
        precondition(interrupted.items[1].restartRequired == true)
        queue.togglePause()
        precondition(queue.pausedProgress[part.id]?.received == 40 && queue.pausedProgress[part.id]?.total == part.total)
        precondition(queue.items[1].received == 0 && queue.items[1].canResume == false)
        precondition(queue.pausedProgress[queue.items[2].id] == nil)
        queue.cancel(waitingOnly: true)
        precondition(queue.pausedProgress[part.id] != nil && queue.items[2].state == .cancelled)
        queue.retry(queue.items[2].id)
        queue.cancel(part.id)
        queue.togglePause()
        DownloadProtocol.finishPart.signal()
        for _ in 0..<200 where queue.pending > 0 { try await Task.sleep(for: .milliseconds(10)) }
        precondition(queue.items.map(\.state) == [.saved, .cancelled, .saved])
        queue.retry(part.id)
        for _ in 0..<200 where queue.pending > 0 { try await Task.sleep(for: .milliseconds(10)) }
        precondition(queue.items[1].state == .failed && !FileManager.default.fileExists(atPath: folder.appending(path: part.name).path))
        let restored = DownloadQueue(client: client, store: store, owner: "user")
        restored.retry(part.id)
        for _ in 0..<200 where restored.pending > 0 { try await Task.sleep(for: .milliseconds(10)) }
        precondition(restored.items.allSatisfy { $0.state == .saved })
        precondition(DownloadProtocol.paths.withLock { $0.count { $0 == "/download/info" } == 1 })
        precondition(DownloadProtocol.paths.withLock { $0.count { $0 == "/download/archive" } == 4 })
        for item in restored.items.prefix(2) {
            precondition(!item.cached && (try? Data(contentsOf: folder.appending(path: item.name))) == DownloadProtocol.zip)
        }
        let existing = folder.appending(path: "Album.zip")
        try Data([42]).write(to: existing)
        var revealed: [URL] = []
        restored.enqueueArchive(.album("album"), folder: folder) { urls, failures in
            precondition(failures == 0)
            revealed = urls
        }
        for _ in 0..<200 where restored.pending > 0 { try await Task.sleep(for: .milliseconds(10)) }
        precondition(revealed == [folder.appending(path: "Album (1).zip")])
        precondition((try? Data(contentsOf: existing)) == Data([42]))
        restored.remove(["b"])
        precondition(restored.items.count == 3 && !restored.items.contains { $0.id == part.id })
        restored.clear()
        precondition((try? Data(contentsOf: revealed[0])) == DownloadProtocol.zip)
        restored.stop()
        let stoppedFile = restored.enqueue([DownloadRequest(asset: "photo", quality: .original)], folder: folder)
        let stoppedZip = restored.enqueueArchive(.selection(["a", "b"]), folder: folder)
        precondition(!stoppedFile && !stoppedZip && restored.items.isEmpty)
    }

    @MainActor private static func checkOriginalExport(client: ImmichClient, store: LibraryIndexStore, folder: URL) async throws {
        let queue = DownloadQueue(client: client, store: store, owner: "user", limit: 1)
        let original = DownloadRequest(asset: "video", quality: .original)
        var revealed: [URL] = []
        queue.enqueue([.init(asset: "photo", quality: .original), original], folder: folder) { urls, failures in
            precondition(failures == 0 && revealed.isEmpty)
            revealed = urls
        }
        for _ in 0..<200 where queue.items.first?.state != .saved { try await Task.sleep(for: .milliseconds(10)) }
        precondition(queue.items.first?.state == .saved)
        queue.removeHistory(queue.items[0].id)
        precondition(queue.pending == 1 && queue.items.first?.state == .running)
        for _ in 0..<100 where queue.items.first?.received == 0 { try await Task.sleep(for: .milliseconds(20)) }
        precondition(queue.items.first?.received == Int64(MediaFixture.movie.count / 2))
        precondition(queue.items.first?.total == Int64(MediaFixture.movie.count))
        precondition(queue.items.first?.state == .running && revealed.isEmpty)
        let interrupted = DownloadQueue(client: client, store: store, owner: "user")
        precondition(interrupted.items.first?.name == "Clip.mov" && interrupted.items.first?.state == .failed)
        queue.removeHistory(queue.items[0].id)
        precondition(queue.pending == 1)
        queue.enqueue([original], folder: folder)
        queue.cancel(waitingOnly: true)
        precondition(queue.items.map(\.state) == [.running, .cancelled])
        precondition(queue.items.first?.finishedAt == nil && queue.items.last?.finishedAt != nil)
        DownloadProtocol.finishMovie.signal()
        for _ in 0..<200 where queue.pending > 0 { try await Task.sleep(for: .milliseconds(20)) }
        let output = folder.appending(path: "Clip.mov")
        precondition(revealed == [folder.appending(path: "Photo.png"), output] && queue.successfulRuns == 1)
        precondition((try? Data(contentsOf: output)) == MediaFixture.movie)
        let restored = DownloadQueue(client: client, store: store, owner: "user")
        precondition(restored.items.first?.state == .saved && restored.items.first?.name == "Clip.mov")
        precondition(restored.items.first?.received == Int64(MediaFixture.movie.count))
        precondition(restored.items.first?.finishedAt != nil)
        precondition(restored.items.first?.finishedAt == queue.items.first?.finishedAt)
        precondition(restored.items.last?.state == .cancelled)
        restored.removeHistory(restored.items[0].id)
        let reopened = DownloadQueue(client: client, store: store, owner: "user")
        precondition(reopened.items.count == 1 && reopened.items.first?.state == .cancelled)
        precondition((try? Data(contentsOf: output)) == MediaFixture.movie)
        restored.retry(restored.items.last!.id)
        precondition(restored.items.last?.finishedAt == nil)
        restored.cancel()
        queue.enqueue([original], folder: folder) { _, _ in preconditionFailure("Cancelled export revealed files") }
        queue.cancel()
        precondition(queue.items.last?.state == .cancelled)
    }
}
