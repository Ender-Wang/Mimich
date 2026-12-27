import Foundation
import SQLite3
import Synchronization

@MainActor final class AccountServices {
    let pipeline = ImagePipelineStub()
    func handle(_ error: Error) { preconditionFailure("Unexpected authorization failure") }
    struct ImagePipelineStub {
        func evict(ids: [String]) {}
    }
}

private final class MediaProtocol: URLProtocol, @unchecked Sendable {
    static let requests = Mutex<[String]>([])
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        precondition(url.path.hasSuffix("/thumbnail") && url.query?.contains("size=thumbnail") == true)
        precondition(request.cachePolicy == .reloadIgnoringLocalCacheData)
        Self.requests.withLock { $0.append(url.path) }
        if url.path.contains("hold") { return }
        if request.value(forHTTPHeaderField: "If-None-Match") == "\"media\"" {
            let unchanged = HTTPURLResponse(url: url, statusCode: 304, httpVersion: nil, headerFields: [:])!
            client!.urlProtocol(self, didReceive: unchanged, cacheStoragePolicy: .notAllowed)
            client!.urlProtocolDidFinishLoading(self)
            return
        }
        let missing = url.path.contains("missing")
        let response = HTTPURLResponse(url: url, statusCode: missing ? 404 : 200, httpVersion: nil, headerFields: [
            "Content-Type": "image/png", "ETag": "\"media\"", "Content-Length": String(Self.png.count)
        ])!
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: Self.png)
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
        precondition(MediaProtocol.requests.withLock { $0.count } == 2)
        try expireMedia(store.mediaDirectory)
        resumed.sync()
        try await settle(resumed)
        guard resumed.phase == .current, MediaProtocol.requests.withLock({ $0.count }) == 4 else {
            print("Conditional revalidation failed", resumed.phase)
            exit(1)
        }
        resumed.setEnabled(false)
        let poster = await resumed.localThumbnail("poster")
        precondition(poster == MediaProtocol.png)
        await resumed.clear()
        precondition(!resumed.enabled && resumed.usage.bytes == 0 && resumed.usage.eligibleVideos == 1)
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
        await resumed.clear()
        let late = await resumed.localThumbnail("hold")
        precondition(late == nil && resumed.phase == .off && resumed.usage.bytes == 0)
        resumed.stop()
        print("Managed media sync checks passed")
    }

    static func expireMedia(_ directory: URL) throws {
        var handle: OpaquePointer?
        guard sqlite3_open(directory.appending(path: "media.sqlite").path, &handle) == SQLITE_OK else {
            throw URLError(.cannotOpenFile)
        }
        defer { sqlite3_close(handle) }
        precondition(sqlite3_exec(handle, "UPDATE images SET validated=0", nil, nil, nil) == SQLITE_OK)
    }

    @MainActor static func settle(_ cache: ManagedMediaSync) async throws {
        for _ in 0..<500 {
            if cache.phase != .checking && cache.phase != .caching { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        preconditionFailure("Sync stalled")
    }
}
