import Foundation
import Synchronization

/// Only a positive month with an empty timeline response needs this second, EXIF-independent read.
@main
enum LibraryRecoveryChecks {
    final class Server: URLProtocol, @unchecked Sendable {
        static let pages = Mutex<[Int]>([])
        static let mode = Mutex("normal")
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            precondition(request.httpMethod == "POST" && request.url?.path == "/api/search/metadata")
            precondition(request.value(forHTTPHeaderField: "x-api-key") == "test")
            var data = request.httpBody ?? Data()
            if data.isEmpty, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let n = stream.read(&bytes, maxLength: bytes.count)
                    if n <= 0 { break }
                    data.append(contentsOf: bytes.prefix(n))
                }
            }
            let body = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
            let page = body["page"] as! Int
            Self.pages.withLock { $0.append(page) }
            let mode = Self.mode.withLock { $0 }
            precondition(body["visibility"] as? String == "timeline" && body["withExif"] as? Bool == false)
            precondition(body["withStacked"] as? Bool == true && body["size"] as? Int == 500)
            if mode == "added" {
                precondition(body["createdAfter"] as? String == "2026-03-01T00:00:00Z")
                precondition(body["createdBefore"] as? String == "2026-04-01T00:00:00Z")
                precondition(body["takenAfter"] == nil && body["isFavorite"] as? Bool == true)
            } else {
                precondition(body["takenAfter"] as? String == "2026-02-28T00:00:00Z")
                precondition(body["takenBefore"] as? String == "2026-04-02T00:00:00Z")
                precondition(body["createdAfter"] == nil && body["order"] as? String == "desc")
            }
            func asset(_ id: String, _ extra: [String: Any] = [:]) -> [String: Any] {
                var value: [String: Any] = ["id": id, "originalFileName": id + ".jpg", "type": "IMAGE", "isFavorite": false,
                    "fileCreatedAt": "2026-02-28T23:59:00Z", "localDateTime": "2026-03-01T00:59:00Z",
                    "ownerId": "owner", "visibility": "timeline", "isTrashed": false, "createdAt": "2026-03-03T10:00:00Z"]
                value.merge(extra) { _, rhs in rhs }
                return value
            }
            var response: [String: Any] = ["items": [
                asset("start"), asset("other", ["ownerId": "other"]), asset("locked", ["visibility": "locked"]),
                asset("hidden", ["visibility": "hidden"]), asset("archive", ["visibility": "archive"]),
                asset("trashed", ["isTrashed": true]), asset("wrongMonth", ["localDateTime": "2026-02-28T23:59:00Z"]),
                asset("stacked", ["stack": ["id": "stack", "primaryAssetId": "start", "assetCount": 2]]),
                asset("added", ["isFavorite": true, "localDateTime": "2019-02-08T01:00:00Z"])]]
            if mode == "repeat" { response["nextPage"] = "1" }
            if mode == "normal" {
                if page == 1 { response["nextPage"] = "2" }
                else { response["items"] = [asset("start"), asset("end", ["localDateTime": "2026-03-31T10:00:00Z"])] }
            }
            let status = mode == "unauthorized" ? 401 : 200
            let http = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client!.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client!.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: ["assets": response]))
            client!.urlProtocolDidFinishLoading(self)
        }
    }

    static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Server.self]
        let url = URL(string: "https://gallery.invalid")!
        let client = ImmichClient(serverURL: url, apiURL: url.appendingPathComponent("api"),
                                  credential: .apiKey("test"), session: URLSession(configuration: config))
        defer { client.session.invalidateAndCancel() }
        func read(_ count: Int, _ query: TimelineQuery = TimelineQuery(withPartners: true)) async throws -> [String] {
            try await client.recoverLibraryMonth("2026-03-01", expected: count, owner: "owner", query: query).map(\.id)
        }
        let empty = try await read(0)
        let sensitive = try await read(1, TimelineQuery(visibility: "locked"))
        precondition(empty.isEmpty && sensitive.isEmpty && Server.pages.withLock { $0.isEmpty })
        let recovered = try await read(2)
        precondition(recovered == ["end", "start"] && Server.pages.withLock { $0 == [1, 2] })
        let incomplete = try await read(3)
        precondition(incomplete.isEmpty)
        Server.mode.withLock { $0 = "added" }
        let favorites = try await read(1, TimelineQuery(isFavorite: true, orderBy: "createdAt"))
        precondition(favorites == ["added"])
        Server.mode.withLock { $0 = "repeat" }
        let repeatPage = try await read(1)
        precondition(repeatPage.isEmpty)
        Server.mode.withLock { $0 = "unauthorized" }
        do { _ = try await read(1); preconditionFailure("Authentication failure was hidden") }
        catch ImmichError.unauthorized { }
        print("Library recovery checks passed")
    }
}
