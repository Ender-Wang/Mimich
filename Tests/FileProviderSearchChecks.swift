import FileProvider
import Foundation
import Synchronization
import UniformTypeIdentifiers

// The production search enumerator, Immich client and item resolution, with no registered domains or live server.

private func check(_ condition: Bool, _ message: String, line: UInt = #line) {
    if !condition { print("FAIL \(line): \(message)"); exit(1) }
}

private let server = URL(string: "https://photos.invalid")!
private let api = server.appendingPathComponent("api")
private let domainID = FinderAccess.domainIdentifier(apiURL: api, userID: "me")

private final class SearchServer: URLProtocol, @unchecked Sendable {
    struct Request: Sendable {
        let path: String
        let body: Data
        var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:] }
    }
    struct Fixture: Sendable {
        var version = 4
        var smart = true
        var requests: [Request] = []
        var replies: [(Int, Data)] = []
        var hold: String?
        var stopped = false
        var detail: Data?
        var revokeOnFeatures: (@Sendable () -> Void)?
    }
    static let state = Mutex(Fixture())

    static func reset(version: Int = 4, smart: Bool = true, hold: String? = nil) {
        state.withLock { $0 = Fixture(version: version, smart: smart, hold: hold) }
    }
    static var requests: [Request] { state.withLock { $0.requests } }
    static var posts: [Request] { requests.filter { $0.path.hasPrefix("/api/search/") } }

    static func asset(_ id: String, _ changes: [String: Any] = [:]) -> [String: Any] {
        let base: [String: Any] = ["id": id, "type": "IMAGE", "originalFileName": "\(id).jpg",
                                   "fileCreatedAt": "2025-01-01T04:00:00Z", "localDateTime": "2024-12-31T23:00:00.000Z",
                                   "ownerId": "me", "visibility": "timeline", "isTrashed": false, "isArchived": false,
                                   "exifInfo": ["fileSizeInByte": 17]]
        return base.merging(changes) { _, value in value }
    }
    static func enqueue(_ items: [[String: Any]], cursor: String? = nil, page: String? = nil, status: Int = 200) {
        var assets: [String: Any] = ["items": items]
        assets["nextCursor"] = cursor
        assets["nextPage"] = page
        let data = try! JSONSerialization.data(withJSONObject: ["assets": assets])
        state.withLock { $0.replies.append((status, data)) }
    }
    static func detail(_ changes: [String: Any] = [:]) {
        let data = try! JSONSerialization.data(withJSONObject: asset("one", changes))
        state.withLock { $0.detail = data }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        check(url.host == "photos.invalid" && (url.path.hasPrefix("/api/assets/") || url.query == nil), "only this account's API, no search terms in URL")
        check(request.value(forHTTPHeaderField: "x-api-key") == "finder" && request.value(forHTTPHeaderField: "Authorization") == nil, "Finder API key only")
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                guard read > 0 else { break }
                data.append(contentsOf: buffer.prefix(read))
            }
        }
        let path = url.path
        let fixture = Self.state.withLock { state in
            state.requests.append(Request(path: path, body: data))
            return state
        }
        if path == fixture.hold { return }
        var status = 200
        let response: Data
        switch path {
        case "/api/server/version":
            response = Data("{\"major\":\(fixture.version),\"minor\":0,\"patch\":0}".utf8)
        case "/api/server/features":
            fixture.revokeOnFeatures?()
            response = Data("{\"smartSearch\":\(fixture.smart)}".utf8)
        case "/api/search/smart", "/api/search/metadata":
            check(request.httpMethod == "POST" && request.value(forHTTPHeaderField: "Cache-Control") == "no-store", "uncached POST")
            check(!fixture.replies.isEmpty, "unexpected extra page")
            (status, response) = Self.state.withLock { $0.replies.removeFirst() }
        case "/api/assets/one": response = fixture.detail!
        case "/api/assets/one/thumbnail": response = Data("thumbnail".utf8)
        case "/api/assets/one/original": response = Data("original".utf8)
        default: fatalError("unexpected request, including any folder scan: \(path)")
        }
        let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client!.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: response)
        client!.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { Self.state.withLock { $0.stopped = true } }
}

@available(macOS 26, *)
private final class Observer: NSObject, NSFileProviderSearchEnumerationObserver, @unchecked Sendable {
    struct Output: Sendable {
        var ids: [String] = []
        var next: Data?
        var error: NSError?
    }
    let maximumNumberOfResultsPerPage: Int
    private let output = Mutex(Output())
    private let finish: @Sendable (Output) -> Void

    init(limit: Int, finish: @escaping @Sendable (Output) -> Void) {
        maximumNumberOfResultsPerPage = limit
        self.finish = finish
    }

    func didEnumerate(_ results: [NSFileProviderSearchResult]) {
        output.withLock { values in
            for result in results {
                check(!result.filename.isEmpty && !result.filename.contains("/") && result.creationDate != nil, "search metadata")
                check(result.contentType.conforms(to: .image) || result.contentType.conforms(to: .movie), "search content type")
                values.ids.append(result.itemIdentifier.rawValue)
            }
            check(values.ids.count <= maximumNumberOfResultsPerPage, "the system would kill the extension")
        }
    }

    func finishEnumerating(upTo page: NSFileProviderPage?) {
        var values = output.withLock { $0 }
        values.next = page?.rawValue
        check((values.next?.count ?? 0) <= 500, "SDK token size")
        finish(values)
    }
    func finishEnumeratingWithError(_ error: Error) {
        var values = output.withLock { $0 }
        values.error = error as NSError
        finish(values)
    }

    static func read(_ enumerator: FileProviderSearchEnumerator, _ limit: Int, _ page: Data? = nil) async -> Output {
        await withCheckedContinuation { continuation in
            let observer = Observer(limit: limit) { continuation.resume(returning: $0) }
            enumerator.enumerateSearchResults(for: observer, startingAt: page.map { NSFileProviderPage($0) })
        }
    }
}

@available(macOS 26, *)
private final class Search: Sendable {
    let grant = Mutex<UUID?>(UUID())
    let registry = ProviderSearchRegistry()
    let remote: ImmichProviderRemote
    init(proxy: ServerProxy? = nil) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SearchServer.self]
        let scope = ImmichSessionScope()
        let session = ImmichClient.makeSession(configuration, proxy: proxy)
        scope.register(session)
        let client = ImmichClient(serverURL: server, apiURL: api, credential: .apiKey("finder"), session: session,
                                  proxy: proxy, sessionScope: scope)
        remote = ImmichProviderRemote(client: client, userID: "me")
    }
    func enumerator(_ text: String = "  birds 🐦  ") -> FileProviderSearchEnumerator {
        FileProviderSearchEnumerator(query: text, desired: 1000, registry: registry,
                                     consent: { self.grant.withLock { $0 } }, remote: { self.remote })
    }
}

@main private struct FileProviderSearchChecks {
    static func main() async throws {
        let old = Data(#"{"serverURL":"https://photos.invalid","apiURL":"https://photos.invalid/api","userID":"me","userName":"Name","email":"a@b.c","allowChanges":true,"allowRemoving":false}"#.utf8)
        var config = try JSONDecoder().decode(FinderAccessConfiguration.self, from: old)
        check(config.searchConsent == nil, "existing locations never opt in")
        config.searchConsent = UUID()
        let saved = try JSONDecoder().decode(FinderAccessConfiguration.self, from: JSONEncoder().encode(config))
        check(saved.searchConsent(for: domainID) == config.searchConsent, "round trip consent")
        check(saved.searchConsent(for: FinderAccess.domainIdentifier(apiURL: api, userID: "other")) == nil, "wrong account")
        check(saved.searchConsent(for: FinderAccess.domainIdentifier(apiURL: server, userID: "me")) == nil, "wrong server")
        guard #available(macOS 26, *) else { print("Search unavailable before macOS 26"); return }
        try await registration()
        try await searches()
        try await cancellation()
        try await resolution()
        print("File Provider search checks passed")
    }

    @available(macOS 26, *)
    @MainActor private static func registration() async throws {
        var enabled = false
        var adds = 0
        func existing() -> [NSFileProviderDomain] {
            let domain = NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier(domainID), displayName: "Original")
            domain.supportsStringSearchRequest = enabled
            domain.supportsSyncingTrash = false
            return [domain]
        }
        for option in [true, true, false] {
            try await FinderAccessModel.registerSearch(option, for: domainID, domains: existing, add: { domain in
                check(domain.identifier.rawValue == domainID && domain.displayName == "Original" && !domain.supportsSyncingTrash, "same domain")
                enabled = domain.supportsStringSearchRequest
                adds += 1
            })
            check(enabled == option, "registration updated in place")
        }
        check(adds == 2, "unchanged domain not re-added")
        do {
            try await FinderAccessModel.registerSearch(true, for: domainID, domains: existing, add: { _ in })
            check(false, "successful add with ignored capability must fail")
        } catch FinderAccessError.searchRegistration {}
        do {
            try await FinderAccessModel.registerSearch(true, for: "other", domains: existing, add: { _ in check(false, "never add another domain") })
            check(false, "missing domain")
        } catch FinderAccessError.noService {}
    }

    @available(macOS 26, *)
    private static func searches() async throws {
        typealias Server = SearchServer
        Server.reset()
        let proxy = try ServerProxy(transport: .httpConnect, host: "proxy.invalid", port: "3128", username: "", password: "")
        let search = Search(proxy: proxy)
        let query = search.enumerator()
        Server.enqueue([Server.asset("one"), Server.asset("other", ["ownerId": "them"]), Server.asset("one"),
                        Server.asset("hidden", ["visibility": "hidden"]), Server.asset("locked", ["visibility": "locked"]),
                        Server.asset("archived", ["visibility": "archive"]), Server.asset("conflict", ["isArchived": true]),
                        Server.asset("trash", ["isTrashed": true]), Server.asset("missing", ["visibility": NSNull()]),
                        Server.asset("unknown", ["isTrashed": NSNull()]), Server.asset("../wrong"), Server.asset("bad", ["localDateTime": "2025-13"]),
                        Server.asset("two", ["originalFileName": "ab/c.mov", "type": "VIDEO"]), Server.asset("three"),
                        Server.asset("four")], cursor: "opaque")
        Server.enqueue([Server.asset("two"), Server.asset("five")], cursor: "opaque")
        let first = await Observer.read(query, 2)
        let prefix = "asset|month:2024-12|"
        check(first.ids == [prefix + "one", prefix + "two"] && first.next != nil, "timeline only in relevance order: \(first)")
        check(UUID(uuidString: String(decoding: first.next!, as: UTF8.self)) != nil, "no query or cursor in token")
        let second = await Observer.read(query, 1, first.next)
        let third = await Observer.read(query, 5, second.next)
        check(second.ids == [prefix + "three"] && third.ids == [prefix + "four"] && Server.posts.count == 1, "changed observer limits drain buffered hits")
        let last = await Observer.read(query, 2, third.next)
        check(last.ids == [prefix + "five"] && last.next == nil, "deduplicated across pages, repeated cursor stops")
        let modern = Server.posts
        check(modern.count == 2 && modern[1].json["cursor"] as? String == "opaque", "v4 cursor")
        for request in modern {
            let json = request.json
            let filter = json["filter"] as? [String: [String: String]]
            check(request.path == "/api/search/smart" && json["query"] as? String == "birds 🐦", "smart search")
            check(filter?["visibility"]?["eq"] == "timeline" && json["page"] == nil && json["visibility"] == nil && json["size"] as? Int == 50, "structured v4 filter")
        }

        for version in [2, 3] {
            Server.reset(version: version)
            let legacy = Search().enumerator()
            Server.enqueue([Server.asset("one")], page: "2")
            Server.enqueue([Server.asset("two")], page: "2")
            let a = await Observer.read(legacy, 10)
            let b = await Observer.read(legacy, 1, a.next)
            check(a.ids == [prefix + "one"] && b.ids == [prefix + "two"] && b.next == nil, "legacy order and invalid next page")
            check(Server.posts.map { $0.json["page"] as? Int } == [1, 2], "numbered pages")
            check(Server.posts.allSatisfy { $0.json["visibility"] as? String == "timeline" && $0.json["filter"] == nil && $0.json["size"] as? Int == 50 }, "fixed page size")
        }
        for version in [3, 4] {
            Server.reset(version: version, smart: false)
            Server.enqueue([Server.asset("one")])
            let name = await Observer.read(Search().enumerator("IMG"), 5)
            let post = Server.posts.first
            let filter = post?.json["filter"] as? [String: [String: String]]
            let filename = version == 4 ? filter?["originalFileName"]?["like"] : post?.json["originalFileName"] as? String
            check(name.ids == [prefix + "one"] && post?.path == "/api/search/metadata" && filename == "IMG" && post?.json["query"] == nil, "filename fallback")
        }
        Server.reset()
        Server.enqueue([], status: 404)
        Server.enqueue([Server.asset("one")])
        check(await Observer.read(Search().enumerator(), 5).ids == [prefix + "one"], "missing smart endpoint")
        Server.reset()
        Server.state.withLock { $0.replies = [(400, Data(#"{"message":"Smart search is not enabled"}"#.utf8))] }
        Server.enqueue([Server.asset("one")])
        check(await Observer.read(Search().enumerator(), 5).ids == [prefix + "one"], "smart disabled after preflight")
        Server.reset()
        Server.state.withLock { $0.replies = [(400, Data(#"{"message":"Server echoed birds"}"#.utf8))] }
        let failure = await Observer.read(Search().enumerator(), 1)
        check(failure.error?.localizedDescription.contains("birds") == false && Server.posts.count == 1, "errors don't leak query text or retry")
        Server.reset()
        Server.enqueue([], status: 401)
        let unauthorized = await Observer.read(Search().enumerator(), 1)
        check(unauthorized.error?.code == NSFileProviderError.Code.notAuthenticated.rawValue && Server.posts.count == 1, "authentication failure never retries")
        Server.reset()
        let capped = Search().enumerator()
        var token: Data?
        for index in 1...10 {
            Server.enqueue([Server.asset("hit-\(index)")], cursor: "cursor-\(index)")
            let page = await Observer.read(capped, 10, token)
            check(page.ids.count == 1 && (page.next == nil) == (index == 10), "bounded pages")
            token = page.next
        }
    }

    @available(macOS 26, *)
    private static func cancellation() async throws {
        SearchServer.reset()
        let search = Search()
        search.grant.withLock { $0 = nil }
        let denied = search.enumerator()
        search.grant.withLock { $0 = UUID() }
        check(await Observer.read(denied, 5).ids.isEmpty, "no retroactive grant")
        _ = await Observer.read(search.enumerator(" \n "), 5)
        _ = await Observer.read(search.enumerator(), 0)
        let invalid = search.enumerator()
        invalid.invalidate()
        check(await Observer.read(invalid, 5).error?.code == NSUserCancelledError, "invalidated before first page")
        let wrongToken = await Observer.read(search.enumerator(), 5, Data("forged".utf8))
        check(wrongToken.error?.code == NSFileProviderError.Code.pageExpired.rawValue, "forged page")
        check(SearchServer.requests.isEmpty, "no requests without authorization, a valid query, capacity and a valid page")
        SearchServer.state.withLock { $0.revokeOnFeatures = { search.grant.withLock { $0 = nil } } }
        let revoked = await Observer.read(search.enumerator(), 3)
        check(revoked.error?.code == NSUserCancelledError && SearchServer.posts.isEmpty, "revoked during preflight")
        SearchServer.reset()
        search.grant.withLock { $0 = UUID() }
        SearchServer.enqueue([SearchServer.asset("a"), SearchServer.asset("b")], cursor: "next")
        let buffered = search.enumerator()
        let first = await Observer.read(buffered, 1)
        search.grant.withLock { $0 = UUID() }
        let after = await Observer.read(buffered, 1, first.next)
        check(after.error?.code == NSUserCancelledError && after.ids.isEmpty && SearchServer.posts.count == 1, "a new grant cannot resume an old search")

        for cancelDomain in [false, true] {
            SearchServer.reset(hold: "/api/search/smart")
            let inflight = search.enumerator()
            async let output = Observer.read(inflight, 4)
            for _ in 0..<200 where SearchServer.posts.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
            check(SearchServer.posts.count == 1, "in-flight request reached fixture")
            if cancelDomain { search.registry.cancelAll() } else { inflight.invalidate() }
            let cancelled = await output
            check(cancelled.error?.code == NSUserCancelledError && cancelled.ids.isEmpty, "cancelled exactly once")
            for _ in 0..<200 where !SearchServer.state.withLock({ $0.stopped }) { try await Task.sleep(for: .milliseconds(5)) }
            check(SearchServer.state.withLock { $0.stopped }, "URL loading cancelled")
        }
    }

    @available(macOS 26, *)
    private static func resolution() async throws {
        SearchServer.reset()
        let search = Search()
        SearchServer.enqueue([SearchServer.asset("one")])
        let result = await Observer.read(search.enumerator(), 1)
        let id = result.ids[0]
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ProviderStore(directory: root)
        let engine = ProviderEngine(remote: search.remote, store: store, userID: "me", settings: { (ProviderOptions(searchEnabled: true), nil) })
        SearchServer.detail()
        let item = try await engine.item(id)
        check(item.name == "one.jpg" && item.parent == "month:2024-12", "search identifier resolves before any listing")
        check(try await engine.thumbnail(id, large: false) == Data("thumbnail".utf8), "thumbnail")
        let download = try await engine.download(id, into: root, progress: Progress(totalUnitCount: 1))
        check(try Data(contentsOf: download.0) == Data("original".utf8) && download.1.identifier == id, "open original")
        check(await store.containers.isEmpty, "opening a result must not fabricate a month listing")
        check(await store.openedItems.map(\.identifier) == [id], "track only opened originals")
        let reopened = try ProviderStore(directory: root)
        let afterRestart = ProviderEngine(remote: search.remote, store: reopened, userID: "me", settings: { (ProviderOptions(), nil) })
        check(await afterRestart.knownItems().map(\.identifier) == [id], "the working set survives restart with search off")
        SearchServer.detail(["visibility": "locked"])
        let pending = try await afterRestart.changes()
        check(pending.changes.deleted == [id], "revoke an opened original that moved to Locked Folder")
        check(await afterRestart.knownItems().isEmpty, "revoked original no longer listed")
        let retry = try ProviderStore(directory: root)
        check(await retry.pending().changes.deleted == [id], "a failed report survives another restart")
        _ = try await retry.issueAnchor(acknowledging: pending)
        check(await retry.pending().changes.isEmpty, "only acknowledged revocations are forgotten")
        SearchServer.detail()
        _ = try await retry.trackOpened(item)
        let listed = try await retry.apply(container: item.parent, items: [item], signature: nil, now: Date())
        check(listed.isEmpty, "listing the parent adopts an already materialized result")
        check(await retry.openedItems.isEmpty, "listing takes over tracking")
        let removed = try await retry.apply(container: item.parent, items: [], signature: nil, now: Date())
        check(removed.deleted == [id], "ordinary folder refresh now handles removal")
        try await store.insert(item)
        let browsing = ProviderEngine(remote: search.remote, store: store, userID: "me", settings: { (ProviderOptions(), nil) })
        let count = SearchServer.requests.count
        _ = try await browsing.item(id)
        _ = try await browsing.thumbnail(id, large: false)
        check(SearchServer.requests.count == count + 1, "ordinary browsing only needs the thumbnail request")
        for change: [String: Any] in [["ownerId": "other"], ["visibility": "locked"], ["visibility": "hidden"], ["visibility": "archive"],
                                      ["isTrashed": true], ["isTrashed": NSNull()], ["isArchived": true],
                                      ["localDateTime": "2025-02-01T00:00:00Z"], ["id": "different"]] {
            SearchServer.detail(change)
            do { _ = try await engine.item(id); check(false, "stale item") } catch ProviderFailure.noSuchItem {}
            do { _ = try await engine.thumbnail(id, large: false); check(false, "stale thumbnail") } catch ProviderFailure.noSuchItem {}
            do { _ = try await engine.download(id, into: root, progress: Progress()); check(false, "stale download") } catch ProviderFailure.noSuchItem {}
        }
    }
}
