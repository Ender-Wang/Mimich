import Foundation

/// One system search. The server page size must stay fixed for offset-based Immich servers, even when
/// File Provider changes its limit. Keep the unconsumed part of one page only for this enumerator.
struct ProviderSearch: Sendable {
    private static let maximumPages = 10
    private let query: String
    private let size: Int
    private var smart: Bool?
    private var page = 1
    private var cursor: String?
    private var cursors = Set<String>()
    private var seen = Set<String>()
    private var pending: ArraySlice<ProviderItem> = []
    private var more = true
    var hasMore: Bool { more || !pending.isEmpty }

    init?(query: String, desired: Int) {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        self.query = text
        size = desired > 0 ? min(desired, 50) : 50
    }

    mutating func take(_ limit: Int) -> [ProviderItem] {
        let count = min(max(0, limit), pending.count)
        defer { pending = pending.dropFirst(count) }
        return Array(pending.prefix(count))
    }

    /// The caller checks the domain's current consent and proxy route again at every suspension point.
    mutating func loadIfNeeded(from remote: ImmichProviderRemote,
                               check: @escaping @Sendable () throws -> Void) async throws {
        try check()
        guard pending.isEmpty, more else { return }
        let modern = try await remote.serverVersion().major >= 4
        try check()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = ["User-Agent": ImmichClient.userAgent]
        configuration.protocolClasses = remote.client.session.configuration.protocolClasses
        let client = remote.client.isolatedClient(configuration)
        defer { client.invalidateSession() }

        if smart == nil {
            smart = try await client.serverFeatures().smartSearch
            try check()
        }
        let response: Response
        do {
            response = try await request(client, modern: modern, check: check)
        } catch SearchUnavailable.smart {
            guard page == 1 else { throw ProviderFailure.serverUnreachable }
            // The endpoint may be missing, or Smart Search may have been switched off since preflight.
            smart = false
            response = try await request(client, modern: modern, check: check)
        }
        try check()
        let assets = response.assets
        guard assets.items.count <= size else { throw ProviderFailure.pageExpired }
        var items: [ProviderItem] = []
        for dto in assets.items {
            guard dto.ownerId == remote.userID, dto.visibility == "timeline", dto.isArchived != true,
                  dto.isTrashed == false, dto.type == "IMAGE" || dto.type == "VIDEO",
                  ProviderNode.isServerID(dto.id), let date = dto.localDateTime,
                  let month = ProviderNode(identifier: "month:" + date.prefix(7)), case .month = month,
                  seen.insert(dto.id.lowercased()).inserted else { continue }
            items.append(ProviderRendering.asset(dto.asset, in: month, options: ProviderOptions(allowChanges: false),
                                                 album: nil, userID: remote.userID))
        }
        pending = items[...]
        more = false
        guard page < Self.maximumPages else { return }
        if modern, let next = assets.nextCursor, !next.isEmpty, next.utf8.count <= 4096, cursors.insert(next).inserted {
            cursor = next
            more = true
        } else if !modern, assets.nextPage == String(page + 1) {
            more = true
        }
        page += 1
    }

    private struct Body: Encodable {
        struct Filter: Encodable {
            let visibility = ["eq": "timeline"]
            var originalFileName: [String: String]?
        }
        let size: Int
        var query: String?
        var filter: Filter?
        var cursor: String?
        var page: Int?
        var visibility: String?
        var originalFileName: String?
    }

    private struct Response: Decodable {
        struct Assets: Decodable {
            let items: [AssetDTO]
            var nextCursor: String?
            var nextPage: String?
        }
        let assets: Assets
    }

    private enum SearchUnavailable: Error { case smart }

    private func request(_ client: ImmichClient, modern: Bool, check: @escaping @Sendable () throws -> Void) async throws -> Response {
        let context = smart == true
        var body = Body(size: size, query: context ? query : nil)
        if modern {
            // Immich 4 adds smart cursors. Structured filters and legacy flat fields are mutually exclusive.
            body.filter = Body.Filter(originalFileName: context ? nil : ["like": query])
            body.cursor = cursor
        } else {
            body.page = page
            body.visibility = "timeline"
            body.originalFileName = context ? nil : query
        }
        var request = try client.request(context ? "search/smart" : "search/metadata", method: "POST", body: body)
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let (data, response) = try await client.withSession { [request] session in
            try check()
            return try await session.data(for: request, delegate: NoSearchRedirects())
        }
        try check()
        guard let http = response as? HTTPURLResponse else { throw ProviderFailure.serverUnreachable }
        switch http.statusCode {
        case 200: return try JSONDecoder().decode(Response.self, from: data)
        case 401: throw ProviderFailure.notAuthenticated
        case 404 where context: throw SearchUnavailable.smart
        case 400 where context:
            struct Failure: Decodable { let message: String }
            if (try? JSONDecoder().decode(Failure.self, from: data))?.message == "Smart search is not enabled" {
                throw SearchUnavailable.smart
            }
            throw ProviderFailure.serverUnreachable
        default: throw ProviderFailure.serverUnreachable // Never forward a server message that may echo the query.
        }
    }
}

/// A redirect must never forward the POST body to another server, even on a direct connection.
private final class NoSearchRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
