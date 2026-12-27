import Foundation

extension ImmichClient {
    /// Immich 3.2 supports an OR of ID filters on metadata search.
    func indexedDetails(ids: [String]) async throws -> [AssetResponse] {
        struct Filter: Encodable {
            let visibility = ["eq": "timeline"]
            let trashedAt: [String: String?] = ["eq": nil]
            let or: [[String: [String: String]]]
        }
        struct Body: Encodable {
            let filter: Filter
            let size: Int
            let withExif = true
            let withStacked = true
        }
        guard !ids.isEmpty else { return [] }
        let filter = Filter(or: ids.map { ["id": ["eq": $0]] })
        let result: SearchResponse = try await send("POST", "search/metadata", body: Body(filter: filter, size: ids.count))
        return result.assets.items
    }

    func searchRecentCameraAssets(page: SearchPage, type: AssetType? = nil, order: String = "desc", created: Range<Date>? = nil,
                                  serverVersion: ServerVersion?) async throws -> SearchResponse.Assets {
        struct Filter: Encodable {
            let type: [String: String]?
            let createdAt: [String: String]?
            let visibility = ["eq": "timeline"]
            let or = [["make": ["ne": ""]], ["model": ["ne": ""]]]
            let trashedAt: [String: String?] = ["eq": nil]
        }
        struct Body: Encodable {
            let filter: Filter
            let cursor: String?
            let orderBy: [String: String]
            let size = 250
            let withExif = true
            let withStacked = true
        }

        let supportsFilter = serverVersion.map { $0.major > 3 || ($0.major == 3 && $0.minor >= 2) } ?? false
        var current = page
        var visited = Set<SearchPage>()
        while true {
            try Task.checkCancellation()
            let result: SearchResponse.Assets
            if current.cursor != nil || (supportsFilter && (current.page ?? 1) == 1) {
                let range = created.map { ["gte": $0.lowerBound.ISO8601Format(), "lt": $0.upperBound.ISO8601Format()] }
                let filter = Filter(type: type.map { ["eq": $0.rawValue] }, createdAt: range)
                let body = Body(filter: filter, cursor: current.cursor, orderBy: ["field": "localDateTime", "direction": order])
                let response: SearchResponse = try await send("POST", "search/metadata", body: body)
                result = response.assets
            } else {
                result = try await metadataSearch(type: type, visibility: "timeline", order: order,
                                                  withExif: true, created: created, page: current)
            }
            try Task.checkCancellation()
            let matches = result.items.filter { asset in
                let hasCameraMetadata = [asset.exifInfo?.make, asset.exifInfo?.model].contains {
                    $0?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                }
                return hasCameraMetadata && !asset.isTrashed && (asset.visibility == nil || asset.visibility == "timeline")
            }
            guard let next = result.followingPage else { return .init(items: matches) }
            guard next != current, visited.insert(current).inserted else { throw ImmichError.http(502, String(localized: "Invalid search pagination")) }
            if !matches.isEmpty { return .init(items: matches, nextPage: result.nextPage, nextCursor: result.nextCursor) }
            current = next
        }
    }

    func searchPeople(named name: String) async throws -> [Person] {
        try await get("search/person", query: ["name": name, "withHidden": "false"])
    }

    func advancedSearch(_ query: SearchQuery, smartEnabled: Bool, page: SearchPage, progress: (@MainActor @Sendable (Int) -> Void)? = nil) async throws -> SearchResponse.Assets {
        if query.mode == .fullPath {
            let response: SearchResponse = try await send("POST", "search/metadata", body: PathSearchRequest(query, page: page))
            return response.assets
        }
        let smart = query.mode == .context && smartEnabled && !query.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let dateSort = smart && query.sort != .automatic
        let body = AdvancedSearchRequest(query, smart: smart, page: dateSort ? .init(page: 1) : page)
        let response: SearchResponse
        do {
            response = try await send("POST", smart ? "search/smart" : "search/metadata", body: body)
        } catch ImmichError.http(404, _) where smart {
            let response: SearchResponse = try await send("POST", "search/metadata", body: AdvancedSearchRequest(query, smart: false, page: page))
            return response.assets
        }
        guard smart, query.sort != .automatic else { return response.assets }
        // Keep the server’s most relevant matches before sorting by date,
        // so weak matches from later pages cannot displace them.
        let limit = AdvancedSearchRequest.smartDateResultLimit
        var seen: Set<String> = []
        var items = Array(response.assets.items.filter { seen.insert($0.id).inserted }.prefix(limit))
        var current = 1
        await progress?(items.count)
        var next = response.assets.nextPage
        while items.count < limit, let token = next {
            guard let number = Int(token), number > current else {
                throw ImmichError.http(502, String(localized: "Invalid search pagination"))
            }
            current = number
            try Task.checkCancellation()
            let response: SearchResponse = try await send("POST", "search/smart", body: AdvancedSearchRequest(query, smart: true, page: .init(page: number)))
            items.append(contentsOf: response.assets.items.filter { seen.insert($0.id).inserted }.prefix(limit - items.count))
            await progress?(items.count)
            next = response.assets.nextPage
        }
        try Task.checkCancellation()
        return Self.sortSearchAssets(items, order: query.sort)
    }

    static func sortSearchAssets(_ items: [AssetResponse], order: SearchSort) -> SearchResponse.Assets {
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let plain = Date.ISO8601FormatStyle()
        let dated = items.map { asset in
            (asset: asset, date: (try? fractional.parse(asset.fileCreatedAt)) ?? (try? plain.parse(asset.fileCreatedAt)))
        }
        let sorted = dated.sorted { lhs, rhs in
            switch (lhs.date, rhs.date) {
            case let (left?, right?) where left != right:
                return order == .oldest ? left < right : left > right
            case (_?, nil): return true
            case (nil, _?): return false
            default: return lhs.asset.id < rhs.asset.id
            }
        }
        return .init(items: sorted.map(\.asset))
    }

    func searchSuggestions(_ type: String, filters: SearchQuery) async throws -> [String] {
        try await get("search/suggestions", query: Self.searchSuggestionParameters(type, filters: filters))
    }

    static func searchSuggestionParameters(_ type: String, filters: SearchQuery) -> [String: String?] {
        func value(_ text: String) -> String? { text.isEmpty ? nil : text }
        return [
            "type": type,
            "country": type == "state" || type == "city" ? value(filters.country) : nil,
            "state": type == "city" ? value(filters.state) : nil,
            "make": type == "camera-model" || type == "camera-lens-model" ? value(filters.make) : nil,
            "model": type == "camera-lens-model" ? value(filters.model) : nil,
        ]
    }
    func searchPreferences() async throws -> SearchPreferences { try await get("users/me/preferences") }
    func searchExplore() async throws -> [SearchExploreGroup] { try await get("search/explore") }
}

extension SearchResponse.Assets {
    var followingPage: ImmichClient.SearchPage? {
        if let nextCursor { return .init(cursor: nextCursor) }
        return nextPage.flatMap(Int.init).map { .init(page: $0) }
    }
}
