import Foundation

extension ImmichClient {
    /// Immich counts assets before joining asset_exif. If a positive Library month returns no rows,
    /// search that month without the join. Search cannot reproduce partner access, so accept only
    /// a complete match for the signed-in owner. Otherwise the grid offers Retry.
    func recoverLibraryMonth(_ bucket: String, expected: Int, owner: String, query: TimelineQuery) async throws -> [AssetResponse] {
        guard expected > 0, !owner.isEmpty, query.visibility == "timeline",
              query.albumId == nil, query.userId == nil, query.personId == nil, query.tagId == nil,
              query.bbox == nil, query.isTrashed == nil, query.withCoordinates == nil else { return [] }
        let month = bucket.prefix(7)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard month.count == 7, let start = try? Date(String(month) + "-01T00:00:00Z", strategy: .iso8601),
              let end = calendar.date(byAdding: .month, value: 1, to: start) else { return [] }

        // A taken date is searched in UTC, but grouped by the photo's local clock.
        let added = query.orderBy == "createdAt"
        let margin: TimeInterval = added ? 0 : 86_400
        let after = start.addingTimeInterval(-margin).ISO8601Format()
        let before = end.addingTimeInterval(margin).ISO8601Format()
        struct Request: Encodable {
            let visibility = "timeline"
            let withExif = false
            let withStacked = true
            let size = 500
            let isFavorite: Bool?
            let takenAfter, takenBefore, createdAfter, createdBefore: String?
            let order: String
            var page = 1
        }
        var body = Request(isFavorite: query.isFavorite, takenAfter: added ? nil : after, takenBefore: added ? nil : before,
                           createdAfter: added ? after : nil, createdBefore: added ? before : nil, order: query.order ?? "desc")
        var items: [AssetResponse] = []
        var ids = Set<String>()
        // Bound work even if a server ignores the dates or repeats a page. An incomplete result
        // must never silently replace the advertised month.
        while body.page <= expected / body.size + 4 {
            try Task.checkCancellation()
            let response: SearchResponse = try await send("POST", "search/metadata", body: body)
            try Task.checkCancellation()
            let page = response.assets
            for asset in page.items {
                guard asset.ownerId == owner, asset.visibility == "timeline", !asset.isTrashed,
                      query.isFavorite.map({ $0 == asset.isFavorite }) ?? true,
                      asset.stack.map({ $0.primaryAssetId == asset.id }) ?? true,
                      (added ? asset.createdAt : asset.localDateTime)?.prefix(7) == month,
                      ids.insert(asset.id).inserted else { continue }
                items.append(asset)
            }
            guard let next = page.nextPage else {
                guard page.nextCursor == nil, items.count == expected else { return [] }
                return items.sorted { lhs, rhs in
                    let a = added ? (lhs.createdAt ?? "") : String(lhs.localDateTime.prefix(10)) + lhs.fileCreatedAt
                    let b = added ? (rhs.createdAt ?? "") : String(rhs.localDateTime.prefix(10)) + rhs.fileCreatedAt
                    if a == b { return lhs.originalFileName < rhs.originalFileName }
                    return body.order == "asc" ? a < b : a > b
                }
            }
            guard !page.items.isEmpty, Int(next) == body.page + 1 else { return [] }
            body.page += 1
        }
        return []
    }
}
