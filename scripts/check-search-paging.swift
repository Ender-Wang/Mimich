// Offline harness. Run from the repository root:
// python3 scripts/check-integration.py compiles this harness with production account services and grids.
import CryptoKit
import Foundation
import Synchronization

// Vault and UI stand-ins fail closed: this executable cannot read credentials or launch the app.
enum SidebarItem: Hashable { case library, album(String) }
struct AccountStore {
    struct Account { let serverURL: URL; let apiURL: URL; let credential: Credential }
}
enum AccountVault {
    struct Entry { let id: String; let account: AccountStore.Account; let userID: String; var name = ""; var email = ""; var offlineAuthorization: UUID? }
    static var legacyAccountForMigration: AccountStore.Account? { nil }
    @MainActor static var restoreReads = 0
    @MainActor static var testEntry: Entry?
    @MainActor static var testClient: ImmichClient?
    @MainActor static func loadEntries() throws -> [Entry] { restoreReads += 1; return testEntry.map { [$0] } ?? [] }
    enum ProxyProfile: Equatable { case configured(ServerProxy), invalid }
    static func proxyProfile(for key: String) throws -> ProxyProfile? { nil }
    static func proxy(for key: String) throws -> ServerProxy? { nil }
    static func resolve(_ profile: ProxyProfile?) throws -> ServerProxy? { precondition(profile == nil); return nil }
    @MainActor static func launchAccount() throws -> (entries: [Entry], selected: Entry?, profile: ProxyProfile?) {
        (try loadEntries(), testEntry, nil)
    }
    static func remove(_ id: String) throws { fatalError("No credential access") }
    static func revokeOfflineAuthorization(_ entry: Entry) throws { fatalError("No credential access") }
    static func select(_ id: String) throws { fatalError("No credential access") }
    static func save(account: AccountStore.Account, user: User) throws { fatalError("No credential access") }
    static func save(account: AccountStore.Account, user: User, proxy: ServerProxy?) throws { fatalError("No credential access") }
    static func saveProxy(_ proxy: ServerProxy?, for serverURL: URL) throws { fatalError("No credential access") }
    @MainActor static func client(for account: AccountStore.Account, proxy: ServerProxy? = nil) throws -> ImmichClient {
        guard let testClient else { fatalError("No credential access") }
        return testClient
    }
}
@MainActor final class MacIntegrationRouter {
    static let shared = MacIntegrationRouter()
    weak var app: AppModel?
    var destination: String?
}
struct SharingPresentation {}
struct ImmichWorkflowSummary {}
@MainActor final class WidgetFeedUpdater {
    static let shared = WidgetFeedUpdater()
    func start(_ services: AccountServices) {}
    func clear() {}
}

final class PagingProtocol: URLProtocol, @unchecked Sendable {
    static let requests = Mutex(0)
    static let completeSearch = Mutex(false)
    static let filteredLibrary = Mutex(false)
    static let delayPage = Mutex(false)
    static let delayVideoOpening = Mutex(false)
    static let holdIdentity = Mutex(false)
    static let mediaInfo = Mutex(false)
    static let delayed = Mutex<PagingProtocol?>(nil)
    private var delayedData: Data?
    // Assign Location: months that fail, months requested, and one month held until released.
    static let failingMonths = Mutex<Set<String>>([])
    static let monthRequests = Mutex<[String]>([])
    static let holdMonth = Mutex<String?>(nil)
    static let cancelledMonths = Mutex<Set<String>>([])
    static let keyboardFixture = Mutex(false)
    static let indexIDs = Mutex<[String]?>(nil)
    static let backgroundIndex = Mutex(false)
    static let omitClip = Mutex(false)
    static let detailRequests = Mutex<[[String]]>([])
    static let indexCount = Mutex<Int?>(nil)
    static let newerMonths = Mutex<[String]>([])
    static let indexCursor = Mutex(false)
    static let expectedFeed = Mutex<LibraryIndexStore.Feed?>(nil)
    static let checkingFilters = Mutex(false)
    static let repeatMemoryPage = Mutex(false)
    static let repeatMembershipPage = Mutex(false)
    static let membershipRequests = Mutex(0)
    static let catalogRequests = Mutex(0)
    static let thumbnailRequests = Mutex(0)

    func finishDelayed() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: delayedData!)
        client!.urlProtocolDidFinishLoading(self)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if Self.backgroundIndex.withLock({ $0 }) {
            let path = request.url!.path
            if path.hasSuffix("/thumbnail") {
                Self.thumbnailRequests.withLock { $0 += 1 }
                client!.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
                return
            }
            if path.hasSuffix("/timeline/buckets"),
               request.url?.query?.contains("tagId=test") == true || request.url?.query?.contains("albumId=offline-album") == true {
                Self.catalogRequests.withLock { $0 += 1 }
                client!.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            if path.hasSuffix("/view/folder") { Self.catalogRequests.withLock { $0 += 1 } }
            let response: String? = switch path {
            case _ where path.hasSuffix("/users/me/preferences"):
                #"{"tags":{"enabled":true},"folders":{"enabled":true},"memories":{"enabled":true}}"#
            case _ where path.hasSuffix("/tags"): #"[{"id":"test","name":"Test","value":"Test"}]"#
            case _ where path.hasSuffix("/view/folder/unique-paths"): #"["/test"]"#
            case _ where path.hasSuffix("/view/folder"): "[]"
            default: nil
            }
            if let response {
                delayedData = Data(response.utf8)
                finishDelayed()
                return
            }
        }
        if request.url!.path.hasSuffix("/memories/demo/assets") || request.url!.path.hasSuffix("/memories/demo") {
            let removal = request.url!.path.hasSuffix("/assets")
            assert(request.httpMethod == (removal ? "DELETE" : "PUT"))
            let response = removal ? #"[{"id":"a","success":true}]"#
                : #"{"id":"demo","type":"on_this_day","data":{"year":2025},"assets":[],"isSaved":true}"#
            client!.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client!.urlProtocol(self, didLoad: Data(response.utf8))
            client!.urlProtocolDidFinishLoading(self)
            return
        }
        if request.url!.path.hasSuffix("users/me"), Self.holdIdentity.withLock({ $0 }) {
            Self.delayed.withLock { $0 = self }
            return
        }
        if request.url!.path.hasSuffix("/stacks"), Self.backgroundIndex.withLock({ $0 }) {
            delayedData = Data("[]".utf8)
            finishDelayed()
            return
        }
        if request.url!.path.hasSuffix("/memories"), Self.backgroundIndex.withLock({ $0 }) {
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
            let first = query.contains { $0.name == "page" && $0.value == "1" } || Self.repeatMemoryPage.withLock { $0 }
            let photo: [String: Any] = ["id": "photo", "type": "IMAGE", "ownerId": "owner", "visibility": "timeline",
                                       "isFavorite": true, "isTrashed": false, "originalFileName": "a.jpg",
                                       "fileCreatedAt": "2026-01-01", "localDateTime": "2026-01-01"]
            let cards: [[String: Any]] = (first ? 0..<100 : 99..<101).map {
                ["id": "memory-\($0)", "type": "on_this_day", "data": ["year": 2025],
                 "assets": [photo], "isSaved": $0 == 100]
            }
            delayedData = try! JSONSerialization.data(withJSONObject: cards)
            finishDelayed()
            return
        }
        if request.httpMethod == "GET", request.url!.path.contains("timeline/bucket") {
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
            let trash = query.contains { $0.name == "isTrashed" && $0.value == "true" }
            if Self.backgroundIndex.withLock({ $0 }), trash || query.contains(where: { $0.name == "visibility" && $0.value == "archive" }) {
                if request.url!.path.hasSuffix("/buckets") {
                    delayedData = Data(#"[{"timeBucket":"2026-01-01","count":3}]"#.utf8)
                } else {
                    let payload: [String: Any] = [
                        "id": [trash ? "removed" : "archived", "locked", "other"], "ownerId": ["owner", "owner", "foreign"],
                        "visibility": ["archive", "locked", "archive"], "isImage": [true, true, true],
                        "isFavorite": [false, false, false], "isTrashed": [trash, trash, trash],
                        "ratio": [1.0, 1.0, 1.0], "fileCreatedAt": Array(repeating: "2026-01-01", count: 3),
                        "duration": [NSNull(), NSNull(), NSNull()], "thumbhash": ["hash", "hash", "hash"],
                        "livePhotoVideoId": [NSNull(), NSNull(), NSNull()]
                    ]
                    delayedData = try! JSONSerialization.data(withJSONObject: payload)
                }
                finishDelayed()
                return
            }
            if let ids = Self.indexIDs.withLock({ $0 }) {
                let background = Self.backgroundIndex.withLock { $0 }
                if let feed = Self.expectedFeed.withLock({ $0 }) {
                    let order = query.first { $0.name == "order" }?.value
                    let key = query.first { $0.name == "orderBy" }?.value
                    assert(order == (feed.ascending ? "asc" : nil))
                    assert(key == (feed.byUpload ? "createdAt" : nil))
                }
                if query.contains(where: { $0.name == "isFavorite" && $0.value == "true" }) {
                    assert(!query.contains { $0.name == "withPartners" })
                } else if !Self.checkingFilters.withLock({ $0 }) || background {
                    assert(query.contains { $0.name == "withPartners" && $0.value == String(!background) })
                }
                if background {
                    assert(query.contains { $0.name == "withStacked" && $0.value == "false" })
                    assert(query.contains { $0.name == "visibility" && $0.value == "timeline" })
                    assert(!query.contains { ["isFavorite", "orderBy", "order"].contains($0.name) })
                }
                let newer = Self.newerMonths.withLock { $0 }
                if let month = query.first(where: { $0.name == "timeBucket" })?.value {
                    let ids = newer.contains(month) ? [month] : ids
                    Self.monthRequests.withLock { $0.append(month) }
                    if background, Self.failingMonths.withLock({ $0.contains(month) }) {
                        client!.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                        return
                    }
                    let object: [String: Any] = [
                        "id": ids, "ownerId": ids.map { $0 == "foreign" ? "other" : "owner" }, "visibility": ids.map { _ in "timeline" },
                        "isImage": ids.map { $0 != "clip" }, "isFavorite": ids.map { $0 == "photo" }, "isTrashed": ids.map { _ in false },
                        "thumbhash": ids.map { _ in "hash" }, "ratio": ids.map { _ in 1.5 }, "duration": ids.map { _ in NSNull() },
                        "fileCreatedAt": ids.map { _ in month }, "livePhotoVideoId": ids.map { _ in NSNull() },
                        "createdAt": ids.map { _ in "2026-01-22T12:00:00Z" },
                    ]
                    delayedData = try! JSONSerialization.data(withJSONObject: object)
                    if Self.holdMonth.withLock({ $0 == month }) {
                        Self.delayed.withLock { $0 = self }
                        return
                    }
                } else {
                    let count = Self.indexCount.withLock { $0 } ?? ids.count
                    var buckets: [[String: Any]] = newer.map { ["timeBucket": $0, "count": 1] }
                    if !ids.isEmpty { buckets.append(["timeBucket": "2026-01-01", "count": count]) }
                    delayedData = try! JSONSerialization.data(withJSONObject: buckets)
                }
                finishDelayed()
                return
            }
            assert(query.contains { $0.name == "withCoordinates" && $0.value == "true" }, "Assign Location needs coordinates")
            let month = query.first { $0.name == "timeBucket" }?.value
            let data: Data
            if let month {
                Self.monthRequests.withLock { $0.append(month) }
                if Self.cancelledMonths.withLock({ $0.contains(month) }) {
                    client!.urlProtocol(self, didFailWithError: URLError(.cancelled))
                    return
                }
                if Self.failingMonths.withLock({ $0.contains(month) }) {
                    client!.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
                    client!.urlProtocol(self, didLoad: Data(#"{"message":"Simulated month failure"}"#.utf8))
                    client!.urlProtocolDidFinishLoading(self)
                    return
                }
                // March is fully located; the others each hold one owned and one partner item without a location.
                let located = !Self.keyboardFixture.withLock { $0 } && month.hasPrefix("2026-03")
                let object: [String: Any] = [
                    "id": ["\(month)-located", "\(month)-missing", "\(month)-partner"], "ownerId": ["owner", "owner", "other"],
                    "isImage": [true, true, true], "isFavorite": [false, false, false], "isTrashed": [false, false, false],
                    "thumbhash": [NSNull(), NSNull(), NSNull()], "ratio": [1, 1, 1], "duration": [NSNull(), NSNull(), NSNull()],
                    "fileCreatedAt": [month, month, month], "livePhotoVideoId": [NSNull(), NSNull(), NSNull()],
                    "latitude": [56.2, located ? 56.2 as Any : NSNull(), NSNull()], "longitude": [10.1, located ? 10.1 as Any : NSNull(), NSNull()],
                ]
                data = try! JSONSerialization.data(withJSONObject: object)
                if Self.holdMonth.withLock({ $0 == month }) {
                    delayedData = data
                    Self.delayed.withLock { $0 = self }
                    return
                }
            } else {
                data = Data((Self.keyboardFixture.withLock { $0 }
                    ? #"[{"timeBucket":"2026-03-01","count":3},{"timeBucket":"2026-02-01","count":3}]"#
                    : #"[{"timeBucket":"2026-03-01","count":3},{"timeBucket":"2026-02-01","count":3},{"timeBucket":"2026-01-01","count":3}]"#).utf8)
            }
            client!.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client!.urlProtocol(self, didLoad: data)
            client!.urlProtocolDidFinishLoading(self)
            return
        }
        if request.url!.path.hasSuffix("server/version"), Self.mediaInfo.withLock({ $0 }) || Self.backgroundIndex.withLock({ $0 }) {
            delayedData = Data(#"{"major":3,"minor":2,"patch":0}"#.utf8)
            finishDelayed()
            return
        }
        if request.url!.path.hasSuffix("server/version"), Self.expectedFeed.withLock({ $0 != nil }) {
            delayedData = Data(#"{"major":3,"minor":0,"patch":0}"#.utf8)
            finishDelayed()
            return
        }
        if request.httpMethod == "GET" {
            let features = request.url!.path.hasSuffix("server/features")
            let response = HTTPURLResponse(url: request.url!, statusCode: features ? 200 : 404, httpVersion: nil, headerFields: nil)!
            client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client!.urlProtocol(self, didLoad: Data((features ? #"{"smartSearch":true}"# : #"{"message":"Not available"}"#).utf8))
            client!.urlProtocolDidFinishLoading(self)
            return
        }
        Self.requests.withLock { $0 += 1 }
        if request.url!.path.hasSuffix("search/large-assets") {
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            assert(!query.contains { $0.name == "isFavorite" }, "Boolean strings fail the large-assets query DTO")
            assert(query.contains { $0.name == "type" && $0.value == "IMAGE" })
            let data = Data(#"[{"id":"large-favorite","ownerId":"owner","type":"IMAGE","originalFileName":"a.jpg","fileCreatedAt":"2025-01-01","localDateTime":"2025-01-01","isFavorite":true,"isTrashed":false},{"id":"large-other","ownerId":"owner","type":"IMAGE","originalFileName":"b.jpg","fileCreatedAt":"2025-01-01","localDateTime":"2025-01-01","isFavorite":false,"isTrashed":false}]"#.utf8)
            client!.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client!.urlProtocol(self, didLoad: data)
            client!.urlProtocolDidFinishLoading(self)
            return
        }
        if request.httpMethod == "PUT", request.url!.path.hasSuffix("assets") {
            client!.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client!.urlProtocolDidFinishLoading(self)
            return
        }
        var requestData = request.httpBody ?? Data()
        if requestData.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                requestData.append(contentsOf: buffer.prefix(count))
            }
        }
        let body = try! JSONSerialization.jsonObject(with: requestData) as! [String: Any]
        if Self.mediaInfo.withLock({ $0 }) {
            precondition(request.url!.path.hasSuffix("search/metadata"))
            let filter = body["filter"] as? [String: Any]
            let branches = filter?["or"] as? [[String: [String: String]]]
            precondition(branches == [["id": ["eq": "cached"]]])
            precondition(body["withExif"] as? Bool == true && body["withStacked"] as? Bool == true)
            delayedData = Data(#"""
                {"assets":{"items":[{"id":"cached","type":"IMAGE","ownerId":"owner","visibility":"timeline",
                "originalFileName":"Local.jpg","fileCreatedAt":"2026-12-11","localDateTime":"2026-12-11",
                "isFavorite":true,"isTrashed":false,"exifInfo":{"make":"Camera","iso":100}}]}}
                """#.utf8)
            finishDelayed()
            return
        }
        if Self.backgroundIndex.withLock({ $0 }), let filter = body["filter"] as? [String: Any],
           let branches = filter["or"] as? [[String: [String: String]]] {
            precondition(body["withExif"] as? Bool == true && body["withStacked"] as? Bool == true)
            let ids = branches.map { $0["id"]!["eq"]! }
            Self.detailRequests.withLock { $0.append(ids) }
            let omitClip = Self.omitClip.withLock { $0 }
            let items = ids.filter { !omitClip || $0 != "clip" }.map { id -> [String: Any] in
                var item: [String: Any] = [
                    "id": id, "type": id == "clip" ? "VIDEO" : "IMAGE", "ownerId": "owner",
                    "originalFileName": "test.jpg", "fileCreatedAt": "2026-01-01", "localDateTime": "2026-01-01",
                    "isFavorite": false, "isTrashed": false, "visibility": "timeline"
                ]
                if id == "photo" { item["exifInfo"] = ["model": "Camera"] }
                if id == "clip" { item["exifInfo"] = ["make": " "] }
                return item
            }
            delayedData = try! JSONSerialization.data(withJSONObject: ["assets": ["items": items]])
            finishDelayed()
            return
        }
        let tagQuery = body["tagIds"] != nil
        if Self.backgroundIndex.withLock({ $0 }), tagQuery || body["withExif"] as? Bool == true {
            if tagQuery {
                assert(body["tagIds"] as? [String] == ["test"] && body["visibility"] as? String == "timeline")
                Self.membershipRequests.withLock { $0 += 1 }
            }
            let first = ((body["page"] as? Int ?? 1) == 1 && body["cursor"] == nil)
                || (tagQuery && Self.repeatMembershipPage.withLock { $0 })
            let item: [String: Any] = [
                "id": first ? "clip" : "photo", "type": first ? "VIDEO" : "IMAGE", "ownerId": "owner",
                "originalFileName": "test.jpg", "fileCreatedAt": "2026-01-01", "localDateTime": "2026-01-01",
                "isFavorite": false, "isTrashed": false, "visibility": "timeline",
                "exifInfo": first ? ["make": " "] : ["model": "Camera"]
            ]
            var assets: [String: Any] = ["items": [item]]
            if first { assets[tagQuery ? "nextCursor" : "nextPage"] = tagQuery ? "next" : "2" }
            delayedData = try! JSONSerialization.data(withJSONObject: ["assets": assets])
            finishDelayed()
            return
        }
        let created = (body["filter"] as? [String: Any])?["createdAt"] as? [String: String]
        if let start = created?["gte"] ?? body["createdAfter"] as? String {
            let end = created?["lt"] ?? body["createdBefore"] as? String
            let january = start == "2026-01-01T00:00:00Z"
            assert(end == (january ? "2026-02-01T00:00:00Z" : "2026-03-01T00:00:00Z"))
            let first = created == nil ? body["page"] as? Int == 1 : body["cursor"] == nil
            func asset(_ id: String, _ date: String, camera: String = "Test") -> [String: Any] {
                ["id": id, "type": "IMAGE", "originalFileName": "test.jpg", "createdAt": date,
                 "fileCreatedAt": "2023-05-01", "localDateTime": "2023-05-01", "isFavorite": false,
                 "isTrashed": false, "exifInfo": ["make": camera]]
            }
            var assets: [String: Any] = ["items": [asset("no-camera", start, camera: " ")]]
            if january && first {
                assets["items"] = [asset("late", "2026-01-31T23:59:59Z")]
                assets[created == nil ? "nextPage" : "nextCursor"] = "2"
            } else if january {
                assets["items"] = [asset("early", start), asset("next-month", end!), asset("no-camera", start, camera: "")]
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client!.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: ["assets": assets]))
            client!.urlProtocolDidFinishLoading(self)
            return
        }
        if Self.filteredLibrary.withLock({ $0 }) {
            if let feed = Self.expectedFeed.withLock({ $0 }) {
                assert(body["order"] as? String == (feed == .videosOldest ? "asc" : "desc"))
            }
            let type = body["type"] as! String
            assert(type == "IMAGE" || type == "VIDEO")
            assert(body["visibility"] as? String == "timeline")
            let cursor = Self.indexCursor.withLock { $0 }
            let page = body["page"] as? Int ?? Int(body["cursor"] as! String)!
            if cursor && page > 1 { assert(body["page"] == nil) }
            let date = type == "VIDEO" ? "2025-0\(4 - page)-01T00:00:00Z" : "2025-01-01T00:00:00Z"
            let item: [String: Any] = ["id": "filtered-\(page)", "ownerId": "owner", "type": type,
                "originalFileName": type == "VIDEO" ? "a.mp4" : "a.jpg", "fileCreatedAt": date,
                "localDateTime": date, "isFavorite": body["isFavorite"] as? Bool ?? false, "isTrashed": false,
                "visibility": page == 2 ? "hidden" : "timeline"]
            var assets: [String: Any] = ["items": [item]]
            if page < 3 && !(type == "VIDEO" && body["isFavorite"] as? Bool == true) {
                assets[cursor ? "nextCursor" : "nextPage"] = String(page + 1)
            }
            let data = try! JSONSerialization.data(withJSONObject: ["assets": assets])
            if (page == 2 && Self.delayPage.withLock({ $0 })) || (page == 1 && Self.delayVideoOpening.withLock({ $0 })) {
                delayedData = data
                Self.delayed.withLock { $0 = self }
                return
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client!.urlProtocol(self, didLoad: data)
            client!.urlProtocolDidFinishLoading(self)
            return
        }
        if body["isFavorite"] as? Bool == true || body["filter"] != nil {
            assert(body["withExif"] as? Bool == true, "Ranking needs EXIF file sizes")
            let modern = body["filter"] != nil
            if modern {
                let filter = body["filter"] as! [String: Any]
                assert((filter["isFavorite"] as! [String: Bool])["eq"] == true)
                assert((filter["type"] as! [String: String])["eq"] == "IMAGE")
                assert((body["orderBy"] as! [String: String])["field"] == "fileSizeInBytes")
                assert(body["type"] == nil && body["order"] == nil, "New and legacy shapes cannot be mixed")
            }
            let second = body["page"] as? Int == 2
            let item: [String: Any] = ["id": second ? "larger-favorite" : "large-favorite", "ownerId": "owner", "type": "IMAGE",
                "originalFileName": "a.jpg", "fileCreatedAt": "2025-01-01", "localDateTime": "2025-01-01",
                "isFavorite": true, "isTrashed": false, "exifInfo": ["fileSizeInByte": second ? 1000 : 500]]
            var assets: [String: Any] = ["items": [item]]
            if !modern && !second { assets["nextPage"] = "2" }
            client!.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client!.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: ["assets": assets]))
            client!.urlProtocolDidFinishLoading(self)
            return
        }
        if body["type"] as? String == "VIDEO" {
            assert(body["visibility"] as? String == "timeline", "Videos must exclude hidden Live Photo components and archived assets on every page")
        } else {
            assert(body["visibility"] == nil, "Filename and advanced searches must retain their own visibility rules")
        }
        let firstPage = body["page"] as? Int == 1
        let data = Data((firstPage ? #"{"assets":{"items":[{"id":"asset-a","ownerId":"owner","type":"IMAGE","originalFileName":"a.jpg","fileCreatedAt":"2025-01-01T00:00:00Z","localDateTime":"2025-01-01T00:00:00Z","isFavorite":false,"isTrashed":false}],"nextPage":"2"}}"# : #"{"message":"Simulated page failure"}"#).utf8)
        let response = HTTPURLResponse(url: request.url!, statusCode: firstPage ? 200 : 500, httpVersion: nil, headerFields: nil)!
        var responseData = data
        if Self.completeSearch.withLock({ $0 }) {
            var object = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
            var assets = object["assets"] as! [String: Any]
            assets.removeValue(forKey: "nextPage")
            var items = assets["items"] as! [[String: Any]]
            if body["type"] as? String == "VIDEO" {
                items[0]["type"] = "VIDEO"; items[0]["visibility"] = "timeline"
                items[0]["duration"] = "00:00:01.000"
            }
            var locked = items[0]
            locked["id"] = "locked-asset"; locked["visibility"] = "locked"
            items.append(locked)
            var motion = items[0]
            motion["id"] = "live-photo-motion"; motion["type"] = "VIDEO"; motion["visibility"] = "hidden"
            items.append(motion)
            assets["items"] = items; object["assets"] = assets
            responseData = try! JSONSerialization.data(withJSONObject: object)
        }
        if body["originalFileName"] as? String == "delayed-search" {
            delayedData = responseData
            Self.delayed.withLock { $0 = self }
            return
        }
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: responseData)
        client!.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private extension LibraryIndexStore {
    func savedPlaceRows() throws -> [[String]] {
        try open().query("""
            SELECT kind,key,payload,expires FROM metadata WHERE kind IN ('place','placeStatus') ORDER BY kind,key
            """, [])
    }

    func setPlaceDeadline(_ key: String, days: Int) throws {
        try open().run("UPDATE metadata SET expires=? WHERE kind='place' AND key=?",
                       [String(Date().addingTimeInterval(Double(days) * 86400).timeIntervalSince1970), key])
    }
}

@main struct CheckSearchPaging {
    static func checkIndexMapping() async throws {
        let buckets = (1...8).map { TimeBucket(timeBucket: String($0), count: 2) }
        var saved = IndexedCardTimeline()
        for bucket in buckets {
            saved.months[bucket.timeBucket] = []
            saved.counts[bucket.timeBucket] = bucket.count
        }
        saved.counts["8"] = 1
        let first = try saved.plan(buckets, force: false)
        assert(first.refresh == ["1", "2", "3", "4", "8"])
        saved.cursor = first.cursor
        let next = try saved.plan(buckets, force: false)
        assert(next.refresh == ["1", "2", "5", "6", "8"])
        let full = try saved.plan(buckets, force: true)
        assert(full.refresh.count == buckets.count)
        do {
            _ = try saved.plan(buckets + buckets, force: false)
            assertionFailure("Duplicate bucket keys")
        } catch {}
        var columns = TimeBucketAssets(id: ["b", "a"], isImage: [true, true], isFavorite: [true, false],
            isTrashed: [false, false], thumbhash: ["hash", nil], ratio: [2, 1.5], projectionType: ["EQUIRECTANGULAR", nil],
            duration: [nil, nil], fileCreatedAt: ["2026-01-02T00:00:00Z", "2026-01-01T00:00:00Z"],
            livePhotoVideoId: [nil, "motion"], visibility: ["timeline", "timeline"], ownerId: ["me", "me"],
            stack: [["stack", "3"], nil], latitude: [1, 2])
        let month = try await LibraryIndex.Month.decode(columns, key: "jan", owner: "me")
        let restored = month.unit.rows!.map(AssetItem.init(indexed:))
        assert(restored.map(\.id) == ["b", "a"] && restored.map(\.date) == month.items.map(\.date))
        assert(restored[0].gridRatio == 1 && restored[0].ratio == 2 && restored[0].stackCount == 3)
        assert(restored[1].livePhotoVideoID == "motion")
        assert(restored.map(\.latitude) == [1, 2] && restored.allSatisfy { $0.longitude == nil })
        columns.ownerId = ["me", "partner"]
        let mixed = try await LibraryIndex.Month.decode(columns, key: "jan", owner: "me")
        assert(mixed.items.count == 2 && mixed.unit.rows == nil)
        columns.ownerId = nil
        let unknown = try await LibraryIndex.Month.decode(columns, key: "jan", owner: "me")
        assert(unknown.unit.rows == nil)
        columns.ownerId = ["me", "me"]
        columns.visibility = nil
        let missing = try await LibraryIndex.Month.decode(columns, key: "jan", owner: "me")
        assert(missing.unit.rows == nil)
        columns.visibility = ["timeline", "locked"]
        let locked = try await LibraryIndex.Month.decode(columns, key: "jan", owner: "me")
        assert(locked.items.map(\.id) == ["b"] && locked.unit.rows == nil)
        let broken = TimeBucketAssets(id: ["a"], isImage: [], isFavorite: [], isTrashed: [], thumbhash: [],
            ratio: [], duration: [], fileCreatedAt: [], livePhotoVideoId: [])
        do {
            _ = try await LibraryIndex.Month.decode(broken, key: "jan", owner: "me")
            assertionFailure("Malformed columns")
        } catch {
            let failure = error as NSError
            assert(failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCannotParseResponse)
        }
    }

    @MainActor static func checkBrowsing() {
        let name = "WindowBrowsingChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("Shared", forKey: "albums.filter")
        defaults.set("Title", forKey: "albums.sortBy")
        defaults.set(true, forKey: "people.includeHidden")
        defaults.set("Favorites", forKey: "grid.library.show")
        defaults.set("invalid", forKey: "grid.tag.order")

        let first = WindowBrowsing(account: "one", defaults: defaults)
        let second = WindowBrowsing(account: "one", defaults: defaults)
        assert(first.albumSort == .title && first.albumFilter == .all)
        assert(!first.peopleOptions.withHidden && !first[.library].isFiltered)
        assert(first[.explore(.tag("a"))].order == .newestFirst)
        first.albumFilter = .owned
        first.albumGrouping = .year
        first.albumSort = .itemCount
        first.savedMemories = true
        first.hideExpired = true
        first.expandedFolders = ["folder"]
        first.placesGroup = .country
        first.placeSort = .mostItems
        first.heatmap = true
        first.peopleOptions.show = .favorites
        first.peopleOptions.includeHidden = true
        first.leavePeople()
        assert(first.peopleOptions.show == .favorites && !first.peopleOptions.withHidden)
        first.peopleOptions.show = .hidden
        first.leavePeople()
        assert(!first.peopleOptions.isFiltered)
        first.library.row("people").update(.init()) { $0.offset = 180 }
        first[.person("a")].show = .favorites
        first[.person("a")].order = .oldestFirst
        first[.explore(.tag("a"))].mediaType = .videos
        first[.geolocation].showAllItems()
        assert(!first[.person("b")].isFiltered && !first[.explore(.tag("b"))].isFiltered)
        assert(!first[.geolocation].hidesLocated)
        assert(second.albumFilter == .all && second.albumSort == .title && !second.heatmap)
        assert(second.library.row("people").mark(for: .init()).offset == 0)
        assert(second[.person("a")].order == .newestFirst && !second[.person("a")].isFiltered)

        let reopened = WindowBrowsing(account: "one", defaults: defaults)
        let other = WindowBrowsing(account: "two", defaults: defaults)
        assert(reopened.albumFilter == .all && reopened.albumGrouping == .year && reopened.albumSort == .itemCount)
        assert(!reopened.savedMemories && !reopened.hideExpired && reopened.expandedFolders.isEmpty)
        assert(reopened.heatmap && reopened.placesGroup == .country && reopened.placeSort == .mostItems)
        assert(reopened[.person("a")].order == .oldestFirst && !reopened[.person("a")].isFiltered)
        assert(reopened[.geolocation].hidesLocated && !reopened[.explore(.tag("a"))].isFiltered)
        assert(other.albumSort == .title && other.albumGrouping == .none && !other.heatmap)
        assert(other[.person("a")].order == .newestFirst)
    }

    @MainActor static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PagingProtocol.self]
        let url = URL(string: "https://demo.immich.app/api")!
        let client = ImmichClient(serverURL: url, apiURL: url, credential: nil, session: URLSession(configuration: config))
        defer { client.session.invalidateAndCancel() }
        try await checkIndexMapping()
        if CommandLine.arguments.contains("--place-sync") {
            try await checkPlaceSync(client)
            await checkViewerPlace(client, User(id: "owner", email: "", name: ""))
            print("Place sync and viewer checks passed")
            return
        }
        if CommandLine.arguments.contains("--offline-launch") {
            try await checkBackgroundIndex(client, User(id: "owner", email: "", name: ""))
            try await checkOfflineFirstPaint(client: client)
            print("Managed catalog launch checks passed")
            return
        }
        try await checkOfflineMapCatalog()
        checkBrowsing()
        assert(GridSource.geolocation.excludesArchived && GridSource.largeFiles.excludesArchived)
        assert(!GridSource.explore(.tag("tag")).excludesArchived)
        let app = AppModel()
        async let firstRestore: Void = app.restore()
        async let secondRestore: Void = app.restore()
        _ = await (firstRestore, secondRestore)
        assert(AccountVault.restoreReads == 1)
        guard case .signedOut = app.phase else { fatalError("Empty test vault must sign out") }
        let user = User(id: "owner", email: "", name: "")
        try await checkCameraUploadOrder(client)
        try await checkOpeningOrders(client, user)
        try await checkCatalogSort(client, user)
        try await checkCatalogFilters(client, user)
        try await checkIndexedTimeline(client, user)
        try await checkPlaceSync(client)
        try await checkBackgroundIndex(client, user)
        await checkViewerPlace(client, user)
        try await checkOfflineFirstPaint(client: client)
        let services = AccountServices(client: client, user: user, cacheUserID: "test")
        let passwordUser = User(id: "password-test", email: "", name: "", shouldChangePassword: true, isAdmin: false)
        for credential: Credential? in [.accessToken("test"), .apiKey("test"), nil] {
            let passwordClient = ImmichClient(serverURL: url, apiURL: url, credential: credential, session: client.session)
            let passwordServices = AccountServices(client: passwordClient, user: passwordUser, cacheUserID: "password-test")
            assert(passwordServices.requiresPasswordChange == (credential == .accessToken("test")))
            let unknownUserServices = AccountServices(client: passwordClient, user: nil, cacheUserID: "password-test")
            assert(!unknownUserServices.requiresPasswordChange)
        }
        let session = LibrarySession(services: services)
        let secondWindow = LibrarySession(services: services)
        try await checkVideoPosition(secondWindow)
        assert(session.pipeline === secondWindow.pipeline && session.upload === secondWindow.upload)
        assert(session.metadata !== secondWindow.metadata && session.sharing !== secondWindow.sharing)
        session.albumActions.newAlbum()
        assert(!secondWindow.albumActions.creating)
        session.metadata.imageRevision += 1
        assert(secondWindow.metadata.imageRevision == 1)
        session.sharing.linksAvailable = false
        assert(!secondWindow.sharing.linksAvailable)
        for source in [GridSource.videos, .search("cat"), .filteredSearch(SearchQuery())] {
            PagingProtocol.requests.withLock { $0 = 0 }
            let model = session.gridModel(for: source)
            await model.reload()
            assert(model.totalCount == 1 && model.state == .loaded)
            if source == .videos { checkDateModes(model, assetID: "asset-a") }
            assert(model.canMutate(["asset-a"]) && !model.canMutate(["unknown"]) && !model.canMutate([]))
            assert(!session.gridModel(for: .trash).canMutate(["asset-a"]))
            model.cellAppeared(section: 0, item: 0)
            for _ in 0..<100 where model.lastError == nil { try await Task.sleep(for: .milliseconds(10)) }
            assert(model.lastError != nil)
            model.lastError = nil
            for _ in 0..<20 { model.cellAppeared(section: 0, item: 0) }
            let neighbor = await model.neighbor(of: "asset-a", delta: 1)
            assert(neighbor == nil)
            try await Task.sleep(for: .milliseconds(20))
            assert(PagingProtocol.requests.withLock { $0 } == 2 && model.lastError == nil)
            await model.reload()
            model.cellAppeared(section: 0, item: 0)
            for _ in 0..<100 where model.lastError == nil { try await Task.sleep(for: .milliseconds(10)) }
            assert(model.lastError != nil && PagingProtocol.requests.withLock { $0 } == 4)
        }
        await services.bootstrap()
        services.notificationTask?.cancel()
        assert(session.features.smartSearch)
        PagingProtocol.completeSearch.withLock { $0 = true }
        var videos = SearchQuery()
        videos.mediaType = "VIDEO"
        let filteredVideos = session.gridModel(for: .filteredSearch(videos))
        await filteredVideos.reload()
        assert(filteredVideos.totalCount == 1 && filteredVideos.item("asset-a")?.isVideo == true,
               "Keep short standalone videos and exclude hidden Live Photo motion clips")
        var sortedQuery = SearchQuery()
        sortedQuery.text = "cached"
        sortedQuery.sort = .newest
        let newest = session.gridModel(for: .filteredSearch(sortedQuery))
        await newest.reload()
        assert(newest.state == .loaded && newest.totalCount == 1)
        let requestCount = PagingProtocol.requests.withLock { $0 }
        sortedQuery.sort = .oldest
        let oldest = session.gridModel(for: .filteredSearch(sortedQuery))
        await oldest.loadIfNeeded()
        assert(oldest.state == .loaded && oldest.totalCount == 1)
        assert(PagingProtocol.requests.withLock { $0 } == requestCount, "Changing date direction must reuse completed results")
        await oldest.reload()
        assert(PagingProtocol.requests.withLock { $0 } == requestCount + 1, "Refresh must bypass the reused results")
        PagingProtocol.completeSearch.withLock { $0 = false }
        let previousQuery = sortedQuery
        var nextQuery = SearchQuery()
        nextQuery.mode = .fileName
        nextQuery.text = "delayed-search"
        let pendingSearch = Task { await session.prepareSearch(nextQuery) }
        for _ in 0..<100 where PagingProtocol.delayed.withLock({ $0 == nil }) { try await Task.sleep(for: .milliseconds(10)) }
        let pendingResponse = PagingProtocol.delayed.withLock { let current = $0; $0 = nil; return current }!
        assert(session.gridModel(for: .filteredSearch(previousQuery)) === oldest && oldest.totalCount == 1)
        pendingResponse.finishDelayed()
        let publishedSearch = await pendingSearch.value
        assert(publishedSearch?.totalCount == 1 && session.gridModel(for: .filteredSearch(nextQuery)) === publishedSearch)
        let foreignServices = AccountServices(client: client, user: User(id: "other", email: "", name: ""), cacheUserID: "foreign")
        let foreignWindow = LibrarySession(services: foreignServices)
        let foreignGrid = foreignWindow.gridModel(for: .search("cat"))
        await foreignGrid.reload()
        assert(!foreignGrid.canMutate(["asset-a"]) && !foreignGrid.canDelete(["asset-a"]))
        let columns = try JSONDecoder().decode(TimeBucketAssets.self, from: Data(#"{"id":["public","private"],"visibility":["timeline","locked"],"ownerId":["owner","owner"],"isImage":[true,true],"isFavorite":[false,false],"isTrashed":[false,false],"thumbhash":[null,null],"ratio":[1,1],"duration":[null,null],"fileCreatedAt":["2026-01-01","2026-01-01"],"livePhotoVideoId":[null,null]}"#.utf8))
        assert(AssetItem.from(columns).map(\.id) == ["public"])
        let library = session.gridModel(for: .library)
        // Reveal must page past a fully hidden page, also when the target shares a loaded month.
        session.browsing[.library].mediaType = .photos
        assert(secondWindow.browsing[.library].mediaType == .all)
        PagingProtocol.filteredLibrary.withLock { $0 = true }
        await library.reload()
        assert(library.totalCount == 1)
        checkDateModes(library, assetID: "filtered-1")
        let target = try JSONDecoder().decode(AssetResponse.self, from: Data(#"{"id":"filtered-3","type":"IMAGE","originalFileName":"a.jpg","fileCreatedAt":"2025-01-01T00:00:00Z","localDateTime":"2025-01-01T00:00:00Z","isFavorite":false,"isTrashed":false}"#.utf8))
        let beforeReveal = PagingProtocol.requests.withLock { $0 }
        let video = try JSONDecoder().decode(AssetResponse.self, from: Data(#"{"id":"video","type":"VIDEO","originalFileName":"a.mp4","fileCreatedAt":"2025-01-01","localDateTime":"2025-01-01","isFavorite":false,"isTrashed":false}"#.utf8))
        try await library.loadForReveal(video)
        assert(PagingProtocol.requests.withLock { $0 } == beforeReveal, "An excluded media type must not scan the library")
        try await library.loadForReveal(target)
        assert(library.item(target.id) != nil && library.totalCount == 2)
        for mode in LibraryMode.allCases {
            let slices = library.dateGroups(for: mode).flatMap(\.slices)
            assert(slices.count == 1 && slices[0].indices == 0..<2, "A new page must update every grouping")
        }
        assert(library.item("filtered-2") == nil)
        // A page started by reveal must not append into a newer arrangement after reloading.
        await library.reload()
        PagingProtocol.delayPage.withLock { $0 = true }
        let reveal = Task { try await library.loadForReveal(target) }
        for _ in 0..<100 where PagingProtocol.delayed.withLock({ $0 == nil }) { try await Task.sleep(for: .milliseconds(10)) }
        let delayed = PagingProtocol.delayed.withLock { value in let result = value; value = nil; return result }!
        session.browsing[.library].show = .favorites
        await library.reload()
        delayed.finishDelayed()
        do { try await reveal.value; assertionFailure("Stale reveal should cancel") } catch is CancellationError {}
        assert(library.totalCount == 1 && library.item(target.id) == nil)
        let beforeExcluded = PagingProtocol.requests.withLock { $0 }
        try await library.loadForReveal(target)
        assert(PagingProtocol.requests.withLock { $0 } == beforeExcluded, "Non-favorites must not scan a favorites-filtered library")
        await library.setFavorite(["filtered-1"], false)
        assert(library.totalCount == 0, "Unfavoriting must remove an item from a favorites-filtered grid")
        session.browsing[.library].show = .all
        PagingProtocol.delayPage.withLock { $0 = false }
        PagingProtocol.filteredLibrary.withLock { $0 = false }
        session.browsing[.library].mediaType = .all
        try await checkAssignLocation(session)
        let largeFavorites = try await client.assetsLargeFiles(type: "IMAGE", isFavorite: true)
        assert(largeFavorites.map(\.id) == ["larger-favorite", "large-favorite"], "Legacy ranking must include matching favorites from later pages")
        let modernFavorites = try await client.assetsLargeFiles(type: "IMAGE", isFavorite: true, serverVersion: .init(major: 3, minor: 3, patch: 5))
        assert(modernFavorites.map(\.id) == ["large-favorite"])
        let largeAll = try await client.assetsLargeFiles(type: "IMAGE")
        assert(largeAll.count == 2)
        var query = SearchQuery()
        query.text = "first"
        weak let previous = session.gridModel(for: .filteredSearch(query))
        assert(previous != nil)
        query.text = "second"
        let current = session.gridModel(for: .filteredSearch(query))
        assert(previous == nil, "Previous searches must be evicted")
        assert(session.gridModel(for: .filteredSearch(query)) === current)
        assert(session.gridModel(for: .library) === library)
        let firstPrivateGrid = session.gridModel(for: .search("privacy"))
        let secondPrivateGrid = secondWindow.gridModel(for: .search("privacy"))
        await firstPrivateGrid.reload()
        await secondPrivateGrid.reload()
        firstPrivateGrid.open("asset-a")
        secondPrivateGrid.open("asset-a")
        var closedViewers = 0
        session.closeViewer = { closedViewers += 1 }
        secondWindow.closeViewer = { closedViewers += 1 }
        services.removeFromGrids(["asset-a"])
        assert(closedViewers == 2 && firstPrivateGrid.viewerID == nil && secondPrivateGrid.viewerID == nil)
        assert(services.hiddenAssetIDs == ["asset-a"])
        // Locked Folder: its own grid source, uncached client, pipeline and files. Access errors check the unlock
        // instead of signing out, and discarding removes the files.
        assert(AssetItem.from(columns, includingLocked: true).map(\.id) == ["public", "private"])
        assert(GridSource.locked.timelineQuery?.visibility == "locked" && !GridSource.locked.excludesArchived)
        let lockedMedia = LockedFolderMedia(account: client)
        let lockedWindow = LibrarySession(services: services, lockedFolder: lockedMedia)
        assert(!lockedWindow.gridModel(for: .locked).isPaged)
        assert(lockedWindow.client === lockedMedia.client && lockedWindow.pipeline === lockedMedia.pipeline)
        assert(lockedWindow.pipeline !== session.pipeline && session.client === client)
        assert(lockedMedia.client.session.configuration.urlCache == nil)
        let lockedRoot = lockedMedia.client.transferRoot!
        assert(lockedRoot.deletingLastPathComponent().standardizedFileURL.path == MacTransferCache.lockedRoot.standardizedFileURL.path)
        assert(lockedMedia.client.with(credential: .accessToken("renewed")).transferRoot == lockedRoot)
        var lockedFailures = 0, signOuts = 0
        lockedMedia.onRequestFailed = { lockedFailures += 1 }
        services.onUnauthorized = { signOuts += 1 }
        lockedWindow.handle(ImmichError.unauthorized(nil))
        lockedWindow.handle(CancellationError())
        assert(lockedFailures == 1 && signOuts == 0)
        session.handle(ImmichError.unauthorized(nil))
        assert(signOuts == 1)
        services.onUnauthorized = {}
        try FileManager.default.createDirectory(at: lockedRoot.appendingPathComponent("Previews"), withIntermediateDirectories: true)
        lockedMedia.discard()
        assert(!FileManager.default.fileExists(atPath: lockedRoot.path))
        assert(lockedMedia.isDiscarded)
        let now = Date()
        var inactivity = LockedFolderInactivity()
        inactivity.resignActive(now: now)
        assert(!inactivity.becomeActive(now: now.addingTimeInterval(60)))
        inactivity.resignActive(now: now)
        assert(inactivity.becomeActive(now: now.addingTimeInterval(LockedFolderInactivity.timeout)))
        assert(inactivity.deadline == nil)
        lockedMedia.requestFailed()
        assert(lockedFailures == 1, "Discarded media must not launch another status check")
        do {
            _ = try MacTransferCache.create(root: lockedRoot)
            assertionFailure("A late download must not recreate private files after lock")
        } catch is CancellationError {}
        assert(!FileManager.default.fileExists(atPath: lockedRoot.path))
        checkAssetInfo(session)
        await checkMemoryPlayback(session)
        try await checkKeyboardNavigation(session)
        print("Offline paging, concurrent restore, shared services, local presentation, ownership, locked visibility and location scan checks passed")
    }

    @MainActor static func checkCatalogRefresh(_ account: AccountServices) async throws {
        for error in [ImmichError.unauthorized(nil), .http(403, nil), .http(404, nil), .proxyAuthentication, .proxyTLS] {
            assert(!account.catalogRefreshFailed(error))
        }
        assert(!account.catalogRefreshFailed(URLError(.cancelled)))
        assert(!account.deferringCatalogRefresh)
        let window = LibrarySession(services: account)
        let tag = window.gridModel(for: .explore(.tag("test")))
        PagingProtocol.catalogRequests.withLock { $0 = 0 }
        await tag.loadIfNeeded()
        await tag.viewerLoadSection(0)
        assert(tag.state == .loaded && tag.item("photo")?.provisional == true)
        assert(account.deferringCatalogRefresh)
        let folder = window.gridModel(for: .explore(.folder("/test")))
        await folder.loadIfNeeded()
        assert(folder.state == .loaded && folder.sections.isEmpty)

        // Open an unvisited private album while the server is unreachable.
        guard let library = account.libraryIndex else { throw URLError(.cannotParseResponse) }
        let album = Album(id: "offline-album", albumName: "Saved", assetCount: 1, shared: false, ownerId: library.owner)
        try await library.store.save([IndexedAlbum(album, owner: library.owner)!], kind: .albums, lease: library.lease)
        let january = "2026-01-01"
        let saved = IndexedCollection(months: [january: ["photo"]], directory: [january: 1])
        try await library.store.save(saved, kind: .collection, key: IndexedCollection.key(album.id), lease: library.lease)
        await account.reloadAlbums(automatic: true)
        assert(account.privateCatalogAlbum(album.id)?.albumName == "Saved")
        let grid = window.gridModel(for: .album(album.id))
        await grid.loadIfNeeded()
        await grid.viewerLoadSection(0)
        assert(grid.state == .loaded && grid.item("photo")?.provisional == true)
        assert(PagingProtocol.catalogRequests.withLock { $0 } == 1)
        PagingProtocol.thumbnailRequests.withLock { $0 = 0 }
        _ = await account.pipeline.gridThumbnail("uncached-photo", size: .preview)
        _ = await account.pipeline.personThumbnail("uncached-person")
        assert(PagingProtocol.thumbnailRequests.withLock { $0 } == 0)
        account.catalogRefreshSucceeded()
        await folder.loadIfNeeded()
        assert(PagingProtocol.catalogRequests.withLock { $0 } == 2)
        _ = await account.pipeline.gridThumbnail("uncached-photo", size: .preview)
        _ = await account.pipeline.gridThumbnail("other-photo", size: .thumbnail)
        assert(PagingProtocol.thumbnailRequests.withLock { $0 } == 1)
        account.catalogRefreshSucceeded()
        assert(!account.pipeline.deferringThumbnails)
        assert(account.catalogRefreshFailed(ImmichClient.proxyError(URLError(.badURL))))
        account.catalogRefreshSucceeded()
    }

    @MainActor static func checkOfflineMapCatalog() async throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let root = FileManager.default.temporaryDirectory.appending(path: suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let options = WindowBrowsing(account: suite, defaults: defaults)
        options.placeSort = .nameDescending
        let store = LibraryIndexStore(authorization: UUID(), account: suite, owner: "owner", base: root)
        let lease = IndexLease()
        func point(_ id: String, _ city: String?, _ country: String) -> IndexedAsset {
            IndexedAsset(id: id, owner: "owner", video: false, favorite: false, ratio: 1, projection: "unknown",
                         latitude: 31, longitude: 121, city: city, country: country)
        }
        var points = (1...20).map { point("asset-\($0)", "City \($0)", "A") }
        let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1768500000))
        points[0].taken = day.addingTimeInterval(20 * 3600)
        points[1].taken = day.addingTimeInterval(30 * 3600)
        points.append(point("older", "City 1", "B"))
        points.append(point("unnamed", nil, "C"))
        try await store.publish(.library, units: [.init(key: "2026-01-01", rows: points)], lease: lease)
        let browser = CatalogBrowser(store: store, lease: lease, options: options)
        await browser.load(.places)
        let cities = ExploreMapPlace.group(browser.markers).sorted(by: options.placeSort.precedes)
        assert(cities.count == 20 && cities.first?.city == "City 20")
        assert(browser.markers.count == 22 && browser.directories[.places]?.count == 22)
        guard let last = cities.last else { throw URLError(.cannotParseResponse) }
        assert(last.city == "City 1" && last.count == 2 && last.id == "asset-1")
        let sections = try await browser.gridSections(.explore(.city(last.city)))
        assert(sections?.first?.members == ["asset-1", "older"])
        let stale = try await browser.gridSections(.explore(.city("Missing")))
        assert(stale == nil)
        let older = (0..<620).map { IndexedAsset(id: "old-\($0)", owner: "owner", video: true, favorite: false,
                                                  ratio: 1, projection: "unknown") }
        try await store.publish(.library, units: [.init(key: "2025-12-01", rows: older)], lease: lease)
        try await store.replaceStacks([], lease: lease)
        let origin = URL(string: "https://fixture.invalid")!
        let client = ImmichClient(serverURL: origin, apiURL: origin, credential: nil)
        let launch = try await AppModel.CatalogLaunch(store: store, client: client, account: suite,
                                                     maps: OfflineMaps(authorization: UUID()))
        let services = AccountServices(catalog: launch)
        let session = LibrarySession(services: services)
        assert(session.browsing === launch.browser.options && session.user == nil && services.libraryIndex == nil)
        do {
            _ = try await session.client.withSession { _ in true }
            assertionFailure("Unverified windows cannot start transport work")
        } catch is CancellationError {}
        let grid = session.gridModel(for: .library)
        await grid.loadIfNeeded()
        assert(grid.item("older") != nil && !grid.canMutate(["older"]) && !grid.canDelete(["older"]))
        let info = AssetResponse(id: "asset-1", ownerId: "owner", type: .image, originalFileName: "Local.jpg",
                                 fileCreatedAt: "", localDateTime: "", isFavorite: false, isTrashed: false, visibility: "timeline")
        try await store.save(IndexedDetail(info, owner: "owner")!, kind: .detail, key: info.id, lease: launch.lease)
        grid.selectAll()
        assert(grid.selection.count == points.count + older.count)
        grid.open("asset-1")
        let cached = await grid.viewerAsset("asset-1")
        let missing = await services.catalog?.detail("asset-2")
        assert(cached?.originalFileName == "Local.jpg" && missing == nil)
        let next = await grid.neighbor(of: "asset-1", delta: 1)
        assert(next?.id == "asset-2")
        grid.open("unnamed")
        let across = await grid.neighbor(of: "unnamed", delta: 1)
        assert(across?.id == "old-0" && grid.item("old-619") != nil)
        let videos = session.gridModel(for: .videos)
        await videos.loadIfNeeded()
        assert(videos.item("old-619")?.isVideo == true && videos.item("older") == nil)
        var dateQuery = SearchQuery()
        dateQuery.takenAfter = day
        dateQuery.takenBefore = day
        let dated = await session.prepareSearch(dateQuery)
        assert(dated?.sections.first?.assets?.map(\.id) == ["asset-1"])
        var cityQuery = SearchQuery()
        cityQuery.city = "City 1"
        let result = await session.prepareSearch(cityQuery)
        assert(result?.sections.first?.assets?.map(\.id) == ["asset-1", "older"])
        var textQuery = SearchQuery()
        textQuery.text = "City 1, B"
        let grouped = await session.prepareSearch(textQuery)
        assert(grouped?.sections.first?.assets?.map(\.id) == ["older"])
        launch.lease.cancel()
        let revoked = try? await launch.browser.gridSections(.library)
        let revokedInfo = await services.catalog?.detail("asset-1")
        assert(revoked == nil && revokedInfo == nil)
    }

    @MainActor static func checkOfflineCollections(_ store: LibraryIndexStore, account: AccountServices) async throws {
        let lease = IndexLease()
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let options = WindowBrowsing(account: suite, defaults: defaults)
        let browser = CatalogBrowser(store: store, lease: lease, options: options)
        // No online grid was opened for either collection.
        let unvisited = CatalogBrowser(store: store, lease: lease, options: options)
        try await unvisited.prepare()
        await unvisited.load(.tags)
        await unvisited.load(.folders)
        guard let tag = unvisited.directories[.tags]?.first, let folder = unvisited.directories[.folders]?.first else {
            throw URLError(.cannotParseResponse)
        }
        let tagSections = try await unvisited.sections(for: .detail(tag))
        let folderSections = try await unvisited.sections(for: .detail(folder))
        options[tag.source].mediaType = .videos
        let clips = try await unvisited.gridSections(tag.source)
        assert(clips?.flatMap(\.members) == ["clip"])
        options[tag.source].mediaType = .all
        assert(tagSections?.first?.members == ["photo", "clip"] && folderSections?.isEmpty == true)

        let enabled: [LibraryCard] = [.albums, .people, .memories, .favorites, .places, .folders, .trash, .partners]
        try await store.save(enabled.map(\.rawValue), kind: .enabledCards, lease: lease)
        let people = [Person(id: "p", name: "Visible", isHidden: false), Person(id: "h", name: "Hidden", isHidden: true)]
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directoryOnly = LibraryIndexStore(authorization: UUID(), account: suite, owner: "owner", base: root)
        try await directoryOnly.save(people, kind: .people, lease: lease)
        let incomplete = CatalogBrowser(store: directoryOnly, lease: lease, options: options)
        try await incomplete.prepare()
        let missingPhotos = try await incomplete.sections(for: .photos)
        assert(missingPhotos == nil && incomplete.directories[.people]?.count == 1)
        let point = IndexedAsset(id: "point", owner: "owner", video: false, favorite: false, ratio: 1,
                                 projection: "unknown", latitude: 31, longitude: 121, city: "Shanghai")
        try await directoryOnly.publish(.library, units: [.init(key: "2026-01-01", rows: [point])], lease: lease)
        await incomplete.load(.places)
        let clusters = ExploreMapCluster.make(incomplete.markers, latitude: 31, longitude: 121, latSpan: 2, lonSpan: 2)
        guard let cluster = clusters.first else { throw URLError(.cannotParseResponse) }
        let query = ExploreMapQuery(bbox: cluster.bbox, favorites: false, archived: false, partners: false, after: nil, before: nil)
        let localMap = try await incomplete.gridSections(.explore(.map(query)))
        assert(localMap?.first?.members == [point.id])
        assert(incomplete.matches("shang", in: .places).count == 1)
        assert(incomplete.matches("  ", in: .places).isEmpty)
        try await store.save(people, kind: .people, lease: lease)
        let album = Album(id: "a", albumName: "Test", albumThumbnailAssetId: "foreign", assetCount: 3, shared: false,
                          startDate: "2025-12-14", endDate: "2026-01-05", ownerId: "owner")
        try await store.save([IndexedAlbum(album, owner: "owner")!], kind: .albums, lease: lease)
        let january = "2026-01-01"
        let partial = IndexedCollection(months: [january: ["photo", "removed", "foreign"]],
                                        directory: [january: 3, "2025-12-01": 2])
        try await store.save(partial, kind: .collection, key: IndexedCollection.key("a"), lease: lease)
        try await store.save(partial, kind: .collection,
                             key: IndexedCollection.person("p", sort: GridSortBy.dateTaken.rawValue), lease: lease)
        try await browser.prepare()
        assert(browser.opening.count == 4 && browser.opening.map(\.count).reduce(0, +) == 5)
        await browser.preload()
        let hit = browser.matches(" test ", in: .albums).first
        assert(hit?.album?.assetCount == 3 && hit?.album?.startDate == album.startDate && hit?.album?.endDate == album.endDate)
        assert(hit?.cover == nil && browser.matches("test", in: .people).isEmpty)
        assert(browser.directories[.people]?.map(\.title) == ["Visible"])
        assert(browser.directories[.memories]?.count == 101)
        assert(browser.directories[.places] == nil)
        assert(Set(browser.categories) == [.albums, .people, .memories, .places, .folders])
        assert(browser.matches("   ", in: .albums).isEmpty)

        let restricted = try await browser.sections(for: .card(.trash))
        assert(restricted == nil)
        let videos = try await browser.sections(for: .videos)
        assert(videos?.map(\.count).reduce(0, +) == 1)
        options[.library].show = .favorites
        let scoped = try await browser.sections(for: .photos)
        assert(scoped?.map(\.count) == [1] && scoped?.first?.selection?.favorites == true)
        options[.library].show = .withCameraInfo
        let camera = try await browser.sections(for: .photos)
        assert(camera?.first?.selection?.camera == true)
        options[.library] = GridArrangement(mediaType: .videos)
        let filtered = try await browser.sections(for: .photos)
        assert(filtered?.map(\.count) == [1] && filtered?.first?.selection?.videos == true)
        options[.library] = GridArrangement(order: .oldestFirst)
        let reversed = try await browser.sections(for: .photos)
        assert(reversed?.first?.id == january && reversed?.count == 4)
        options[.library] = GridArrangement(sortBy: .dateAdded)
        let added = try await browser.sections(for: .photos)
        assert(added?.first?.selection?.feed == .added && added?.map(\.count) == [5])
        options[.library] = GridArrangement()
        let restored = try await browser.sections(for: .photos)
        assert(restored?.last?.id == january && restored?.count == 4)
        let favorites = try await browser.sections(for: .card(.favorites))
        let favoriteRows = try await browser.rows(favorites!.first!, offset: 0, limit: 120)
        assert(favoriteRows.map(\.id) == ["photo"])
        for card in [LibraryCard.albums, .people] {
            let sections = try await browser.gridSections(browser.directories[card]!.first!.source)
            assert(sections?.count == 2 && sections?.last?.members.isEmpty == true)
            let owned = try await browser.rows(sections!.first!, offset: 0, limit: 120)
            assert(owned.map(\.id) == ["photo"])
        }
        options[.library].show = .favorites
        options.timelineModes[.library] = .weeks
        account.resumeCatalog(incomplete)
        assert(account.openingPage == nil, "Another catalog cannot supply the opening window")
        browser.page = .album(album.id)
        lease.cancel()
        account.resumeCatalog(browser)
        let window = LibrarySession(services: account)
        assert(account.openingPage == .album(album.id) && window.browsing[.library].show == .favorites)
        assert(window.gridModel(for: .library).timelineMode == .weeks)
        assert(LibrarySession(services: account).browsing !== options, "Only the opening window inherits local state")
        do {
            _ = try await browser.sections(for: .photos)
            assertionFailure("Revocation must also block previously loaded feeds")
        } catch is CancellationError {}
    }

    @MainActor static func checkBackgroundIndex(_ client: ImmichClient, _ user: User) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let store = LibraryIndexStore(authorization: UUID(), account: "test", owner: user.id, base: root)
        let january = "2026-01-01"
        let newer = ["2026-04-01", "2026-03-01", "2026-02-01"]
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removeObject(forKey: store.pauseKey)
            PagingProtocol.backgroundIndex.withLock { $0 = false }
            PagingProtocol.indexIDs.withLock { $0 = nil }
            PagingProtocol.newerMonths.withLock { $0 = [] }
            PagingProtocol.monthRequests.withLock { $0 = [] }
            PagingProtocol.holdMonth.withLock { $0 = nil }
            PagingProtocol.delayed.withLock { $0 = nil }
            PagingProtocol.failingMonths.withLock { $0 = [] }
        }
        PagingProtocol.backgroundIndex.withLock { $0 = true }
        PagingProtocol.indexIDs.withLock { $0 = ["photo", "clip"] }
        PagingProtocol.newerMonths.withLock { $0 = newer }
        PagingProtocol.holdMonth.withLock { $0 = january }
        let library = LibraryIndex(store: store, client: client, owner: user.id)
        let services = AccountServices(client: client, user: user, cacheUserID: "background", libraryIndex: library)
        let sync = library.background
        sync.start(services: services, lease: library.lease)
        assert(sync.phase == .checking && sync.indicator == .progress)
        while PagingProtocol.delayed.withLock({ $0 == nil }) && sync.active { await Task.yield() }
        assert(sync.phase == .indexing && sync.coverage.assets == 3 && sync.total == 5)
        let pending = sync.task
        sync.pause()
        await pending?.value
        assert(sync.phase == .paused && library.lease.valid)
        sync.refresh(.activation)
        sync.refresh(.periodic)
        sync.refresh(.manual)
        precondition(sync.phase == .paused && sync.task == nil)
        library.stop()
        sync.refresh(.periodic)
        precondition(sync.task == nil)
        PagingProtocol.holdMonth.withLock { $0 = nil }
        PagingProtocol.delayed.withLock { $0 = nil }
        PagingProtocol.monthRequests.withLock { $0 = [] }

        let next = LibraryIndex(store: store, client: client, owner: user.id)
        let account = AccountServices(client: client, user: user, cacheUserID: "background", libraryIndex: next)
        await account.loadExploreTags(refresh: true)
        account.sharing.links = [SharedLink(id: "share", key: "secret-key", type: "INDIVIDUAL", password: "secret-password",
                                           allowDownload: true, allowUpload: false, showMetadata: false, assets: [])]
        account.sharing.receivedPartners = [SharingPartner(id: "partner", name: "Guest", email: "private@example.invalid")]
        let resumed = next.background
        resumed.start(services: account, lease: next.lease)
        await resumed.task?.value
        assert(resumed.phase == .paused && resumed.indicator == .paused && resumed.coverage.checked.count == 3)
        assert(PagingProtocol.monthRequests.withLock { $0.isEmpty })
        resumed.sync()
        await resumed.task?.value
        assert(resumed.phase == .current && resumed.indicator == .complete)
        assert(resumed.coverage.assets == 5 && resumed.coverage.details == 5 && resumed.coverage.videos == 1 && resumed.coverage.bytes > 0)
        let camera = try await store.localRows(.init(camera: true), month: january, lease: next.lease)
        assert(camera.map(\.id) == ["photo"], "Blank EXIF is covered but does not match the camera filter")
        let indexedPhoto = await next.read(IndexedDetail.self, .detail, key: "photo")
        let indexedClip = await next.read(IndexedDetail.self, .detail, key: "clip")
        precondition(indexedPhoto?.exif?.model == "Camera")
        precondition(indexedClip?.name == "test.jpg", "Keep returned details even without camera fields")
        assert(resumed.cardsCompleted == resumed.cardsTotal && resumed.failedCards.isEmpty)
        assert(resumed.membershipsTotal == 2 && resumed.membershipsCompleted == 2 && resumed.membershipFailures == 0)
        let tag = try await store.indexedMembership(.tag("test"), byUpload: false, lease: next.lease)
        let folder = try await store.indexedMembership(.folder("/test"), byUpload: false, lease: next.lease)
        assert(tag?.months[january] == ["photo", "clip"] && folder?.months.isEmpty == true)
        for (card, id) in [(LibraryCard.archive, "archived"), (.trash, "removed"), (.recentlyTaken, "photo"), (.favorites, "photo")] {
            let local = await next.preview(card, limit: 12, hidden: [])
            assert(local?.map(\.id) == [id] && local?.first?.provisional == true)
            let filtered = await next.preview(card, limit: 12, hidden: [id])
            assert(filtered?.isEmpty == true)
        }
        let outside = try await store.members(["removed", "archived", "locked", "other"], lease: next.lease)
        assert(outside.isEmpty)
        let shares = await next.read([IndexedShare].self, .sharedLinks)
        let partners = await next.read([IndexedShare].self, .partners)
        assert(shares?.first?.id == "share" && partners?.first?.title == "Guest")
        let labels = String(decoding: try JSONEncoder().encode([shares, partners]), as: UTF8.self)
        assert(!labels.contains("secret") && !labels.contains("private@example"))
        let savedCards = await next.memoryPreviews(saved: true, hidden: [])
        assert(savedCards.map(\.id) == ["memory-100"])
        let memories = await next.memoryPreviews(saved: false, hidden: [])
        assert(memories.count == 101)
        try await checkCatalogRefresh(account)
        try await checkOfflineCollections(store, account: account)
        PagingProtocol.repeatMemoryPage.withLock { $0 = true }
        resumed.sync()
        await resumed.task?.value
        PagingProtocol.repeatMemoryPage.withLock { $0 = false }
        assert(resumed.phase == .incomplete && resumed.failedCards == [.memories] && resumed.accepted.contains(.trash))
        let retained = await next.memoryPreviews(saved: false, hidden: [])
        assert(retained.count == 101, "A partial pass must preserve the last complete memory list")
        assert(resumed.coverage.lastSync != nil && resumed.coverage.checked.count == 4)
        assert(!PagingProtocol.monthRequests.withLock { $0.contains(newer.last!) })
        let opening = try await store.opening(.photos, lease: next.lease)
        assert(opening.isEmpty, "Unstacked owned rows cannot stand in for the shared grid")
        let takenRail = try await store.railDirectory(.photosOldest, lease: next.lease)
        let uploadRail = try await store.railDirectory(.added, lease: next.lease)
        assert(takenRail.map(\.id) == [january] + newer.reversed() && takenRail.first?.count == 2)
        assert(uploadRail.map(\.id) == [january] && uploadRail.first?.count == 5)
        // Full local coverage still needs a live check. Hold the newest month
        // to verify both the start and the in-flight state of a routine pass.
        let lastSync = resumed.coverage.lastSync!
        resumed.refresh(.activation, now: lastSync.addingTimeInterval(300))
        precondition(resumed.task == nil)
        PagingProtocol.holdMonth.withLock { $0 = newer[0] }
        resumed.refresh(.activation, now: lastSync.addingTimeInterval(301))
        assert(resumed.phase == .checking && resumed.indicator == .progress)
        let checkDeadline = ContinuousClock.now + .seconds(5)
        while PagingProtocol.delayed.withLock({ $0 == nil }) {
            guard ContinuousClock.now < checkDeadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(2))
        }
        assert(resumed.total == resumed.coverage.assets && resumed.coverage.lastSync != nil)
        assert(resumed.monthCheck?.total == 2 && resumed.progressFraction == 0)
        let running = resumed.task
        resumed.refresh(.periodic)
        resumed.refresh(.activation, now: lastSync.addingTimeInterval(600))
        resumed.refresh(.manual)
        precondition(resumed.task == running && running?.isCancelled == false)
        assert(resumed.phase == .checking && resumed.indicator == .progress)
        PagingProtocol.holdMonth.withLock { $0 = nil }
        PagingProtocol.delayed.withLock { $0 }!.finishDelayed()
        PagingProtocol.delayed.withLock { $0 = nil }
        await resumed.task?.value
        assert(resumed.phase == .current && resumed.indicator == .complete)

        assert(PagingProtocol.membershipRequests.withLock { $0 } == 2, "Reuse complete memberships across routine checks")
        PagingProtocol.repeatMembershipPage.withLock { $0 = true }
        resumed.sync(recheckAll: true)
        await resumed.task?.value
        PagingProtocol.repeatMembershipPage.withLock { $0 = false }
        assert(resumed.phase == .incomplete && resumed.failedCards == [.tags] && resumed.membershipsCompleted == 1)
        let preserved = try await store.indexedMembership(.tag("test"), byUpload: false, lease: next.lease)
        assert(preserved?.months == tag?.months, "A repeated page must leave the complete list readable")
        resumed.sync()
        await resumed.task?.value
        assert(resumed.phase == .current && resumed.membershipsCompleted == 2)

        try await next.clearCachedDetails()
        precondition(resumed.coverage.details == 0 && resumed.phase == .incomplete)
        PagingProtocol.detailRequests.withLock { $0 = [] }
        PagingProtocol.omitClip.withLock { $0 = true }
        resumed.sync()
        await resumed.task?.value
        precondition(resumed.phase == .incomplete && resumed.detailFailure && resumed.coverage.details == 4)
        PagingProtocol.omitClip.withLock { $0 = false }
        resumed.sync()
        await resumed.task?.value
        precondition(resumed.phase == .current && resumed.coverage.details == 5)
        let batches = PagingProtocol.detailRequests.withLock { $0 }
        precondition(batches.count == 2 && batches[0].count == 5 && batches[1] == ["clip"])

        // The saved account can browse owned rows while the server checks current membership.
        PagingProtocol.backgroundIndex.withLock { $0 = false }
        PagingProtocol.holdMonth.withLock { $0 = newer[0] }
        let window = LibrarySession(services: account)
        let grid = window.gridModel(for: .library)
        let gridLoad = Task { await grid.reload() }
        let deadline = ContinuousClock.now + .seconds(5)
        while PagingProtocol.delayed.withLock({ $0 == nil }) || grid.item(newer[0]) == nil {
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(2))
        }
        assert(grid.item(newer[0])?.provisional == true && !grid.canMutate([newer[0]]))
        assert(grid.timelineRailSections.map(\.id) == newer + [january])
        PagingProtocol.holdMonth.withLock { $0 = nil }
        PagingProtocol.delayed.withLock { $0 }!.finishDelayed()
        PagingProtocol.delayed.withLock { $0 = nil }
        await gridLoad.value
        assert(grid.item(newer[0])?.provisional == false)

        // Equal counts do not guarantee that a selected photo is still visible.
        PagingProtocol.indexIDs.withLock { $0 = ["replacement", "clip"] }
        PagingProtocol.holdMonth.withLock { $0 = january }
        let visit = Task { await grid.viewerLoadSection(newer.count) }
        let swapDeadline = ContinuousClock.now + .seconds(5)
        while PagingProtocol.delayed.withLock({ $0 == nil }) || grid.item("photo") == nil {
            guard ContinuousClock.now < swapDeadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(2))
        }
        grid.selection = ["photo", "clip"]
        grid.viewerID = "photo"
        PagingProtocol.holdMonth.withLock { $0 = nil }
        PagingProtocol.delayed.withLock { $0 }!.finishDelayed()
        PagingProtocol.delayed.withLock { $0 = nil }
        await visit.value
        assert(grid.item("replacement") != nil && grid.item("photo") == nil)
        assert(grid.selection == ["clip"] && grid.viewerID == nil)
        PagingProtocol.backgroundIndex.withLock { $0 = true }

        PagingProtocol.indexIDs.withLock { $0 = ["photo", "foreign"] }
        PagingProtocol.holdMonth.withLock { $0 = newer[2] }
        resumed.sync(recheckAll: true)
        assert(resumed.indicator == .progress)
        while PagingProtocol.delayed.withLock({ $0 == nil }) && resumed.active { await Task.yield() }
        assert(resumed.monthCheck?.total == 4 && resumed.monthCheck?.completed == 2 && resumed.progressFraction == 0.5)
        let review = resumed.task
        resumed.pause()
        await review?.value
        PagingProtocol.holdMonth.withLock { $0 = nil }
        PagingProtocol.delayed.withLock { $0 = nil }
        PagingProtocol.monthRequests.withLock { $0 = [] }
        resumed.sync()
        await resumed.task?.value
        assert(PagingProtocol.monthRequests.withLock { $0.contains(january) }, "Resume the full check even for recent saved rows")
        assert(resumed.phase == .incomplete && resumed.indicator == .warning && resumed.skipped == 1 && resumed.coverage.assets == 3)
        PagingProtocol.indexIDs.withLock { $0 = ["new"] }
        PagingProtocol.failingMonths.withLock { $0 = [january] }
        resumed.sync()
        await resumed.task?.value
        assert(resumed.phase == .failed && resumed.indicator == .warning)
        PagingProtocol.failingMonths.withLock { $0 = [] }
        resumed.sync()
        await resumed.task?.value
        assert(resumed.phase == .current && resumed.coverage.assets == 4 && resumed.coverage.videos == 0)

        // A remote upload to an older month changes the open timeline without a full rebuild.
        let revision = window.macGridRevision
        PagingProtocol.indexIDs.withLock { $0 = ["new", "remote-upload"] }
        resumed.refresh(.periodic)
        await resumed.task?.value
        precondition(resumed.phase == .current && resumed.coverage.details == 5)
        precondition(window.macGridRevision == revision + 1)
        PagingProtocol.backgroundIndex.withLock { $0 = false }
        await grid.loadIfNeeded()
        precondition(grid.totalCount == 5)
        await grid.viewerLoadSection(newer.count)
        precondition(grid.item("remote-upload") != nil)
        PagingProtocol.backgroundIndex.withLock { $0 = true }
        PagingProtocol.monthRequests.withLock { $0 = [] }
        resumed.refresh(.manual)
        await resumed.task?.value
        precondition(PagingProtocol.monthRequests.withLock { $0 } == Array(newer.prefix(2)))
        precondition(window.macGridRevision == revision + 1, "An unchanged directory should leave the grid in place")

        PagingProtocol.indexIDs.withLock { $0 = [] }
        PagingProtocol.newerMonths.withLock { $0 = [] }
        next.invalidate()
        await resumed.task?.value
        assert(resumed.phase == .current && resumed.total == 0 && resumed.coverage.assets == 0 && resumed.coverage.details == 0)
        let removed = try await store.railDirectory(.added, lease: next.lease)
        assert(removed.isEmpty)
        PagingProtocol.indexIDs.withLock { $0 = ["late"] }
        PagingProtocol.holdMonth.withLock { $0 = january }
        next.invalidate()
        while PagingProtocol.delayed.withLock({ $0 == nil }) && resumed.active { await Task.yield() }
        let retiring = resumed.task
        next.stop()
        await retiring?.value
        let afterStop = try await store.coverage()
        assert(afterStop.assets == 0 && !next.lease.valid)
    }

    @MainActor static func checkOpeningOrders(_ client: ImmichClient, _ user: User) async throws {
        let name = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appending(path: name)
        let store = LibraryIndexStore(authorization: UUID(), account: name, owner: user.id, base: root)
        defer {
            try? FileManager.default.removeItem(at: root)
            for page in [GridPage.library, .videos] {
                for key in ["sortBy", "order"] {
                    UserDefaults.standard.removeObject(forKey: "browsing.\(client.apiURL.absoluteString)|\(name).\(page.key(key))")
                }
            }
            PagingProtocol.expectedFeed.withLock { $0 = nil }
            PagingProtocol.filteredLibrary.withLock { $0 = false }
            PagingProtocol.indexIDs.withLock { $0 = nil }
            PagingProtocol.monthRequests.withLock { $0 = [] }
        }
        let orders: [(GridSortBy, GridOrder, LibraryIndexStore.Feed)] = [
            (.dateTaken, .newestFirst, .photos), (.dateTaken, .oldestFirst, .photosOldest),
            (.dateAdded, .newestFirst, .added), (.dateAdded, .oldestFirst, .addedOldest),
            (.dateTaken, .newestFirst, .videos), (.dateTaken, .oldestFirst, .videosOldest)
        ]
        for (sort, order, feed) in orders {
            let source: GridSource = feed.isVideoPage ? .videos : .library
            let options = GridArrangement(sortBy: sort, order: order)
            PagingProtocol.indexIDs.withLock { $0 = [feed.rawValue] }
            PagingProtocol.filteredLibrary.withLock { $0 = feed.isVideoPage }
            let library = LibraryIndex(store: store, client: client, owner: user.id)
            let services = AccountServices(client: client, user: user, cacheUserID: name, libraryIndex: library)
            if feed == .added {
                // A failed bootstrap lookup must allow the timeline to retry.
                PagingProtocol.expectedFeed.withLock { $0 = nil }
                await services.resolveVersion()
                assert(services.version == nil)
            }
            PagingProtocol.expectedFeed.withLock { $0 = feed }
            let window = LibrarySession(services: services)
            window.browsing[source] = options
            let grid = window.gridModel(for: source)
            await grid.reload()
            if sort == .dateAdded { assert(services.version?.major == 3) }
            if feed.isVideoPage {
                let videos = try await grid.viewerAllItems()
                assert(videos.map(\.id) == ["filtered-1", "filtered-3"])
            }
            library.stop()
            let saved = try await store.opening(feed, lease: IndexLease())
            assert(saved.count == 1 && !saved[0].verified)
            assert(saved[0].rows.first?.id == (feed.isVideoPage ? "filtered-1" : feed.rawValue))
            let assetID = saved[0].rows[0].id
            let otherMonth = feed.ascending ? "2027-01-01" : "2011-06-01"
            if !feed.isVideoPage {
                // The saved directory can include months with no downloaded rows.
                try await store.publish(feed, units: [], directory: ["2026-01-01": 1, otherMonth: 8], lease: IndexLease())
            }

            // Recreate the account and window, including preferences and an unknown version.
            let next = LibraryIndex(store: store, client: client, owner: user.id)
            let account = AccountServices(client: client, user: user, cacheUserID: name, libraryIndex: next)
            let reopened = LibrarySession(services: account)
            assert(reopened.browsing[source] == options)
            let cold = reopened.gridModel(for: source)
            PagingProtocol.delayVideoOpening.withLock { $0 = feed.isVideoPage }
            PagingProtocol.holdMonth.withLock { $0 = feed.isVideoPage ? nil : "2026-01-01" }
            let request = Task { await cold.reload() }
            let deadline = ContinuousClock.now + .seconds(5)
            while PagingProtocol.delayed.withLock({ $0 == nil }) || cold.state != .loaded {
                guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
                try await Task.sleep(for: .milliseconds(2))
            }
            let layout = cold.sections.first?.placeholders?.first
            if !feed.isVideoPage {
                assert(cold.timelineRailSections.map(\.id) == ["2026-01-01", otherMonth])
                assert(cold.totalCount == 1)
            }
            assert(layout?.ratio == saved[0].rows[0].ratio && cold.item(assetID) == nil)
            let taken = feed.isVideoPage ? "2025-03-01T00:00:00Z" : "2026-01-01"
            assert(layout?.date == ImmichDate.parse(sort == .dateAdded ? "2026-01-22T12:00:00Z" : taken))
            PagingProtocol.delayVideoOpening.withLock { $0 = false }
            PagingProtocol.holdMonth.withLock { $0 = nil }
            PagingProtocol.delayed.withLock { $0 }!.finishDelayed()
            PagingProtocol.delayed.withLock { $0 = nil }
            await request.value
            assert(cold.item(assetID) != nil)
            assert(!cold.timelineRailSections.contains { $0.id == otherMonth })
            next.stop()
        }
    }

    @MainActor static func checkCatalogFilters(_ client: ImmichClient, _ user: User) async throws {
        let name = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appending(path: name)
        let store = LibraryIndexStore(authorization: UUID(), account: name, owner: user.id, base: root)
        let library = LibraryIndex(store: store, client: client, owner: user.id)
        let services = AccountServices(client: client, user: user, cacheUserID: name, libraryIndex: library)
        let window = LibrarySession(services: services)
        let grid = window.gridModel(for: .library)
        defer {
            grid.cancelLoading()
            library.stop()
            try? FileManager.default.removeItem(at: root)
            for key in ["sortBy", "order"] {
                UserDefaults.standard.removeObject(forKey: "browsing.\(client.apiURL.absoluteString)|\(name).\(GridPage.library.key(key))")
            }
            PagingProtocol.checkingFilters.withLock { $0 = false }
            PagingProtocol.holdMonth.withLock { $0 = nil }
            PagingProtocol.delayed.withLock { $0 = nil }
            PagingProtocol.indexIDs.withLock { $0 = nil }
            PagingProtocol.monthRequests.withLock { $0 = [] }
            PagingProtocol.expectedFeed.withLock { $0 = nil }
        }
        let month = "2026-01-01"
        let ids = ["photo", "clip", "plain"]
        PagingProtocol.checkingFilters.withLock { $0 = true }
        PagingProtocol.indexIDs.withLock { $0 = ids }
        PagingProtocol.expectedFeed.withLock { $0 = .photos }
        await services.resolveVersion()
        await grid.reload()
        let rows = ids.map { IndexedAsset(grid.item($0)!, owner: user.id)! }
        try await store.publish(.library, units: [.init(key: month, rows: rows)], lease: library.lease)
        try await store.replaceStacks([], lease: library.lease)
        let cameraDetail = ["exif": ["make": "Camera"]]
        try await store.saveDetails(["photo": cameraDetail, "clip": cameraDetail, "plain": [:]], lease: library.lease)
        let changes: [(GridArrangement, [String])] = [
            (.init(show: .favorites), ["photo"]),
            (.init(show: .withCameraInfo), ["photo", "clip"]),
            (.init(show: .withCameraInfo, mediaType: .videos), ["clip"]),
            (.init(mediaType: .videos), ["clip"]),
            (.init(mediaType: .photos), ["photo", "plain"]),
            (.init(show: .withCameraInfo, mediaType: .photos), ["photo"]),
            (.init(show: .withCameraInfo, sortBy: .dateAdded), ["photo", "clip"]),
            (.init(), ids)
        ]
        for (options, expected) in changes {
            PagingProtocol.expectedFeed.withLock { $0 = .timeline(options, videos: false) }
            PagingProtocol.holdMonth.withLock { $0 = month }
            window.browsing[.library] = options
            let deadline = ContinuousClock.now + .seconds(5)
            let change = Task {
                let prepared = await grid.prepareViewOptions(options)!
                grid.applyPreparedViewOptions(prepared)
            }
            while PagingProtocol.delayed.withLock({ $0 == nil }) {
                guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
                try await Task.sleep(for: .milliseconds(2))
            }
            assert(grid.arrangement == options && grid.totalCount == expected.count)
            assert(expected.allSatisfy { grid.item($0)?.provisional == true })
            PagingProtocol.holdMonth.withLock { $0 = nil }
            PagingProtocol.delayed.withLock { $0 }!.finishDelayed()
            PagingProtocol.delayed.withLock { $0 = nil }
            await change.value
            while grid.item(expected[0])?.provisional == true {
                guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
                try await Task.sleep(for: .milliseconds(2))
            }
            await grid.loadIfNeeded()
            assert(grid.totalCount == expected.count && grid.canMutate(expected))
        }
        // An offline verification must keep the filtered preview browsable and read-only.
        window.browsing[.library] = .init(show: .withCameraInfo, mediaType: .videos)
        PagingProtocol.holdMonth.withLock { $0 = month }
        let offline = await grid.prepareViewOptions(window.browsing[.library])!
        grid.applyPreparedViewOptions(offline)
        let deadline = ContinuousClock.now + .seconds(5)
        while PagingProtocol.delayed.withLock({ $0 == nil }) {
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(2))
        }
        let request = PagingProtocol.delayed.withLock { value in let result = value; value = nil; return result }!
        PagingProtocol.holdMonth.withLock { $0 = nil }
        request.client!.urlProtocol(request, didFailWithError: URLError(.notConnectedToInternet))
        await grid.loadIfNeeded()
        assert(grid.item("clip")?.provisional == true && grid.totalCount == 1)
        window.browsing[.library] = .init()
        let all = await grid.prepareViewOptions(window.browsing[.library])!
        grid.applyPreparedViewOptions(all)
        await grid.loadIfNeeded()
        await grid.setFavorite(["plain"], true)
        let saved = try await store.localRows(.init(favorites: true), month: month, lease: library.lease)
        assert(saved.map(\.id) == ["photo", "plain"])
        window.browsing[.library] = .init(show: .favorites, mediaType: .videos)
        let empty = await grid.prepareViewOptions(window.browsing[.library])!
        assert(empty.totalCount == 0 && empty.state == .loaded)
    }

    @MainActor static func checkCatalogSort(_ client: ImmichClient, _ user: User) async throws {
        let name = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appending(path: name)
        let store = LibraryIndexStore(authorization: UUID(), account: name, owner: user.id, base: root)
        let library = LibraryIndex(store: store, client: client, owner: user.id)
        let services = AccountServices(client: client, user: user, cacheUserID: name, libraryIndex: library)
        let window = LibrarySession(services: services)
        let grid = window.gridModel(for: .library)
        defer {
            library.stop()
            try? FileManager.default.removeItem(at: root)
            for key in ["sortBy", "order"] {
                UserDefaults.standard.removeObject(forKey: "browsing.\(client.apiURL.absoluteString)|\(name).\(GridPage.library.key(key))")
            }
            PagingProtocol.holdMonth.withLock { $0 = nil }
            PagingProtocol.expectedFeed.withLock { $0 = nil }
            PagingProtocol.indexIDs.withLock { $0 = nil }
            PagingProtocol.monthRequests.withLock { $0 = [] }
        }
        PagingProtocol.expectedFeed.withLock { $0 = .photos }
        PagingProtocol.indexIDs.withLock { $0 = ["live"] }
        await services.resolveVersion()
        await grid.reload()
        let month = "2026-01-01"
        // One upload month spans more than the initial local page.
        let added = ImmichDate.parse("2026-01-20T12:00:00Z")!
        let rows = (0...500).map { offset in
            IndexedAsset(id: "item-\(offset)", owner: user.id, video: false, favorite: false, ratio: 1, projection: "unknown",
                         taken: ImmichDate.parse(month), added: added.addingTimeInterval(Double(offset)))
        }
        try await store.publish(.library, units: [.init(key: month, rows: rows)], lease: library.lease)
        try await store.replaceStacks([], lease: library.lease)
        let orders: [(GridOrder, LibraryIndexStore.Feed, String)] = [
            (.newestFirst, .added, "item-500"), (.oldestFirst, .addedOldest, "item-0")
        ]
        for (order, feed, first) in orders {
            PagingProtocol.expectedFeed.withLock { $0 = feed }
            PagingProtocol.holdMonth.withLock { $0 = month }
            let options = GridArrangement(sortBy: .dateAdded, order: order)
            window.browsing[.library] = options
            let change = Task {
                guard let candidate = await grid.prepareViewOptions(options) else { fatalError("Missing sort") }
                grid.applyPreparedViewOptions(candidate)
            }
            let deadline = ContinuousClock.now + .seconds(5)
            while PagingProtocol.delayed.withLock({ $0 == nil }) {
                guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
                try await Task.sleep(for: .milliseconds(2))
            }
            assert(grid.arrangement == options, "Sort still waiting on the server")
            assert(grid.asset(0, 0)?.id == first && !grid.canMutate([first]))
            while grid.totalCount < rows.count {
                guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
                try await Task.sleep(for: .milliseconds(2))
            }
            assert(Set(grid.sections[0].assets!.map(\.id)).count == rows.count)
            PagingProtocol.holdMonth.withLock { $0 = nil }
            PagingProtocol.delayed.withLock { $0 }!.finishDelayed()
            PagingProtocol.delayed.withLock { $0 = nil }
            await change.value
            await grid.loadIfNeeded()
            assert(grid.item("live")?.provisional == false && grid.item(first) == nil)
        }
        // A new choice during the fade must discard the earlier candidate.
        window.browsing[.library].sortBy = .dateTaken
        let superseded = await grid.prepareViewOptions(window.browsing[.library])!
        window.browsing[.library].sortBy = .dateAdded
        grid.applyPreparedViewOptions(superseded)
        assert(grid.arrangement == window.browsing[.library] && grid.item("live") != nil)
    }

    @MainActor static func checkIndexedTimeline(_ client: ImmichClient, _ user: User) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: root)
            PagingProtocol.indexIDs.withLock { $0 = nil }
            PagingProtocol.monthRequests.withLock { $0 = [] }
            PagingProtocol.filteredLibrary.withLock { $0 = false }
            PagingProtocol.indexCursor.withLock { $0 = false }
        }
        let store = LibraryIndexStore(authorization: UUID(), account: "test", owner: user.id, base: root)
        let library = LibraryIndex(store: store, client: client, owner: user.id)
        let services = AccountServices(client: client, user: user, cacheUserID: "index-check", libraryIndex: library)
        let first = LibrarySession(services: services)
        let second = LibrarySession(services: services)
        let a = first.gridModel(for: .library)
        let b = second.gridModel(for: .library)
        PagingProtocol.indexIDs.withLock { $0 = ["old", "keep"] }
        await a.reload()
        assert(a.item("old") != nil && a.totalCount == 2)
        // January slides out of the opening pair without losing any assets.
        PagingProtocol.newerMonths.withLock { $0 = ["2026-03-01", "2026-02-01"] }
        a.indexScrolling = true
        let deep = Task { await a.reload() }
        while !a.hasDeferredRefresh && a.sections.count == 1 { await Task.yield() }
        assert(a.hasDeferredRefresh && a.item("old") != nil)
        a.indexScrolling = false
        await deep.value
        assert(a.sections.count == 3 && a.sections.last?.assets == nil)
        PagingProtocol.newerMonths.withLock { $0 = [] }
        await a.reload()
        library.invalidate()
        PagingProtocol.indexIDs.withLock { $0 = ["new", "keep"] }
        PagingProtocol.holdMonth.withLock { $0 = "2026-01-01" }
        let cold = Task { await b.reload() }
        while PagingProtocol.delayed.withLock({ $0 == nil }) || b.state != .loaded { await Task.yield() }
        assert(b.item("old") == nil && b.sections.first?.assets == nil && b.totalCount == 2)
        assert(b.aspectRatio(0, 0) == 1.5 && !b.canMutate(["old"]))
        PagingProtocol.holdMonth.withLock { $0 = nil }
        PagingProtocol.delayed.withLock { $0 }!.finishDelayed()
        PagingProtocol.delayed.withLock { $0 = nil }
        await cold.value
        assert(b.item("new") != nil && b.item("old") == nil)
        b.selection = ["keep"]
        b.viewerID = "keep"
        b.measuredAnchor = .init(asset: "new", frame: CGRect(x: 0, y: 18, width: 100, height: 80))
        b.timelineViewport = .init(offset: 40, topInset: 0, width: 800, thumbnailSize: 5, source: .library)
        PagingProtocol.indexIDs.withLock { $0 = ["keep"] }
        await b.reload()
        assert(b.viewerID == "keep" && b.selection == ["keep"])
        assert(b.restoration?.asset == "keep" && b.restoration?.frame.minY == 18)
        PagingProtocol.monthRequests.withLock { $0 = [] }
        PagingProtocol.indexCount.withLock { $0 = 2 }
        await b.reload()
        PagingProtocol.indexCount.withLock { $0 = nil }
        let uncertain = try await store.opening(.photos, lease: library.lease)
        assert(uncertain.isEmpty && PagingProtocol.monthRequests.withLock { $0.count } == 2)
        assert(b.viewerID == "keep" && b.selection == ["keep"])
        b.indexScrolling = true
        PagingProtocol.indexIDs.withLock { $0 = ["added", "keep"] }
        let moving = Task { await b.reload() }
        while !b.hasDeferredRefresh { await Task.yield() }
        assert(b.item("added") == nil)
        b.indexScrolling = false
        await moving.value
        assert(b.item("added") != nil)
        b.indexTransition = true
        PagingProtocol.indexIDs.withLock { $0 = ["later", "added", "keep"] }
        let interrupted = Task { await b.reload() }
        while !b.hasDeferredRefresh { await Task.yield() }
        b.cancelLoading()
        await interrupted.value
        b.indexTransition = false
        assert(!b.hasDeferredRefresh && b.item("later") == nil)
        // A lock in a different window fences the held refresh and purges the old membership.
        PagingProtocol.holdMonth.withLock { $0 = "2026-01-01" }
        let held = Task { await b.reload() }
        while PagingProtocol.delayed.withLock({ $0 == nil }) { await Task.yield() }
        try await services.invalidateOfflineForMutation(ids: ["keep"]) {
            first.exploreRemoveFromGrids(["keep"])
        }
        PagingProtocol.holdMonth.withLock { $0 = nil }
        PagingProtocol.delayed.withLock { $0 = nil }
        await held.value
        let retired = try await store.opening(.photos, lease: library.lease)
        assert(retired.isEmpty && b.item("keep") == nil && b.viewerID == nil)
        PagingProtocol.indexIDs.withLock { $0 = [] }
        await b.reload()
        let empty = try await store.opening(.photos, lease: library.lease)
        assert(empty.isEmpty && b.totalCount == 0 && b.selection.isEmpty && b.viewerID == nil)
        PagingProtocol.filteredLibrary.withLock { $0 = true }
        for (window, cursor) in [(first, false), (second, true)] {
            PagingProtocol.indexCursor.withLock { $0 = cursor }
            let grid = window.gridModel(for: .videos)
            await grid.reload()
            let items = try await grid.viewerAllItems()
            assert(items.map(\.id) == ["filtered-1", "filtered-3"])
            let saved = try await store.opening(.videos, lease: library.lease)
            assert(saved.flatMap(\.rows).map(\.id) == ["filtered-1"])
        }
        try await services.invalidateOfflineForMutation(ids: ["filtered-1"]) {
            let current = try await store.opening(.videos, lease: IndexLease())
            assert(current.isEmpty)
        }
        library.stop()
    }

    static func checkCameraUploadOrder(_ client: ImmichClient) async throws {
        for minor in [0, 2] {
            let version = ServerVersion(major: 3, minor: minor, patch: 0)
            for order in GridOrder.allCases {
                let items = try await AssetGridModel.cameraUploads(in: "2026-01-01", client: client, version: version, order: order)
                assert(items.map(\.id) == (order == .oldestFirst ? ["early", "late"] : ["late", "early"]))
            }
            let empty = try await AssetGridModel.cameraUploads(in: "2026-02-01", client: client, version: version, order: .oldestFirst)
            assert(empty.isEmpty)
        }
    }

    @MainActor static func checkVideoPosition(_ window: LibrarySession) async throws {
        PagingProtocol.filteredLibrary.withLock { $0 = true }
        defer { PagingProtocol.filteredLibrary.withLock { $0 = false } }
        let model = window.gridModel(for: .videos)
        await model.loadIfNeeded()
        let items = try await model.viewerAllItems()
        assert(items.map(\.id) == ["filtered-1", "filtered-3"])
        let month = model.sections.last!.id
        model.viewportAnchor = ("filtered-3", month, 0)
        window.browsing[.videos].show = .favorites
        let favorites = await model.prepareViewOptions(window.browsing[.videos])!
        model.applyPreparedViewOptions(favorites)
        assert(model.timelineJump?.atStart == true && model.totalCount == 1)
        window.browsing[.videos].showAllItems()
        let all = await model.prepareViewOptions(window.browsing[.videos])!
        model.applyPreparedViewOptions(all)
        assert(model.timelineJump?.section == month && model.item("filtered-3") != nil)
    }

    @MainActor private static func checkDateModes(_ model: AssetGridModel, assetID: String) {
        let requests = PagingProtocol.requests.withLock { $0 }
        // The first photo can stay visible throughout a round trip to the album title.
        for (offset, expected): (CGFloat, CGFloat?) in [(-54, nil), (86, 140), (-46, 8), (-54, nil)] {
            let saved = TimelineViewport(offset: offset, topInset: 54, width: 800, thumbnailSize: 120, source: .album("fixture"))
            assert(saved.offset == expected)
        }
        model.selection = [assetID]
        model.viewportAnchor = (assetID, model.sections[0].id, 0)
        for mode in [LibraryMode.weeks, .months, .years, .days] {
            model.timelineViewport = .init(offset: 120, topInset: 96, width: 800, thumbnailSize: 120, source: model.source)
            assert(model.timelineViewport?.offset == 120)
            model.changeTimelineMode(mode)
            assert(model.timelineMode == mode && model.timelineViewport == nil)
            assert(model.viewportAnchor?.asset == assetID && model.selection == [assetID])
            let slices = model.dateGroups(for: mode).flatMap(\.slices)
            assert(slices.count == 1 && slices[0].section == 0 && slices[0].indices == 0..<1)
            assert(model.asset(0, 0)?.id == assetID)
        }
        assert(PagingProtocol.requests.withLock { $0 } == requests)
        model.selection.removeAll()
        model.viewportAnchor = nil
    }

    @MainActor private static func checkOfflineFirstPaint(client: ImmichClient) async throws {
        let authorization = UUID()
        let binding = Data(SHA256.hash(data: Data("fixture".utf8))).base64EncodedString()
        let store = LibraryIndexStore(authorization: authorization, account: binding, owner: "owner")
        let lease = IndexLease()
        let photo = IndexedAsset(id: "cached", owner: "owner", video: false, favorite: true,
                                 ratio: 1, projection: "unknown", taken: Date(timeIntervalSince1970: 1797000000))
        try await store.publish(.library, units: [.init(key: "2026-12-01", rows: [photo])], lease: lease)
        try await store.replaceStacks([], lease: lease)
        _ = try await store.finishSync(lease: lease)
        let png = try Data(contentsOf: URL(filePath: "Mimich/Assets.xcassets/MimichAppIcon.appiconset/icon_512x512@2x.png"))
        let index = LibraryIndex(store: store, client: client, owner: "owner")
        let info = AssetResponse(id: "cached", ownerId: "owner", type: .image, originalFileName: "Local.jpg",
                                 fileCreatedAt: "2026-12-11T00:00:00Z", localDateTime: "2026-12-11T00:00:00Z",
                                 isFavorite: true, isTrashed: false, visibility: "timeline",
                                 exifInfo: Exif(make: "Camera", iso: 100))
        try await index.retainDetails([info], excluding: ["cached"], lease: lease)
        try await index.retainDetails([info], excluding: [], versions: ["cached": "stale"], lease: lease)
        let missing = try await store.pendingDetails()
        precondition(missing.map(\.id) == ["cached"])
        let online = AccountServices(client: client, user: User(id: "owner", email: "", name: ""),
                                     cacheUserID: "backfill", libraryIndex: index)
        PagingProtocol.mediaInfo.withLock { $0 = true }
        let initialRequests = PagingProtocol.requests.withLock { $0 }
        try await index.background.syncDetails(online, lease: index.lease)
        try await index.background.syncDetails(online, lease: index.lease)
        PagingProtocol.mediaInfo.withLock { $0 = false }
        precondition(PagingProtocol.requests.withLock { $0 } == initialRequests + 1)
        let filled = try await store.pendingDetails()
        precondition(filled.isEmpty)
        let target = try await store.mediaPage(after: nil, selection: .init(photo: .preview)).first!
        let published = try await store.publishMedia(target, image: MediaImage(png), validator: "", lease: lease)
        precondition(published)
        let account = AccountStore.Account(serverURL: client.serverURL, apiURL: client.apiURL, credential: .apiKey("fixture"))
        AccountVault.testEntry = .init(id: "fixture", account: account, userID: "owner", offlineAuthorization: authorization)
        AccountVault.testClient = client
        PagingProtocol.holdIdentity.withLock { $0 = true }
        let app = AppModel()
        let restore = Task { await app.restore() }
        for _ in 0..<100 where PagingProtocol.delayed.withLock({ $0 == nil }) || app.catalogLaunch == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        assert(app.catalogLaunch != nil && app.services == nil)
        let identity = PagingProtocol.delayed.withLock { let result = $0; $0 = nil; return result }!
        identity.client?.urlProtocol(identity, didFailWithError: URLError(.notConnectedToInternet))
        await restore.value
        guard case .signedOut = app.phase else { fatalError("A failed transport must leave the launch phase") }
        guard let launch = app.catalogLaunch, app.services == nil else {
            fatalError("The local index must still open the library window")
        }
        let services = AccountServices(catalog: launch)
        let before = PagingProtocol.requests.withLock { $0 }
        let offlineInfo = await services.catalog?.detail("cached")
        precondition(offlineInfo?.exifInfo?.iso == 100 && offlineInfo?.originalFileName == "Local.jpg")
        let tile = await services.pipeline.gridThumbnail("cached", size: .thumbnail)
        let warm = await services.pipeline.gridThumbnail("cached", size: .thumbnail)
        let fitted = await services.pipeline.viewerPhoto("cached", fittedPixels: 768)
        let unavailable = await services.pipeline.original("cached")
        precondition(tile?.width == 320 && tile === warm && fitted?.image.width == 768 && unavailable == nil)
        // A signed-in window that loses transport can show the local original without
        // leaving unedited pixels in the normal edited cache when the connection returns.
        let disconnected = ImagePipeline(client: client, managedImage: { _, use in use == .original ? MediaArtwork(data: png, quality: .original) : nil })
        disconnected.deferThumbnails()
        let fallback = await disconnected.gridThumbnail("original-only", size: .thumbnail)
        let detail = await disconnected.viewerPhoto("original-only", fittedPixels: 768)
        precondition(fallback?.width == 320 && detail?.image.width == 768 && detail?.quality == .original)
        precondition(fitted?.quality == .preview && fitted?.bytes == png.count)
        precondition(disconnected.resumeThumbnails())
        precondition(disconnected.cachedThumbnail("original-only", size: .thumbnail) == nil)
        precondition(PagingProtocol.requests.withLock { $0 } == before)
        let session = LibrarySession(services: services)
        let favorites = session.gridModel(for: .favorites)
        await favorites.loadIfNeeded()
        assert(favorites.item("cached")?.isFavorite == true && !favorites.canMutate(["cached"]))
        let videos = session.gridModel(for: .videos)
        await videos.loadIfNeeded()
        assert(videos.totalCount == 0)
        session.endSession()
        launch.lease.cancel()
        try await launch.store.retire()
        AccountVault.testEntry = nil
        AccountVault.testClient = nil
        PagingProtocol.holdIdentity.withLock { $0 = false }
    }

    /// Assign Location: a month that fails isn't counted as checked, and only failed months are retried.
    @MainActor static func checkAssignLocation(_ session: LibrarySession) async throws {
        let saved = session.browsing[.geolocation]
        defer { session.browsing[.geolocation] = saved }
        assert(saved.location == .missing)
        let model = session.gridModel(for: .geolocation)
        func scanned() async throws {
            for _ in 0..<300 where model.checkingLocations { try await Task.sleep(for: .milliseconds(10)) }
            assert(!model.checkingLocations, "The location scan must finish")
        }
        let months = ["2026-03-01", "2026-02-01", "2026-01-01"]

        // Every month fails: nothing is shown, and the scan is incomplete rather than "all located".
        PagingProtocol.failingMonths.withLock { $0 = Set(months) }
        await model.reload()
        try await scanned()
        assert(model.state == .loaded && model.totalCount == 0 && model.uncheckedLocationMonths == 3)

        // Retrying checks them again; one still fails.
        PagingProtocol.failingMonths.withLock { $0 = ["2026-02-01"] }
        model.retryLocationCheck()
        try await scanned()
        assert(model.uncheckedLocationMonths == 1)
        assert(model.totalCount == 1 && model.item("2026-01-01-missing") != nil, "Only owned items without a location show")
        assert(model.item("2026-01-01-located") == nil && model.item("2026-01-01-partner") == nil)

        // A retry requests only the month that failed, and completes the list.
        PagingProtocol.failingMonths.withLock { $0 = [] }
        PagingProtocol.monthRequests.withLock { $0 = [] }
        model.retryLocationCheck()
        try await scanned()
        assert(PagingProtocol.monthRequests.withLock { $0 } == ["2026-02-01"])
        assert(model.uncheckedLocationMonths == 0 && model.totalCount == 2)

        // An interrupted scan stays incomplete, a late response from it is ignored, and a retry finishes it.
        PagingProtocol.holdMonth.withLock { $0 = "2026-01-01" }
        await model.reload()
        for _ in 0..<100 where PagingProtocol.delayed.withLock({ $0 == nil }) { try await Task.sleep(for: .milliseconds(10)) }
        let held = PagingProtocol.delayed.withLock { value in let result = value; value = nil; return result }!
        assert(model.checkingLocations && model.uncheckedLocationMonths == 0)
        model.cancelLoading()
        PagingProtocol.holdMonth.withLock { $0 = nil }
        held.finishDelayed()
        try await Task.sleep(for: .milliseconds(50))
        assert(!model.checkingLocations && model.uncheckedLocationMonths >= 1 && model.item("2026-01-01-missing") == nil)
        model.retryLocationCheck()
        try await scanned()
        assert(model.uncheckedLocationMonths == 0 && model.totalCount == 2)

        // A request cancelled outside the app is a failed month too, and can be retried.
        PagingProtocol.cancelledMonths.withLock { $0 = ["2026-01-01"] }
        await model.reload()
        try await scanned()
        assert(model.uncheckedLocationMonths == 1 && model.totalCount == 1)
        PagingProtocol.cancelledMonths.withLock { $0 = [] }
        model.retryLocationCheck()
        try await scanned()
        assert(model.uncheckedLocationMonths == 0 && model.totalCount == 2)

        // Assigning a location removes the item from the list.
        model.setLocation(["2026-01-01-missing"], latitude: 1, longitude: 2)
        assert(model.totalCount == 1 && model.uncheckedLocationMonths == 0)

        // Another window confirms a location while an older month response is still in flight.
        for location in [GridLocation.missing, .all] {
            session.browsing[.geolocation].location = location
            PagingProtocol.holdMonth.withLock { $0 = "2026-01-01" }
            await model.reload()
            await model.viewerLoadSection(0)
            for _ in 0..<100 where PagingProtocol.delayed.withLock({ $0 == nil }) { try await Task.sleep(for: .milliseconds(10)) }
            if location == .all {
                model.ensureLoaded(2)
                for _ in 0..<100 where PagingProtocol.delayed.withLock({ $0 == nil }) { try await Task.sleep(for: .milliseconds(10)) }
            }
            let stale = PagingProtocol.delayed.withLock { value in let result = value; value = nil; return result }!
            session.setLocationInGrids(["2026-01-01-missing"], latitude: 1, longitude: 2)
            PagingProtocol.holdMonth.withLock { $0 = nil }
            stale.finishDelayed()
            await model.viewerLoadSection(2)
            try await scanned()
            if location == .missing {
                assert(model.item("2026-01-01-missing") == nil, "A stale month must not reinsert an item located in another window")
            } else {
                assert(model.item("2026-01-01-missing")?.latitude == 1 && model.item("2026-01-01-missing")?.longitude == 2,
                       "A stale month must not restore the old GPS badge")
            }
        }
    }

    @MainActor static func checkMemoryPlayback(_ session: LibrarySession) async {
        let assets = ["a", "private", "hidden", "trashed", "b"].map { id in
            AssetResponse(id: id, ownerId: "owner", type: id == "b" ? .video : .image, originalFileName: id,
                          fileCreatedAt: "2025-01-01", localDateTime: "2025-01-01", isFavorite: false,
                          isTrashed: id == "trashed", visibility: id == "private" ? "locked" : "timeline")
        }
        let memory = ExploreMemory(id: "demo", type: "on_this_day", data: .init(year: 2025), assets: assets, isSaved: false)
        session.services.hiddenAssetIDs.insert("hidden")
        defer { session.services.hiddenAssetIDs.remove("hidden") }
        assert(memory.visible(excluding: ["a", "b", "hidden"]) == nil)
        let timeline = AssetGridModel(source: .library, session: session)
        timeline.timelineMemories = .init(day: "2026-01-01", duration: 8, cards: [memory.visible(excluding: ["hidden"])!])
        timeline.selectMemory(memory.id)
        timeline.changeTimelineMode(.weeks)
        assert(timeline.hasTimelineMemories && timeline.timelineMemories?.duration == 8)
        timeline.exploreRemove(["a"])
        assert(timeline.timelineMemories?.cards.first?.assets.map(\.id) == ["b"])
        timeline.exploreRemove(["b"])
        assert(!timeline.hasTimelineMemories && timeline.selectedMemoryID == nil)

        // Inserting or removing the row above the viewport keeps the same photo at the same Y.
        func viewport(_ offset: CGFloat) -> TimelineViewport {
            TimelineViewport(offset: offset, topInset: 54, width: 800, thumbnailSize: 120, source: .library)
        }
        assert(viewport(-54).offsetBelowHeader(0) == nil)
        assert(viewport(100).offsetBelowHeader(218) == nil)
        assert(viewport(450).offsetBelowHeader(0) == 450)
        assert(viewport(668).offsetBelowHeader(218) == 450)

        var card = memory
        guard let model = AssetGridModel(memory: memory, duration: 0, session: session, changed: { card = $0 }),
              let playback = model.memoryPlayback else { fatalError("Missing memory viewer") }
        await model.reload()
        assert(model.source == .memory(memory.id) && !model.source.excludesArchived && !model.source.supportsDateGrouping)
        assert(playback.duration == 1 && model.viewerID == "a")
        assert(model.filmstrip(around: "a").map(\.id) == ["a", "b"])
        playback.toggle(in: model)
        playback.advance(from: "a", in: model)
        assert(model.viewerID == "a" && playback.status == .paused)
        playback.toggle(in: model)
        playback.advance(from: "a", in: model)
        playback.advance(from: "a", in: model)
        assert(model.viewerID == "b" && model.selection == ["b"] && playback.status == .playing)
        playback.advance(from: "b", in: model)
        assert(playback.status == .finished)
        playback.toggle(in: model)
        assert(model.viewerID == "a" && playback.status == .playing)
        await playback.toggleSaved(in: model)
        assert(card.isSaved == true && card.assets.count == 2)
        await playback.removeAsset("a", in: model)
        assert(model.viewerID == "b" && model.selection == ["b"] && card.assets.map(\.id) == ["b"])
        assert(!session.services.hiddenAssetIDs.contains("a"))
        model.removeMemoryItems(["b"])
        playback.advance(from: "b", in: model)
        assert(card.assets.isEmpty && model.viewerID == nil && model.selection.isEmpty)
    }

    @MainActor static func checkPlaceSync(_ client: ImmichClient) async throws {
        try await checkPlaceLifecycle(client)
        try await checkPlaceChoices(client)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let store = LibraryIndexStore(authorization: UUID(), account: "test", owner: "owner", base: root)
        defer {
            UserDefaults.standard.removeObject(forKey: store.pauseKey + ".places")
            try? FileManager.default.removeItem(at: root)
        }
        let index = LibraryIndex(store: store, client: client, owner: "owner")
        func row(_ id: String, _ latitude: Double?) -> IndexedAsset {
            IndexedAsset(id: id, owner: "owner", video: false, favorite: false, ratio: 1, projection: "unknown",
                         latitude: latitude, longitude: 121, city: "Shanghai", country: "China")
        }
        let first = row("first", 31.12345678)
        let second = row("second", first.latitude)
        let third = row("third", 31.12345679)
        try await store.publish(.library, units: [.init(key: "2026-01-01", rows: [first, second, third, row("noGPS", nil)])],
                                lease: index.lease)
        func waitFor(_ condition: () -> Bool) async throws {
            for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
            precondition(condition(), "Place sync timed out")
        }
        actor Server {
            var urls: [URL] = []
            func send(_ url: URL) throws -> (Data, HTTPURLResponse) {
                precondition(url.host() == "geo.test")
                urls.append(url)
                let match = #"{"features":[{"properties":{"city":"上海","country":"中国","countrycode":"cn"}}]}"#
                let body = url.absoluteString.contains("31.12345679") ? #"{"features":[]}"# : match
                return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        let server = Server()
        let photon = PhotonPlaceLookup { try await server.send($0) }
        let user = User(id: "owner", email: "", name: "")
        let services = AccountServices(client: client, user: user, cacheUserID: user.id, photon: photon, libraryIndex: index)
        let sync = services.placeSync!
        photon.update { $0.enabled = true }
        sync.reload(index.lease)
        sync.sync()
        precondition(!sync.available && !sync.running)
        photon.update {
            $0.endpoint = "https://geo.test"
            $0.localCountries = ["CN"]
        }
        try await waitFor { !sync.loading }
        precondition(sync.total == 3 && !sync.automatic && sync.resolved == 0)
        sync.sync()
        try await waitFor { sync.resolved == 2 }
        sync.pause()
        precondition(sync.paused && !sync.running)
        let restarted = PlaceSync(store: store, photon: photon, offline: false)
        restarted.reload(index.lease)
        try await waitFor { !restarted.loading }
        precondition(restarted.paused && restarted.resolved == 2)
        restarted.sync()
        try await waitFor { !restarted.loading && !restarted.running }
        let requests = await server.urls
        precondition(requests.count == 2 && requests.allSatisfy { $0.absoluteString.contains("lang=default") })
        precondition(restarted.unmatched == 1 && restarted.resolved == 2)
        let offline = PhotonPlaceLookup { _ in fatalError("Offline lookup") }
        offline.update { $0 = photon.preferences }
        let reader = PlaceSync(store: store, photon: offline, offline: true)
        reader.reload(index.lease)
        try await waitFor { !reader.loading }
        precondition(reader.location("first")?.title == "上海" && reader.location("second")?.address == "上海 · 中国")
        precondition(reader.city("Shanghai", id: "third") == "上海" && reader.country("China") == "中国")
        precondition(reader.location("third") == nil && reader.unmatched == 1)
        let session = LibrarySession(services: services)
        let grid = AssetGridModel(source: .library, session: session)
        let asset = AssetResponse(id: first.id, type: .image, originalFileName: "one.jpg", fileCreatedAt: "2026-01-01",
                                  localDateTime: "2026-01-01", isFavorite: false, isTrashed: false,
                                  exifInfo: Exif(latitude: first.latitude, longitude: first.longitude, city: first.city))
        session.metadata.viewerSnapshot = AssetItem(asset)
        grid.open(first.id)
        precondition(grid.viewerPlaceTitle(for: AssetItem(asset)) == "上海" && !grid.isResolvingPlace(for: first.id))
        await grid.resolveViewerPlace(grid.placeRequest!)
        precondition(!grid.fetchedViewerPlace(first.id) && grid.viewerAddress(for: asset) == "上海 · 中国")

        // Rebuild includes pre-classification names and fresh negative results. A pause
        // after the first key must not cause that key to be looked up again on resume.
        let oldName = PlaceLocation(title: "District", address: "District", countryCode: "CN",
                                    language: "default", city: "Shanghai", country: "China")
        let shared = PlaceCoordinate(latitude: first.latitude, longitude: first.longitude)!
        try await index.remember(oldName, for: PhotonCacheScope(photon.preferences).prefix(shared) + "default")
        let calls = Mutex<[String]>([])
        let custom = PhotonPlaceLookup { url in
            precondition(url.host() == "geo.test")
            let key = url.absoluteString.contains("31.12345679") ? "third" : "shared"
            let number = calls.withLock { $0.append(key); return $0.count }
            if number == 2 { throw URLError(.timedOut) }
            let match = #"{"features":[{"properties":{"city":"Shanghai","countrycode":"cn","name":"Theatre","osm_key":"amenity","osm_value":"theatre"}}]}"#
            let body = number == 3 ? match : #"{"features":[]}"#
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        custom.update { $0 = photon.preferences }
        custom.resultCache = index
        let rebuild = PlaceSync(store: store, photon: custom, offline: false)
        rebuild.reload(index.lease)
        try await waitFor { rebuild.canRebuild }
        let chosen = PlaceLocation(title: "Manual", address: "Manual", countryCode: "CN",
                                   language: "default", city: nil, country: nil)
        try await rebuild.apply(chosen, to: rebuild.selection(["first"])!)
        rebuild.sync()
        try await waitFor { !rebuild.loading && !rebuild.running }
        precondition(calls.withLock { $0.isEmpty } && !reader.canRebuild)
        rebuild.rebuild()
        precondition(rebuild.location("second") == oldName && !rebuild.canRebuild)
        try await waitFor { rebuild.awaitingRetry == 2 }
        precondition(rebuild.location("second") == oldName && rebuild.checked == 1 && rebuild.pendingRefresh == 2)
        rebuild.pause()
        rebuild.suspend()
        let resumed = PlaceSync(store: store, photon: custom, offline: false)
        resumed.reload(index.lease)
        try await waitFor { !resumed.loading }
        precondition(resumed.paused && resumed.rebuilding && resumed.location("second") == oldName)
        resumed.setAutomatic(true)
        precondition(resumed.automatic && resumed.paused && !resumed.loading)
        resumed.setAutomatic(false)
        precondition(resumed.paused && !resumed.loading)
        resumed.sync()
        try await waitFor { resumed.canRebuild }
        precondition(calls.withLock { $0 } == ["third", "shared", "shared"])
        precondition(resumed.location("first") == chosen && resumed.location("second")?.title == "Theatre")
        precondition(resumed.checked == 3 && resumed.unmatched == 1 && !resumed.automatic)
        resumed.rebuild()
        try await waitFor { resumed.canRebuild }
        precondition(calls.withLock { $0.count } == 5 && resumed.pendingRefresh == 0)
        reader.reload(index.lease)
        try await waitFor { !reader.loading }
        precondition(reader.location("second")?.title == "Theatre" && reader.location("first") == chosen)
        resumed.suspend()

        try await store.publish(.library, units: [.init(key: "2026-01-01", rows: [row("first", 32)])], lease: index.lease)
        reader.reload(index.lease)
        try await waitFor { !reader.loading }
        precondition(reader.total == 1 && reader.resolved == 0 && reader.location("second") == nil)
        photon.update { $0.endpoint = PhotonEndpoint.standard }
        precondition(!restarted.available && restarted.total == 0)
        let after = await server.urls
        precondition(after == requests)

        // Persist the server's cooldown even when the user retries immediately after relaunch.
        let limited = PhotonPlaceLookup { url in
            precondition(url.host() == "limited.test")
            return (Data(), HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil,
                                            headerFields: ["Retry-After": "120"])!)
        }
        limited.update { $0.enabled = true; $0.endpoint = "https://limited.test" }
        limited.resultCache = index
        let waiting = PlaceSync(store: store, photon: limited, offline: false)
        waiting.reload(index.lease)
        waiting.setAutomatic(true)
        try await waitFor { waiting.awaitingRetry == 1 }
        waiting.suspend()
        let quiet = PhotonPlaceLookup { _ in fatalError("Retry-After ignored") }
        quiet.update { $0 = limited.preferences }
        quiet.resultCache = index
        let continued = PlaceSync(store: store, photon: quiet, offline: false)
        continued.reload(index.lease)
        try await waitFor { continued.running }
        precondition(continued.automatic && continued.awaitingRetry == 1)
        continued.sync()
        try await waitFor { continued.running }
        precondition((continued.retry?.timeIntervalSinceNow ?? 0) > 60)
        quiet.update { $0.endpoint = PhotonEndpoint.standard }
        precondition(!continued.running && !continued.automatic && !continued.available)

        // A late response from a retired request cannot repopulate the cleared pool.
        let (sent, notice) = AsyncStream<Void>.makeStream()
        let (reply, finish) = AsyncStream<Void>.makeStream()
        let late = PhotonPlaceLookup { url in
            notice.yield(())
            for await _ in reply { break }
            return try await server.send(url)
        }
        late.update { $0.enabled = true; $0.endpoint = "https://geo.test" }
        let switching = AccountServices(client: client, user: user, cacheUserID: user.id, photon: late, libraryIndex: index)
        let clearing = switching.placeSync!
        clearing.reload(index.lease)
        clearing.sync()
        var started = sent.makeAsyncIterator()
        _ = await started.next()
        try await switching.clearCachedDetails()
        finish.yield(())
        try await waitFor { !clearing.loading }
        precondition(clearing.paused && !clearing.running && clearing.resolved == 0)
        let point = PlaceCoordinate(latitude: 32, longitude: 121)!
        let saved = await index.place(for: try PhotonCacheScope(late.preferences).prefix(point) + "en")
        precondition(saved == nil)
        index.stop()
    }

    @MainActor static func checkPlaceChoices(_ client: ImmichClient) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let store = LibraryIndexStore(authorization: UUID(), account: "test", owner: "owner", base: root)
        let index = LibraryIndex(store: store, client: client, owner: "owner")
        defer {
            index.stop()
            UserDefaults.standard.removeObject(forKey: store.pauseKey + ".places")
            try? FileManager.default.removeItem(at: root)
        }
        func row(_ id: String, latitude: Double? = 31) -> IndexedAsset {
            IndexedAsset(id: id, owner: "owner", video: false, favorite: false, ratio: 1, projection: "unknown",
                         latitude: latitude, longitude: 121, city: "Shanghai", country: "China")
        }
        let rows = [row("a"), row("b"), row("c", latitude: 31.0001), row("none", latitude: nil)]
        let month = "2026-01-01"
        try await store.publish(.library, units: [.init(key: month, rows: rows)], lease: index.lease)
        let photon = PhotonPlaceLookup { url in
            let body = #"{"features":[{"properties":{"city":"上海","countrycode":"cn","country":"中国"}}]}"#
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        photon.update { $0.enabled = true; $0.endpoint = "https://geo.test"; $0.localCountries = ["CN"] }
        let user = User(id: "owner", email: "", name: "")
        let services = AccountServices(client: client, user: user, cacheUserID: user.id, photon: photon, libraryIndex: index)
        let sync = services.placeSync!
        func settle(_ sync: PlaceSync) async throws {
            for _ in 0..<500 where sync.loading || sync.running { try await Task.sleep(for: .milliseconds(10)) }
            precondition(!sync.loading && !sync.running && !sync.failed)
        }
        sync.reload(index.lease)
        sync.sync()
        try await settle(sync)
        let before = try await store.savedPlaceRows()
        precondition(sync.total == 3 && sync.resolved == 3 && !sync.canAdjust(["a", "none"]))
        let selection = sync.selection(["a", "a", "c"])!
        precondition(selection.points.count == 2 && selection.radius > 10 && selection.radius < 12)
        let venue = PlaceLocation(title: "剧院", address: "剧院 · 上海", countryCode: "CN", language: "default",
                                  city: "Venue City", country: "中国", osmID: "W:123", landmark: true)
        try await sync.apply(venue, to: selection)
        precondition(sync.location("a") == venue && sync.location("c") == venue)
        precondition(sync.location("b")?.title == "上海" && sync.city("Shanghai", id: "a") == "上海")
        let after = try await store.savedPlaceRows()
        precondition(before == after, "Corrections must not change automatic results")
        let session = LibrarySession(services: services)
        let grid = AssetGridModel(source: .library, session: session)
        let asset = AssetResponse(id: "a", type: .image, originalFileName: "one.jpg", fileCreatedAt: "2026-01-01",
                                  localDateTime: "2026-01-01", isFavorite: false, isTrashed: false,
                                  exifInfo: Exif(latitude: 31, longitude: 121, city: "Shanghai"))
        session.metadata.viewerSnapshot = AssetItem(asset)
        grid.open("a")
        precondition(grid.viewerPlaceTitle(for: AssetItem(asset)) == venue.title && grid.viewerAddress(for: asset) == venue.address)
        precondition(!grid.isResolvingPlace(for: "a") && !grid.fetchedViewerPlace("a"))
        do {
            try await sync.apply(nil, to: selection)
            preconditionFailure("Stale edits must fail")
        } catch is CancellationError {}
        let offline = PhotonPlaceLookup { _ in fatalError("Offline correction used the network") }
        offline.update { $0 = photon.preferences }
        let reader = PlaceSync(store: store, photon: offline, offline: true)
        reader.reload(index.lease)
        try await settle(reader)
        precondition(reader.location("a") == venue && reader.selection(["b"]) == nil)
        try await reader.apply(nil, to: reader.selection(["a"])!)
        precondition(reader.location("a")?.title == "上海" && reader.location("c") == venue)
        try await services.clearCachedDetails()
        try await settle(sync)
        precondition(sync.resolved == 0 && sync.location("c") == venue && sync.correction("a") == nil)
        let pending = sync.selection(["a", "c"])!
        try await store.publish(.library, units: [.init(key: month, rows: [row("a"), row("c", latitude: 32)])], lease: index.lease)
        do {
            try await sync.apply(venue, to: pending)
            preconditionFailure("A changed coordinate must cancel the entire edit")
        } catch is CancellationError {}
        sync.reload(index.lease)
        try await settle(sync)
        precondition(sync.correction("a") == nil && sync.correction("c") == nil)
        try await store.retire()
        precondition(!FileManager.default.fileExists(atPath: store.placeChoicesURL.path))
    }

    @MainActor static func checkPlaceLifecycle(_ client: ImmichClient) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let store = LibraryIndexStore(authorization: UUID(), account: "test", owner: "owner", base: root)
        let index = LibraryIndex(store: store, client: client, owner: "owner")
        defer {
            index.stop()
            UserDefaults.standard.removeObject(forKey: store.pauseKey + ".places")
            try? FileManager.default.removeItem(at: root)
        }
        actor Server {
            var calls: [String] = []
            func send(_ url: URL) -> (Data, HTTPURLResponse) {
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
                let language = query.first { $0.name == "lang" }!.value!
                let latitude = query.first { $0.name == "lat" }!.value!
                calls.append(latitude + "/" + language)
                let body: String
                if calls.count == 1 {
                    body = #"{"features":[{"properties":{"city":"東京","country":"日本","countrycode":"jp"}}]}"#
                } else if calls.count == 2 {
                    body = #"{"features":[{"properties":{"city":"Paris","country":"France","countrycode":"fr"}}]}"#
                } else if calls.count == 3 {
                    body = #"{"features":[{"properties":{"city":"上海市","country":"中国","countrycode":"cn"}}]}"#
                } else if calls.count == 4 {
                    return (Data(), HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: nil)!)
                } else { body = #"{"features":[]}"# }
                return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        let server = Server()
        let photon = PhotonPlaceLookup { await server.send($0) }
        photon.update {
            $0.enabled = true
            $0.endpoint = "https://geo.test"
            $0.localCountries = ["CN"]
        }
        photon.resultCache = index
        let old = photon.preferences
        let scope = try PhotonCacheScope(old)
        let sync = PlaceSync(store: store, photon: photon, offline: false)
        defer { sync.suspend() }
        let fixtures: [(String, Double, String?, String)] = [
            ("CN", 31, "China", "上海"), ("JP", 35, nil, "Tokyo"), ("FR", 48, "France", "Paris")
        ]
        let rows = fixtures.map { code, lat, country, title in
            IndexedAsset(id: code, owner: "owner", video: false, favorite: false, ratio: 1, projection: "unknown",
                         latitude: lat, longitude: 12, city: title, country: country)
        }
        try await store.publish(.library, units: [.init(key: "2026-01-01", rows: rows)], lease: index.lease)
        for (code, lat, country, title) in fixtures {
            let point = PlaceCoordinate(latitude: lat, longitude: 12)!
            let key = try old.legacyCacheKey(point, countryCode: country == nil ? nil : code)
            let value = PlaceLocation(title: title, address: title, countryCode: code, language: code == "CN" ? "default" : "en",
                                      city: title, country: country)
            try await index.remember(value, for: key)
            try await store.setPlaceDeadline(key, days: -10) // Saved 40 days ago by the previous build.
        }
        func settle(_ worker: PlaceSync) async throws {
            for _ in 0..<500 where worker.loading || worker.running { try await Task.sleep(for: .milliseconds(10)) }
            precondition(!worker.failed && !worker.loading && !worker.running)
        }
        let before = try await store.savedPlaceRows()
        sync.reload(index.lease)
        sync.setAutomatic(true)
        try await settle(sync)
        let after = try await store.savedPlaceRows()
        precondition(before.count == 3 && before == after, "Launching must leave saved keys, names and deadlines intact")
        precondition(sync.checked == 3 && sync.resolved == 3 && sync.location("CN")?.title == "上海")
        let initialCalls = await server.calls
        precondition(initialCalls.isEmpty, "Reading existing names must not require a lookup")
        photon.update { $0.localCountries.insert("JP") }
        try await settle(sync)
        precondition(sync.location("JP")?.title == "東京" && sync.location("CN")?.title == "上海")
        let relaunched = PhotonPlaceLookup { _ in fatalError("Offline relaunch") }
        relaunched.update { $0 = photon.preferences }
        let reopened = PlaceSync(store: store, photon: relaunched, offline: true)
        reopened.reload(index.lease)
        try await settle(reopened)
        precondition(reopened.resolved == 3 && reopened.location("JP")?.title == "東京")
        let edited = try await store.savedPlaceRows()
        precondition(edited.count == 4 && before.allSatisfy { edited.contains($0) })
        reopened.suspend()
        photon.update { $0.language = "fr" }
        try await settle(sync)
        precondition(sync.location("FR")?.language == "fr")
        photon.update { $0 = old }
        try await settle(sync)
        let changed = await server.calls
        precondition(changed == ["35.0/default", "48.0/fr"] && sync.location("JP")?.title == "Tokyo")

        let china = PlaceCoordinate(latitude: 31, longitude: 12)!
        let target = scope.prefix(china) + "default"
        try await store.setPlaceDeadline(old.legacyCacheKey(china, countryCode: "CN"), days: -61)
        try await store.save("unrelated", kind: .albums, lease: index.lease)
        let offline = PhotonPlaceLookup { _ in fatalError("Offline refresh") }
        offline.update { $0 = old }
        let reader = PlaceSync(store: store, photon: offline, offline: true)
        reader.reload(index.lease)
        try await settle(reader)
        precondition(reader.resolved == 3 && reader.checked == 2 && reader.pendingRefresh == 1)
        precondition(reader.location("CN")?.title == "上海")
        let hit = try await photon.lookupResult(china, country: "China", allowPublic: true, cacheAllowed: true)
        precondition(hit.cached && hit.location?.title == "上海")
        sync.reload(index.lease)
        try await settle(sync)
        precondition(sync.checked == 3 && sync.location("CN")?.title == "上海市")
        try await store.setPlaceDeadline(target, days: -1)
        sync.reload(index.lease)
        for _ in 0..<500 where sync.awaitingRetry == 0 { try await Task.sleep(for: .milliseconds(10)) }
        precondition(sync.awaitingRetry == 1 && sync.location("CN")?.title == "上海市")
        sync.sync()
        try await settle(sync)
        reader.reload(index.lease)
        try await settle(reader)
        let calls = await server.calls
        precondition(calls == changed + ["31.0/default", "31.0/default", "31.0/default"])
        precondition(reader.location("CN")?.title == "上海市" && reader.pendingRefresh == 0 && reader.unmatched == 0,
                     "An empty refresh must keep the last success and defer the next check")
        _ = try await store.finishSync(lease: index.lease)
        try await store.pruneDetachedPlaces(lease: index.lease)
        let attached = await index.place(for: target)
        precondition(attached?.title == "上海市")
        try await store.publish(.library, units: [.init(key: "2026-01-01", rows: Array(rows.dropFirst()))], lease: index.lease)
        try await store.pruneDetachedPlaces(lease: index.lease)
        let partial = await index.place(for: target)
        precondition(partial != nil)
        _ = try await store.finishSync(lease: index.lease)
        try await store.pruneDetachedPlaces(lease: index.lease)
        let removed = await index.place(for: target)
        precondition(removed == nil)
    }

    @MainActor static func checkViewerPlace(_ client: ImmichClient, _ user: User) async {
        let (requests, arrival) = AsyncStream<URL>.makeStream()
        let (responses, release) = AsyncStream<String>.makeStream()
        var next = requests.makeAsyncIterator()
        let photon = PhotonPlaceLookup { url in
            arrival.yield(url)
            for await body in responses {
                if body == "timeout" { throw URLError(.timedOut) }
                return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            throw CancellationError()
        }
        let services = AccountServices(client: client, user: user, cacheUserID: "example", photon: photon)
        let session = LibrarySession(services: services)
        let grid = AssetGridModel(source: .library, session: session)
        var asset = AssetResponse(id: "one", type: .image, originalFileName: "one.jpg", fileCreatedAt: "2026-01-01",
                                  localDateTime: "2026-01-01", isFavorite: false, isTrashed: false,
                                  exifInfo: Exif(latitude: 0, longitude: 12.345678, city: "City"))
        session.metadata.viewerSnapshot = AssetItem(asset)
        grid.selection = ["one"]
        grid.toggleInfo(at: .grid)
        assert(grid.placeRequest == nil)
        grid.open("one")
        assert(!photon.preferences.enabled && grid.placeRequest == nil)
        assert(grid.viewerPlaceTitle(for: AssetItem(asset)) == "City")
        photon.update { $0.enabled = true }
        let request = grid.placeRequest!
        assert(grid.viewerPlaceTitle(for: AssetItem(asset)) == "City" && grid.isResolvingPlace(for: asset.id))
        let slow = Task { await grid.resolveViewerPlace(request) }
        let url = await next.next()!
        assert(url.host() == "photon.komoot.io" && url.absoluteString.contains("lon=12.3457"))
        assert(grid.viewerPlaceTitle(for: AssetItem(asset)) == "City" && grid.isResolvingPlace(for: asset.id))
        grid.open("two")
        let reply = #"{"features":[{"properties":{"osm_key":"leisure","name":"Park","city":"City"}}]}"#
        release.yield(reply)
        await slow.value
        assert(grid.viewerPlaceTitle(for: AssetItem(asset)) == nil && grid.viewerAddress(for: asset) == nil)
        grid.open("one")
        let current = Task { await grid.resolveViewerPlace(grid.placeRequest!) }
        _ = await next.next()
        release.yield(reply)
        await current.value
        grid.toggleInfo(at: .viewer)
        assert(grid.viewerPlaceTitle(for: AssetItem(asset)) == "Park" && grid.viewerAddress(for: asset) == "Park · City")
        assert(!grid.isResolvingPlace(for: asset.id))
        photon.update { $0.enabled = false }
        assert(grid.placeRequest == nil && grid.viewerPlaceTitle(for: AssetItem(asset)) == "City")
        assert(!grid.isResolvingPlace(for: asset.id) && grid.viewerAddress(for: asset) == nil)
        photon.update { $0.enabled = true }
        assert(grid.viewerPlaceTitle(for: AssetItem(asset)) == "City" && grid.isResolvingPlace(for: asset.id))
        let resumed = Task { await grid.resolveViewerPlace(grid.placeRequest!) }
        _ = await next.next()
        release.yield(reply)
        await resumed.value
        assert(grid.viewerAddress(for: asset) == "Park · City")
        asset.exifInfo?.longitude = 12.345679
        assert(grid.viewerAddress(for: asset) == nil)
        session.metadata.viewerSnapshot = AssetItem(asset)
        assert(grid.viewerPlaceTitle(for: AssetItem(asset)) == "City" && grid.isResolvingPlace(for: asset.id))
        for body in [#"{"features":[]}"#, "timeout"] {
            let fallback = Task { await grid.resolveViewerPlace(grid.placeRequest!) }
            _ = await next.next()
            release.yield(body)
            await fallback.value
            assert(grid.viewerPlaceTitle(for: AssetItem(asset)) == "City" && grid.viewerAddress(for: asset) == nil)
            assert(!grid.isResolvingPlace(for: asset.id))
        }
        asset.exifInfo?.city = "Park"
        session.metadata.viewerSnapshot = AssetItem(asset)
        assert(grid.viewerPlaceTitle(for: AssetItem(asset)) == "Park")
        let identical = Task { await grid.resolveViewerPlace(grid.placeRequest!) }
        _ = await next.next()
        release.yield(reply)
        await identical.value
        assert(grid.viewerPlaceTitle(for: AssetItem(asset)) == "Park" && !grid.isResolvingPlace(for: asset.id))

        asset.exifInfo?.city = nil
        session.metadata.viewerSnapshot = AssetItem(asset)
        assert(grid.viewerPlaceTitle(for: AssetItem(asset)) == String(localized: "Locating…"))
        let unnamed = Task { await grid.resolveViewerPlace(grid.placeRequest!) }
        _ = await next.next()
        release.yield("timeout")
        await unnamed.value
        assert(grid.viewerPlaceTitle(for: AssetItem(asset)) == String(localized: "Location unavailable"))
        assert(!grid.isResolvingPlace(for: asset.id))

        asset.exifInfo = nil
        session.metadata.viewerSnapshot = AssetItem(asset)
        assert(grid.viewerPlaceTitle(for: AssetItem(asset)) == nil)
        await grid.resolveViewerPlace(grid.placeRequest!)
        assert(grid.viewerPlaceTitle(for: AssetItem(asset)) == nil && !grid.isResolvingPlace(for: asset.id))
        services.hiddenAssetIDs.insert("one")
        assert(grid.placeRequest == nil)
        services.hiddenAssetIDs.remove("one")
        for visibility in ["locked", "hidden"] {
            asset.visibility = visibility
            session.metadata.viewerSnapshot = AssetItem(asset)
            assert(grid.placeRequest == nil)
        }
        asset.visibility = "timeline"
        asset.isTrashed = true
        session.metadata.viewerSnapshot = AssetItem(asset)
        assert(grid.placeRequest == nil)
        arrival.finish()
        let extra = await next.next()
        assert(extra == nil)
    }

    @MainActor static func checkAssetInfo(_ session: LibrarySession) {
        let grid = AssetGridModel(source: .library, session: session)
        grid.toggleInfo(at: .grid)
        assert(grid.infoAnchor == nil)
        grid.selection = ["one"]
        grid.toggleInfo(at: .grid)
        grid.selection = ["two"]
        assert(grid.infoAnchor == .grid && grid.currentAssetID == "two")
        grid.selection = ["one", "two"]
        assert(grid.infoAnchor == nil && grid.currentAssetID == nil)
        grid.selection = ["one"]
        grid.toggleInfo(at: .grid)
        grid.open("one")
        assert(grid.infoAnchor == nil)
        grid.toggleInfo(at: .viewer)
        grid.open("two")
        assert(grid.infoAnchor == .viewer && grid.currentAssetID == "two")
        grid.toggleInfo(at: .viewer)
        assert(grid.infoAnchor == nil && grid.viewerID == "two")
        grid.toggleInfo(at: .fullScreen)
        grid.open("three")
        assert(grid.infoAnchor == .fullScreen && grid.currentAssetID == "three")
        grid.viewerID = nil
        assert(grid.infoAnchor == nil)
    }

    @MainActor static func checkKeyboardNavigation(_ session: LibrarySession) async throws {
        let saved = session.browsing[.geolocation]
        session.browsing[.geolocation].location = .missing
        PagingProtocol.keyboardFixture.withLock { $0 = true }
        defer {
            session.browsing[.geolocation] = saved
            PagingProtocol.keyboardFixture.withLock { $0 = false }
            PagingProtocol.holdMonth.withLock { $0 = nil }
        }
        let model = session.gridModel(for: .geolocation)
        for direction in [AssetGridModel.Move.down, .right, .up, .left] {
            let forward = direction == .down || direction == .right
            let start = forward ? "2026-03-01-missing" : "2026-02-01-missing"
            PagingProtocol.holdMonth.withLock { $0 = forward ? "2026-02-01" : "2026-03-01" }
            await model.reload()
            while model.item(start) == nil || PagingProtocol.delayed.withLock({ $0 == nil }) { await Task.yield() }
            model.click(start, flags: [])
            assert(model.currentAssetID == start && model.selection.isEmpty && model.downloadItems.isEmpty)
            assert(model.backdropAssetID == start)
            model.open(start)
            assert(model.backdropAssetID == nil)
            assert(model.downloadItems.map(\.id) == [start])
            model.viewerID = nil
            assert(model.focusedID == start && model.downloadItems.isEmpty)
            model.didQueueDownload([start])
            assert(model.focusedID == start, "Downloading a focused item must preserve focus")
            model.toggleSelection(start)
            assert(model.currentAssetID == start && model.backdropAssetID == nil)
            assert(model.focusedID == nil && model.downloadItems.map(\.id) == [start])
            model.toggleSelection(start)
            assert(model.selection.isEmpty && model.currentAssetID == nil)
            model.toggleSelection(start)
            model.didQueueDownload([start])
            assert(model.selection.isEmpty && model.currentAssetID == nil)
            model.selection = [start, "other"]
            model.viewerID = start
            model.didQueueDownload([start])
            assert(model.selection == [start, "other"], "Viewer downloads must preserve the grid batch")
            model.viewerID = nil
            model.didQueueDownload(["other"])
            assert(model.selection == [start], "Only accepted items leave the selection")
            model.toggleSelection("other")
            model.didQueueDownload([start, "other"])
            assert(model.selection.isEmpty && model.focusedID == nil)
            model.selection = [start]
            let move = Task { await model.move(direction, extending: false) }
            for _ in 0..<30 { await Task.yield() }
            model.setLocation([start], latitude: 1, longitude: 2)
            let held = PagingProtocol.delayed.withLock { value in let old = value; value = nil; return old }!
            PagingProtocol.holdMonth.withLock { $0 = nil }
            held.finishDelayed()
            await move.value
            assert(model.selection.isEmpty && model.focusedID == nil, "An arrow must not move to a different month after its anchor was removed")
        }
        for reload in [false, true] {
            PagingProtocol.holdMonth.withLock { $0 = "2026-02-01" }
            await model.reload()
            while model.item("2026-03-01-missing") == nil || PagingProtocol.delayed.withLock({ $0 == nil }) { await Task.yield() }
            model.selection = ["2026-03-01-missing"]
            let move = Task { await model.move(.down, extending: true) }
            for _ in 0..<30 { await Task.yield() }
            let held = PagingProtocol.delayed.withLock { value in let old = value; value = nil; return old }!
            PagingProtocol.holdMonth.withLock { $0 = nil }
            if reload { await model.reload() }
            else { model.selection = [] }
            let expected = model.selection
            held.finishDelayed()
            await move.value
            assert(model.selection == expected, "A late arrow must not overwrite a newer selection or reload")
        }
    }
}
