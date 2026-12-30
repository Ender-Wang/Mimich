// Offline by default; pass --live for the public demo.
// Run with the API sources: swiftc Mimich/API/*.swift Mimich/Support/TransferLimit.swift Mimich/App/UploadQueue.swift scripts/verify-upload.swift -o /tmp/verify-upload && /tmp/verify-upload
// Uses the public demo. Creates and removes only its own generated image and album.
import Foundation
import AppKit

@main struct VerifyUpload {
    static func main() async {
        do {
            if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--memory" {
                let source = URL(fileURLWithPath: CommandLine.arguments[2])
                _ = try UploadMultipart.checksum(source)
                let body = try UploadMultipart.make(source, legacy: false)
                try FileManager.default.removeItem(at: body.file)
                print("PASS: large-file hash and multipart copy")
            } else { try await verify() }
        }
        catch { print("FAIL: \(error.localizedDescription)"); exit(1) }
    }
    static func verify() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Mimich-upload-\(UUID().uuidString).png")
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 128, bitsPerPixel: 32)!
        for index in 0..<(32 * 32 * 4) { bitmap.bitmapData![index] = UInt8.random(in: 0...255) }
        try bitmap.representation(using: .png, properties: [:])!.write(to: file)
        let abc = directory.appendingPathComponent("abc")
        try Data("abc".utf8).write(to: abc)
        try require(try UploadMultipart.checksum(abc) == "qZk+NkcGgWq6PiVxeFDCbJzQ2J0=")
        let fixture = try JSONDecoder().decode(UploadResponse.self, from: Data("{\"id\":\"test\",\"status\":\"duplicate\"}".utf8))
        try require(fixture.status == "duplicate")
        let legacy = try UploadMultipart.make(file, legacy: true)
        let legacyData = try Data(contentsOf: legacy.file)
        try require(legacyData.range(of: Data("name=\"deviceId\"".utf8)) != nil)
        try FileManager.default.removeItem(at: legacy.file)
        let body = try UploadMultipart.make(file, legacy: false)
        let bodyData = try Data(contentsOf: body.file)
        try require(bodyData.range(of: Data("name=\"assetData\"".utf8)) != nil)
        try require(bodyData.range(of: try Data(contentsOf: file)) != nil)
        try FileManager.default.removeItem(at: body.file)
        let nested = directory.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let nestedFile = nested.appendingPathComponent("photo.jpg")
        try Data("nested".utf8).write(to: nestedFile)
        let hidden = directory.appendingPathComponent(".hidden")
        try Data("hidden".utf8).write(to: hidden)
        let link = directory.appendingPathComponent("link.jpg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: nestedFile)
        let scanned = try UploadQueue.scan([directory, file]).urls
        try require(scanned.contains(nestedFile) && scanned.filter { $0 == file }.count == 1)
        try require(!scanned.contains(hidden) && !scanned.contains(link))
        let partial = try UploadQueue.scan([directory.appendingPathComponent("missing"), nestedFile])
        try require(partial.unreadableCount == 1 && partial.urls == [nestedFile])
        let stale = directory.appendingPathComponent("Mimich-upload-2147483647-test")
        let active = directory.appendingPathComponent("Mimich-upload-\(ProcessInfo.processInfo.processIdentifier)-test")
        try Data().write(to: stale)
        try Data().write(to: active)
        UploadMultipart.sweepStale(in: directory)
        try require(!FileManager.default.fileExists(atPath: stale.path) && FileManager.default.fileExists(atPath: active.path))
        try await verifyQueue(file: file, directory: directory)
        print("PASS: SHA-1, multipart preservation, recursive/partial scan, deduplication, hidden/symlink exclusion, stale-body cleanup")
        if !CommandLine.arguments.contains("--live") { return }
        let server = URL(string: "https://demo.immich.app")!
        let anonymous = ImmichClient(serverURL: server, apiURL: server.appendingPathComponent("api"), credential: nil)
        print("Checking demo login")
        let login = try await anonymous.login(email: "demo@immich.app", password: "demo")
        let client = anonymous.with(credential: .accessToken(login.accessToken))
        var assetID: String?
        var albumID: String?
        do {
            print("Checking version and media types")
            let version = try await client.serverVersion()
            let types = try await client.uploadMediaTypes()
            try require(types.extensions.contains(".png"))
            let checksum = try UploadMultipart.checksum(file)
            print("Checking duplicate preflight")
            let before = try await client.checkUpload(checksum: checksum, name: file.lastPathComponent)
            try require(before.results.first?.action == "accept")
            print("Checking new upload")
            let uploaded = try await client.uploadFile(file, checksum: checksum, legacy: version.major < 3) { sent, total in
                assert(sent >= 0 && total > 0)
            }
            guard uploaded.status == "created" else { throw URLError(.badServerResponse) }
            assetID = uploaded.id
            let after = try await client.checkUpload(checksum: checksum, name: file.lastPathComponent)
            try require(after.results.first?.assetId == assetID && after.results.first?.action == "reject")
            let duplicate = try await client.uploadFile(file, checksum: checksum, legacy: false) { _, _ in }
            try require(duplicate.status == "duplicate" && duplicate.id == assetID)
            struct AlbumBody: Encodable { let albumName: String }
            struct NewAlbum: Decodable { let id: String }
            print("Checking album creation")
            let album: NewAlbum = try await client.send("POST", "albums", body: AlbumBody(albumName: "Mimich upload verification \(UUID().uuidString)"))
            albumID = album.id
            try await client.addUploadToAlbum(uploaded.id, albumID: album.id)
            try await client.addUploadToAlbum(uploaded.id, albumID: album.id)
            print("PASS: server \(version), media types, SHA-1, multipart, new upload, duplicate preflight/header, album addition and duplicate membership")
        } catch {
            try await cleanup(client, assetID: assetID, albumID: albumID)
            try? await client.logout()
            throw error
        }
        try await cleanup(client, assetID: assetID, albumID: albumID)
        try await client.logout()
        print("PASS: deleted only the generated test asset and test album; logged out test session")
    }
    @MainActor static func verifyQueue(file: URL, directory: URL) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UploadFixtureProtocol.self]
        config.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let server = URL(string: "https://demo.immich.app")!
        let client = ImmichClient(serverURL: server, apiURL: server.appendingPathComponent("api"), credential: nil, session: session)
        let queue = UploadQueue(client: client, limit: 1)
        var refreshes = 0
        queue.onFinished = { refreshes += 1 }
        queue.enqueue([file, file], albumID: "fixture-album")
        queue.togglePause()
        for _ in 0..<200 where queue.discovering { try await Task.sleep(for: .milliseconds(10)) }
        try require(queue.paused && queue.items.first?.state == .waiting)
        let job = queue.items[0].id
        queue.cancel(job)
        try require(queue.cancelled == 1 && !queue.isRunning)
        try require(queue.items[0].finishedAt != nil)
        try require(queue.successfulRuns == 0)
        queue.retryFailed(job)
        try require(queue.items[0].finishedAt == nil)
        try await settle(queue)
        try require(queue.items.count == 1 && queue.duplicates == 1 && queue.completed == 1)
        try require(queue.successfulRuns == 1)
        try require(queue.items.first?.response?.isTrashed == true && refreshes == 1)
        try require(queue.items.first?.placement == .added)
        try require(UploadFixtureProtocol.albumRequests == 1)
        queue.enqueue([file], albumID: "fixture-album")
        try await settle(queue)
        try require(refreshes == 1)
        let ignored = directory.appendingPathComponent("unsupported.txt")
        try Data().write(to: ignored)
        queue.enqueue([ignored, directory.appendingPathComponent("missing")])
        try await settle(queue)
        try require(queue.unsupportedCount == 1 && queue.unreadableCount == 1 && queue.items.count == 1 && refreshes == 1)
        queue.clear()
        try require(queue.completed == 0 && queue.duplicates == 0)
        let deniedClient = ImmichClient(serverURL: server, apiURL: server.appendingPathComponent("api"),
                                        credential: .apiKey("fixture-denied"), session: session)
        let denied = UploadQueue(client: deniedClient)
        var unauthorized = 0
        denied.onError = { if case ImmichError.unauthorized = $0 { unauthorized += 1 } }
        denied.enqueue([file])
        try await settle(denied)
        try require(denied.failed == 1 && unauthorized == 1 && denied.revision == 0)
        denied.retryFailed()
        try await settle(denied)
        try require(denied.failed == 1 && denied.completed == 1 && unauthorized == 2)
        denied.clear()

        let retryClient = ImmichClient(serverURL: server, apiURL: server.appendingPathComponent("api"),
                                       credential: .apiKey("fixture-placement-retry"), session: session)
        let retry = UploadQueue(client: retryClient)
        var retryRefreshes = 0
        retry.onFinished = { retryRefreshes += 1 }
        let previousUploads = UploadFixtureProtocol.uploadRequests
        retry.enqueue([file], albumID: "retry-album")
        try await settle(retry)
        try require(retry.items.first?.placementFailed == true && retry.items.first?.response?.id == "own-fixture")
        try require(retry.successfulRuns == 0)
        try require(UploadFixtureProtocol.uploadRequests == previousUploads + 1 && retryRefreshes == 1)
        retry.retryFailed()
        try await settle(retry)
        try require(retry.items.first?.placement == .alreadyPresent && retry.imported == 1)
        try require(retry.successfulRuns == 1)
        try require(UploadFixtureProtocol.uploadRequests == previousUploads + 1 && UploadFixtureProtocol.retryRequests == 2)
        // The upload session must preserve URLProtocol while replacing the shared 30-second timeout.
        let result = try await client.uploadFile(file, checksum: UploadMultipart.checksum(file), legacy: false) { _, _ in }
        try require(result.status == "created" && UploadFixtureProtocol.uploadTimeout == 3600)
        let second = directory.appendingPathComponent("second.png")
        try FileManager.default.copyItem(at: file, to: second)
        queue.enqueue([file, second])
        queue.togglePause()
        for _ in 0..<200 where queue.discovering { try await Task.sleep(for: .milliseconds(10)) }
        try require(queue.items.map(\.state) == [.waiting, .waiting])
        queue.togglePause()
        try require(queue.items.map(\.state) == [.preparing, .waiting])
        queue.togglePause()
        for _ in 0..<200 where queue.sending { try await Task.sleep(for: .milliseconds(10)) }
        try require(queue.paused && queue.items.map(\.state) == [.duplicate, .waiting])
        let previousID = queue.items[0].id
        let nextID = queue.items[1].id
        queue.removeHistory(nextID)
        try require(queue.items.count == 2)
        queue.togglePause()
        // The second worker already exists when its predecessor disappears.
        queue.removeHistory(previousID)
        try require(queue.items.count == 1 && queue.items.first?.id == nextID && queue.completed == 0)
        try await settle(queue)
        try require(queue.completed == 1 && queue.duplicates == 1)
        try require(FileManager.default.fileExists(atPath: file.path))
        queue.enqueue([file])
        try await settle(queue)
        try require(queue.completed == 2 && queue.duplicates == 2)
        queue.clear()
        queue.enqueue([file, second])
        queue.togglePause()
        for _ in 0..<200 where queue.discovering { try await Task.sleep(for: .milliseconds(10)) }
        queue.cancelWaiting()
        try require(queue.items.map(\.state) == [.cancelled, .cancelled] && !queue.paused)
        try require(queue.items.allSatisfy { $0.finishedAt != nil })
        queue.retryFailed()
        try await settle(queue)
        try require(queue.completed == 2 && queue.duplicates == 2)
        let parallelClient = ImmichClient(serverURL: server, apiURL: server.appendingPathComponent("api"),
                                          credential: .apiKey("fixture-parallel"), session: session)
        let parallel = UploadQueue(client: parallelClient)
        let third = directory.appendingPathComponent("third.png")
        let fourth = directory.appendingPathComponent("fourth.png")
        try Data([3]).write(to: third)
        try Data([4]).write(to: fourth)
        let before = UploadFixtureProtocol.uploadRequests
        var finishes = 0
        parallel.onFinished = { finishes += 1 }
        parallel.enqueue([file, second, third, fourth])
        parallel.togglePause()
        for _ in 0..<200 where parallel.discovering { try await Task.sleep(for: .milliseconds(10)) }
        parallel.togglePause()
        try require(parallel.items.map(\.state) == [.preparing, .preparing, .waiting, .waiting])
        parallel.setLimit(3)
        parallel.setLimit(1)
        try require(parallel.items.map(\.state) == [.preparing, .preparing, .preparing, .waiting])
        parallel.cancel(parallel.items[1].id)
        parallel.togglePause()
        for _ in 0..<300 where parallel.sending { try await Task.sleep(for: .milliseconds(10)) }
        try require(parallel.paused && parallel.items.map(\.state) == [.done, .cancelled, .done, .waiting])
        parallel.togglePause()
        try await settle(parallel)
        try require(parallel.imported == 3 && parallel.cancelled == 1 && finishes == 1)
        try require(UploadFixtureProtocol.uploadRequests == before + 3)
        let lostClient = ImmichClient(serverURL: server, apiURL: server.appendingPathComponent("api"),
                                      credential: .apiKey("fixture-lost-response"), session: session)
        let lost = UploadQueue(client: lostClient)
        lost.enqueue([file])
        try await settle(lost)
        try require(lost.failed == 1)
        lost.retryFailed()
        try await settle(lost)
        try require(lost.duplicates == 1 && UploadFixtureProtocol.uploadRequests == before + 4)
        let wide = UploadQueue(client: parallelClient, limit: 100)
        try require(wide.limit == 50 && parallel.limit == 1)
        let files = try (0..<51).map { index in
            let url = directory.appendingPathComponent("slot-\(index).png")
            try Data([UInt8(index)]).write(to: url)
            return url
        }
        wide.enqueue(files)
        wide.togglePause()
        for _ in 0..<300 where wide.discovering { try await Task.sleep(for: .milliseconds(10)) }
        wide.togglePause()
        try require(wide.items.count { $0.state == .preparing } == 50 && wide.items.last?.state == .waiting)
        wide.cancelAll()
        try await settle(wide)
        wide.setLimit(0)
        try require(wide.limit == 1 && wide.cancelled == 51)
        print("PASS: independent upload slots, pause while active, cancellation, one refresh and lost-response deduplication")
        print("PASS: queue counters/deduplication, trashed duplicate + album, ignored/unreadable warnings, idle refresh gate, 401 routing/retry, upload timeout")
    }

    @MainActor static func settle(_ queue: UploadQueue) async throws {
        let deadline = Date().addingTimeInterval(10)
        while queue.isRunning && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try require(!queue.isRunning)
    }

    static func require(_ condition: Bool) throws {
        if !condition { throw URLError(.badServerResponse) }
    }
    static func cleanup(_ client: ImmichClient, assetID: String?, albumID: String?) async throws {
        if let albumID { try await client.send("DELETE", "albums/\(albumID)") }
        if let assetID { try await client.delete([assetID], force: true) }
    }
}

// All requests in offline checks are intercepted; no network connection is opened.
private final class UploadFixtureProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var albums = 0
    private static var retries = 0
    private static var uploads = 0
    private static var accepted = false
    private static var timeout: TimeInterval = 0
    static var albumRequests: Int { lock.withLock { albums } }
    static var retryRequests: Int { lock.withLock { retries } }
    static var uploadRequests: Int { lock.withLock { uploads } }
    static var uploadTimeout: TimeInterval { lock.withLock { timeout } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url!.path
        var code = 200
        let body: String
        switch path {
        case "/api/server/media-types": body = #"{"image":[".png"],"video":[],"sidecar":[]}"#
        case "/api/server/version": body = #"{"major":3,"minor":3,"patch":5}"#
        case "/api/assets/bulk-upload-check":
            if request.value(forHTTPHeaderField: "x-api-key") == "fixture-denied" {
                code = 401; body = #"{"message":"Fixture expired session"}"#
            } else if ["fixture-placement-retry", "fixture-parallel"].contains(request.value(forHTTPHeaderField: "x-api-key") ?? "") ||
                        (request.value(forHTTPHeaderField: "x-api-key") == "fixture-lost-response" && !Self.lock.withLock { Self.accepted }) {
                body = #"{"results":[{"id":"fixture","action":"accept"}]}"#
            } else {
                body = #"{"results":[{"id":"fixture","action":"reject","assetId":"own-fixture","isTrashed":true}]}"#
            }
        case "/api/albums/fixture-album/assets":
            Self.lock.withLock { Self.albums += 1 }
            body = #"[{"id":"own-fixture","success":true}]"#
        case "/api/albums/retry-album/assets":
            let attempt = Self.lock.withLock { Self.retries += 1; return Self.retries }
            body = attempt == 1 ? #"[{"id":"own-fixture","success":false,"errorMessage":"Placement interrupted"}]"#
                : #"[{"id":"own-fixture","success":false,"error":"duplicate"}]"#
        case "/api/assets":
            Self.lock.withLock { Self.uploads += 1; Self.timeout = request.timeoutInterval }
            if request.value(forHTTPHeaderField: "x-api-key") == "fixture-lost-response" {
                Self.lock.withLock { Self.accepted = true }
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                return
            }
            body = #"{"id":"own-fixture","status":"created"}"#
        default: fatalError("Unexpected fixture request: \(path)")
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
