import Foundation
import SQLite3
import Synchronization

@MainActor final class AccountServices {
    let pipeline = ImagePipeline()
    func handle(_ error: Error) { preconditionFailure("Unexpected authorization failure") }
}

final class ImagePipeline: Sendable {
    func evict(ids: [String]) {}
    func evictDecoded(ids: [String]) async {}
}

private final class MediaProtocol: URLProtocol, @unchecked Sendable {
    static let requests = Mutex<[String]>([])
    // A single gray 16x16 MJPEG frame in a QuickTime container.
    static let movie = Data(base64Encoded: """
        AAAAFGZ0eXBxdCAgAAACAHF0ICAAAAAId2lkZQAAANJtZGF0/9j/4AAQSkZJRgABAgAAAQABAAD/2wBDAAgEBAQE
        BAUFBQUFBQYGBgYGBgYGBgYGBgYHBwcICAgHBwcGBgcHCAgICAkJCQgICAgJCQoKCgwMCwsODg4RERT/xABKAAEA
        AAAAAAAAAAAAAAAAAAAAAQEAAAAAAAAAAAAAAAAAAAAAEAEAAAAAAAAAAAAAAAAAAAAAEQEAAAAAAAAAAAAAAAAA
        AAAA/8AAEQgAEAAQAwEiAAIRAAMRAP/aAAwDAQACEQMRAD8AAA//2QAAAqFtb292AAAAbG12aGQAAAAAAAAAAAAA
        AAAAAAPoAAAD6AABAAABAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAA
        AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACAAACLXRyYWsAAABcdGtoZAAAAAMAAAAAAAAAAAAAAAEAAAAAAAAD6AAA
        AAAAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAEAAAABAAAAAAACRlZHRz
        AAAAHGVsc3QAAAAAAAAAAQAAA+gAAAAAAAEAAAAAAaVtZGlhAAAAIG1kaGQAAAAAAAAAAAAAAAAAAEAAAABAAH//
        AAAAAAAtaGRscgAAAABtaGxydmlkZQAAAAAAAAAAAAAAAAxWaWRlb0hhbmRsZXIAAAFQbWluZgAAABR2bWhkAAAA
        AQAAAAAAAAAAAAAALGhkbHIAAAAAZGhscnVybCAAAAAAAAAAAAAAAAALRGF0YUhhbmRsZXIAAAAkZGluZgAAABxk
        cmVmAAAAAAAAAAEAAAAMdXJsIAAAAAEAAADkc3RibAAAAIBzdHNkAAAAAAAAAAEAAABwanBlZwAAAAAAAAABAAAA
        AEZGTVAAAAIAAAACAAAQABAASAAAAEgAAAAAAAAAAQpMYXZjIG1qcGVnAAAAAAAAAAAAAAAAAAAAAAAAAAAAABj/
        /wAAAApmaWVsAQAAAAAQcGFzcAAAAAEAAAABAAAAGHN0dHMAAAAAAAAAAQAAAAEAAEAAAAAAHHN0c2MAAAAAAAAA
        AQAAAAEAAAABAAAAAQAAABRzdHN6AAAAAAAAAMoAAAABAAAAFHN0Y28AAAAAAAAAAQAAACQ=
        """, options: .ignoreUnknownCharacters)!
    static let redirectFull = Mutex(false)
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        precondition(request.cachePolicy == .reloadIgnoringLocalCacheData)
        let movie = url.path.contains("poster") && !url.path.hasSuffix("/thumbnail")
        let bytes = movie ? Self.movie : Self.png
        Self.requests.withLock { $0.append(url.path) }
        if url.path.contains("hold"), url.query?.contains("size=thumbnail") == true { return }
        if request.value(forHTTPHeaderField: "If-None-Match") == "\"media\"" {
            let unchanged = HTTPURLResponse(url: url, statusCode: 304, httpVersion: nil, headerFields: [:])!
            client!.urlProtocol(self, didReceive: unchanged, cacheStoragePolicy: .notAllowed)
            client!.urlProtocolDidFinishLoading(self)
            return
        }
        let missing = url.path.contains("missing")
        let final = Self.redirectFull.withLock { $0 } && url.query?.contains("size=fullsize") == true
            ? URL(string: url.absoluteString.replacingOccurrences(of: "size=fullsize", with: "size=preview"))! : url
        let response = HTTPURLResponse(url: final, statusCode: missing ? 404 : 200, httpVersion: nil, headerFields: [
            "Content-Type": movie ? "video/quicktime" : "image/png", "ETag": "\"media\"", "Content-Length": String(bytes.count)
        ])!
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: bytes)
        client!.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main struct ManagedMediaSyncChecks {
    @MainActor static func main() async throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let root = FileManager.default.temporaryDirectory.appending(path: suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let space = Mutex<Int64>(0)
        let store = LibraryIndexStore(authorization: UUID(), account: "a", owner: "a", base: root,
                                      mediaSpace: { _ in (40 * MediaBudget.gb, space.withLock { $0 }) })
        let rows = [false, true].map { IndexedAsset(id: $0 ? "poster" : "still", owner: "a", video: $0,
                                                    favorite: false, ratio: 1, projection: "unknown") }
        let lease = IndexLease()
        try await store.publish(.library, units: [.init(key: "2026-12", rows: rows)], lease: lease)
        _ = try await store.finishSync(lease: lease)
        let url = URL(string: "https://media.invalid")!
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MediaProtocol.self]
        let client = ImmichClient(serverURL: url, apiURL: url, credential: nil, session: URLSession(configuration: config))
        defer { client.invalidateSession() }
        let cache = ManagedMediaSync(store: store, client: client, defaults: defaults)
        precondition(!cache.enabled && cache.limitGB == 5)
        precondition(cache.selection.photo == .thumbnail && cache.selection.video == .poster)
        cache.networkChanged(.metered)
        cache.setEnabled(true)
        precondition(cache.phase == .metered)
        cache.setPaused(true)
        cache.stop()
        let resumed = ManagedMediaSync(store: store, client: client, defaults: defaults)
        resumed.networkChanged(.ready)
        precondition(resumed.phase == .paused)
        resumed.setLimit(0)
        resumed.setPaused(false)
        try await settle(resumed)
        precondition(resumed.phase == .lowSpace && MediaProtocol.requests.withLock { $0.isEmpty })
        space.withLock { $0 = 20 * MediaBudget.gb }
        resumed.networkChanged(.unavailable)
        precondition(resumed.phase == .waiting)
        resumed.networkChanged(.ready)
        try await settle(resumed)
        precondition(resumed.phase == .current && resumed.usage.photos == 1 && resumed.usage.videos == 1)
        resumed.sync()
        try await settle(resumed)
        precondition(MediaProtocol.requests.withLock { $0.count == 2 && $0.allSatisfy { $0.hasSuffix("/thumbnail") } })
        // An incompatible cache must leave the indexed library available for a clean refill.
        for version in [0, 1] {
            try editInventory(store.mediaDirectory, "PRAGMA user_version=\(version)")
            await resumed.refreshUsage()
            precondition(resumed.usage.bytes == 0 && resumed.usage.eligiblePhotos == 1 && resumed.usage.eligibleVideos == 1)
            precondition(!FileManager.default.fileExists(atPath: store.mediaDirectory.path))
            resumed.sync()
            try await settle(resumed)
            precondition(resumed.phase == .current && resumed.usage.photos == 1 && resumed.usage.videos == 1)
            precondition(MediaProtocol.requests.withLock { $0.count } == 4 + version * 2)
        }
        try editInventory(store.mediaDirectory, "UPDATE images SET validated=0")
        resumed.sync()
        try await settle(resumed)
        guard resumed.phase == .current, MediaProtocol.requests.withLock({ $0.count }) == 8 else {
            print("Conditional revalidation failed", resumed.phase)
            exit(1)
        }
        try await checkRebuild(resumed, store: store, space: space)
        resumed.setEnabled(false)
        let poster = await resumed.localThumbnail("poster")
        precondition(poster == MediaProtocol.png)
        await resumed.clear()
        precondition(!resumed.enabled && resumed.usage.bytes == 0 && resumed.usage.eligibleVideos == 1)
        try await checkBudget(resumed, store: store, rows: rows, lease: lease)
        try await checkQuality(resumed, store: store, rows: rows, lease: lease)
        let broken = (1...3).map { IndexedAsset(id: "missing\($0)", owner: "a", video: true, favorite: false,
                                                ratio: 1, projection: "unknown", taken: .now) }
        try await store.publish(.library, units: [.init(key: "2026-12", rows: rows + broken)], lease: lease)
        _ = try await store.finishSync(lease: lease)
        resumed.setEnabled(true)
        try await settle(resumed)
        guard resumed.usage.photos == 1 && resumed.usage.videos == 1 && resumed.phase == .failed else {
            print("Valid assets after three missing posters were skipped. Saved \(resumed.usage.photos) photos and \(resumed.usage.videos) posters.")
            exit(1)
        }
        let held = IndexedAsset(id: "hold", owner: "a", video: false, favorite: false, ratio: 1, projection: "unknown")
        try await store.publish(.library, units: [.init(key: "2026-12", rows: [held])], lease: lease)
        resumed.sync()
        for _ in 0..<300 {
            if MediaProtocol.requests.withLock({ $0.last?.contains("hold") == true }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(MediaProtocol.requests.withLock { $0.last?.contains("hold") == true })
        await resumed.changeQuality(.preview, video: false)
        try await settle(resumed)
        precondition(resumed.usage.photos == 1 && resumed.selection.photo == .preview)
        await resumed.changeQuality(.thumbnail, video: false)
        await resumed.clear()
        let late = await resumed.localThumbnail("hold")
        precondition(late == nil && resumed.phase == .off && resumed.usage.bytes == 0)
        resumed.stop()
        print("Managed media sync checks passed")
    }

    @MainActor static func checkQuality(_ cache: ManagedMediaSync, store: LibraryIndexStore,
                                        rows: [IndexedAsset], lease: IndexLease) async throws {
        try await store.publish(.library, units: [.init(key: "2026-12", rows: rows)], lease: lease)
        _ = try await store.finishSync(lease: lease)
        cache.setEnabled(true)
        try await settle(cache)
        let photo = cache.indicators.attach("still")
        let video = cache.indicators.attach("poster")
        defer {
            cache.indicators.detach("still")
            cache.indicators.detach("poster")
        }
        let secondWindow = cache.indicators.attach("still")
        precondition(photo === secondWindow)
        cache.indicators.detach("still")
        try await expectIndicator(photo, .thumbnail)
        precondition(video.quality == nil)
        let old = try await store.mediaPage(after: nil).first { !$0.video }!
        let png = Int64(MediaProtocol.png.count)
        cache.setPaused(true)
        await cache.changeQuality(.preview, video: false)
        precondition(cache.paused && cache.usage.photos == 0 && cache.usage.videos == 1 && cache.usage.estimatedTotal == nil)
        try await expectIndicator(photo, nil)
        #if DEBUG
        if ProcessInfo.processInfo.environment["MIMICH_TRACE_MEDIA"] == "1" {
            let report = cache.diagnosticSummary
            precondition(report.contains("photoResets=1 videoResets=0") && report.contains("quality=preview/poster"))
            precondition(report.contains("photoBytesPer1000=pending") && report.contains("libraryBytes=pending"))
        }
        #endif
        let late = try await store.publishMedia(old, image: MediaImage(MediaProtocol.png), validator: "", lease: lease)
        precondition(!late)
        cache.setPaused(false)
        try await settle(cache)
        let preview = await cache.reader.image("still")
        precondition(preview?.quality == .preview && cache.usage.estimatedTotal == png * 2)
        MediaProtocol.redirectFull.withLock { $0 = true }
        await cache.changeQuality(.full, video: false)
        try await settle(cache)
        precondition(cache.phase == .incomplete && cache.usage.photos == 0 && cache.usage.fallbacks == 1)
        try await expectIndicator(photo, .preview)
        let count = MediaProtocol.requests.withLock { $0.count }
        cache.sync()
        try await settle(cache)
        precondition(MediaProtocol.requests.withLock { $0.count } == count)
        MediaProtocol.redirectFull.withLock { $0 = false }
        cache.sync(retryFallbacks: true)
        try await settle(cache)
        precondition(cache.phase == .current && cache.usage.thumbnails.byQuality[.full] == png)
        try await expectIndicator(photo, .full)
        await cache.changeQuality(.original, video: false)
        try await settle(cache)
        let original = await cache.reader.image("still")
        precondition(original?.quality == .original)
        try await expectIndicator(photo, .original)
        for choice in [MediaQuality.playback, .original] {
            await cache.changeQuality(choice, video: true)
            try await settle(cache)
            let usage = cache.usage
            let size = png + Int64(MediaProtocol.movie.count)
            precondition(cache.phase == .current && usage.videos == 1 && usage.posters.count == 1)
            precondition(usage.posters.estimate(for: 100) == 100 * size && usage.estimatedTotal == size + png)
            try await expectIndicator(video, choice)
            let file = await cache.reader.movie("poster")
            precondition(file?.quality == choice && file?.byteCount == MediaProtocol.movie.count)
            precondition(file != nil && (try? Data(contentsOf: file!.url)) == MediaProtocol.movie)
            if choice == .original {
                // A damaged movie loses its visible checkmark as soon as playback checks it.
                try editInventory(store.mediaDirectory, "UPDATE images SET bytes=bytes+1 WHERE movie=1")
                let damaged = await cache.reader.movie("poster")
                precondition(damaged == nil)
                try await expectIndicator(video, nil)
            }
            // Lower the budget to exactly two stills plus one spare byte, retaining the poster.
            if choice == .playback {
                try await store.publish(.library, units: [.init(key: "2026-12", rows: rows)], lease: lease)
                try editInventory(store.mediaDirectory, """
                    INSERT INTO images(asset,file,version,bytes,video)
                    VALUES('held','\(UUID().uuidString)','old',\(MediaBudget.gb - 2 * png - 1),0)
                    """)
                let before = MediaProtocol.requests.withLock { $0.count }
                cache.setLimit(1)
                try await settle(cache)
                cache.sync()
                try await settle(cache)
                precondition(cache.phase == .limited && cache.usage.posters.bytes == png && cache.usage.videos == 0)
                try await expectIndicator(video, nil)
                precondition(MediaProtocol.requests.withLock { $0.count } == before)
                _ = try await store.finishSync(lease: lease)
                cache.setLimit(0)
                try await settle(cache)
            }
            await cache.changeQuality(.poster, video: true)
            try await settle(cache)
            let cleared = await cache.reader.movie("poster")
            try await expectIndicator(video, nil)
            precondition(cleared == nil && cache.usage.bytes == 2 * png && FileManager.default.fileExists(atPath: file!.url.path))
        }
        await cache.changeQuality(.thumbnail, video: false)
        try await settle(cache)
        try await expectIndicator(photo, .thumbnail)
        await cache.clear()
        try await expectIndicator(photo, nil)
    }

    @MainActor static func expectIndicator(_ item: MediaIndicators.Item, _ quality: MediaQuality?) async throws {
        for _ in 0..<200 {
            if item.quality == quality { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        preconditionFailure("Unexpected offline indicator")
    }

    @MainActor static func checkRebuild(_ cache: ManagedMediaSync, store: LibraryIndexStore, space: borrowing Mutex<Int64>) async throws {
        let initial = MediaProtocol.requests.withLock { $0.count }
        cache.rebuild()
        for _ in 0..<500 {
            if cache.phase == .rebuilding, let shard = cache.rebuildShard, shard > 0 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        precondition(cache.phase == .rebuilding && (cache.rebuildShard ?? 0) > 0)
        cache.setPaused(true)
        let retained = try await store.mediaData(["still", "poster"])
        precondition(cache.phase == .paused && retained.count == 2)
        cache.setPaused(false)
        try await settle(cache)
        precondition(cache.phase == .current && MediaProtocol.requests.withLock { $0.count } == initial)

        let folder = store.mediaDirectory.appending(path: "thumbnails")
        let paths = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)!
            .compactMap { $0 as? URL }.filter { UUID(uuidString: $0.lastPathComponent) != nil }
        precondition(paths.count == 2)
        let orphan = paths[0].deletingLastPathComponent().appending(path: "orphan")
        try MediaProtocol.png.write(to: orphan)
        try Data(repeating: 0, count: MediaProtocol.png.count).write(to: paths[0])
        cache.rebuild()
        try await settle(cache)
        precondition(cache.phase == .current && MediaProtocol.requests.withLock { $0.count } == initial + 1)
        precondition(!FileManager.default.fileExists(atPath: orphan.path))
        precondition(FileManager.default.fileExists(atPath: paths[1].path))
        try FileManager.default.removeItem(at: paths[1])
        space.withLock { $0 = 0 }
        cache.rebuild()
        try await settle(cache)
        let usable = try await store.mediaData(["still", "poster"])
        precondition(cache.phase == .lowSpace && usable.count == 1 && usable.values.first == MediaProtocol.png)
        space.withLock { $0 = 20 * MediaBudget.gb }
        cache.sync()
        try await settle(cache)
        let repaired = try await store.mediaData(["still", "poster"])
        precondition(cache.phase == .current && repaired.count == 2 && MediaProtocol.requests.withLock { $0.count } == initial + 2)
    }

    @MainActor static func checkBudget(_ cache: ManagedMediaSync, store: LibraryIndexStore,
                                       rows: [IndexedAsset], lease: IndexLease) async throws {
        cache.setEnabled(true)
        try await settle(cache)
        // Model a retained month during partial indexing without allocating a gigabyte on disk.
        let heldBytes = MediaBudget.gb - Int64(MediaProtocol.png.count) - 1
        try await store.publish(.library, units: [.init(key: "2026-12", rows: rows)], lease: lease)
        try editInventory(store.mediaDirectory, """
            INSERT INTO images(asset,file,version,bytes,video)
            VALUES('unconfirmed','\(UUID().uuidString)','old',\(heldBytes),0)
            """)
        let initial = MediaProtocol.requests.withLock { $0.count }
        cache.setLimit(1)
        try await settle(cache)
        let first = try await store.mediaData(["still", "poster"])
        precondition(cache.phase == .limited && first.keys.sorted() == ["still"])
        precondition(cache.usage.withheldBytes == heldBytes && cache.usage.allowance(limit: cache.limit) == 1)
        #if DEBUG
        if ProcessInfo.processInfo.environment["MIMICH_TRACE_MEDIA"] == "1" {
            let report = cache.diagnosticSummary
            precondition(report.contains("remainingBytes=1 availableBytes=1"))
            precondition(report.contains("evictedFiles=1 evictedBytes=\(MediaProtocol.png.count)"))
        }
        #endif
        cache.sync()
        try await settle(cache)
        precondition(MediaProtocol.requests.withLock { $0.count } == initial)

        let latest = IndexedAsset(id: "latest", owner: "a", video: true, favorite: false, ratio: 1, projection: "unknown", taken: .now)
        try await store.publish(.library, units: [.init(key: "2026-12", rows: rows + [latest])], lease: lease)
        cache.indexChanged()
        try await settle(cache)
        cache.sync()
        try await settle(cache)
        let next = try await store.mediaData(["still", "poster", "latest"])
        precondition(cache.phase == .limited && next.keys.sorted() == ["latest"])
        precondition(MediaProtocol.requests.withLock { $0.count } == initial + 1)

        cache.setLimit(2)
        try await settle(cache)
        precondition(cache.usage.photos == 1 && cache.usage.videos == 2)
        precondition(MediaProtocol.requests.withLock { $0.count } == initial + 3)
        await cache.clear()
        cache.setLimit(0)
    }

    static func editInventory(_ directory: URL, _ sql: String) throws {
        var handle: OpaquePointer?
        guard sqlite3_open(directory.appending(path: "media.sqlite").path, &handle) == SQLITE_OK else {
            throw URLError(.cannotOpenFile)
        }
        defer { sqlite3_close(handle) }
        precondition(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK)
    }

    @MainActor static func settle(_ cache: ManagedMediaSync) async throws {
        for _ in 0..<500 {
            if !cache.busy { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        preconditionFailure("Sync stalled")
    }
}
