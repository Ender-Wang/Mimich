import Foundation

extension IndexedAsset {
    init?(_ item: AssetItem, owner: String, revision: String? = nil) {
        guard item.ownerId == owner, !owner.isEmpty, item.visibility == "timeline", !item.isTrashed,
              !item.id.isEmpty, item.ratio.isFinite, item.ratio > 0 else { return nil }
        self.init(id: item.id, owner: owner, video: item.isVideo, favorite: item.isFavorite, ratio: item.ratio,
                  projection: item.projection.rawValue, taken: item.date, added: item.addedDate, duration: item.durationMS,
                  liveVideo: item.livePhotoVideoID, stackCount: item.stackCount, thumbhash: item.thumbhash, serverRevision: revision)
    }
}

/// One set of live reads per signed-in account. Windows never share selection or grid state.
@MainActor final class LibraryIndex {
    struct Month: Sendable {
        let count: Int
        let items: [AssetItem]
        let unit: LibraryIndexStore.Unit

        @concurrent static func decode(_ columns: TimeBucketAssets, key: String, owner: String) async throws -> Month {
            let count = columns.id.count
            guard [columns.isImage.count, columns.isFavorite.count, columns.isTrashed.count, columns.thumbhash.count,
                   columns.ratio.count, columns.duration.count, columns.fileCreatedAt.count, columns.livePhotoVideoId.count]
                .allSatisfy({ $0 == count }), Set(columns.id).count == count, !columns.id.contains("") else {
                throw URLError(.cannotParseResponse)
            }
            let items = AssetItem.from(columns).filter { !$0.isTrashed && $0.visibility != "hidden" && $0.visibility != "archive" }
            let rows = items.compactMap { IndexedAsset($0, owner: owner) }
            let complete = rows.count == count && columns.ownerId?.count == count && columns.visibility?.count == count
            return Month(count: count, items: items, unit: .init(key: key, rows: complete ? rows : nil))
        }
    }

    private let client: ImmichClient
    private let owner: String
    let store: LibraryIndexStore
    let background: LibraryIndexSync
    private(set) var lease = IndexLease()
    private var pendingMutations = 0
    private var retired = false
    private var directory: Task<[TimeBucket], Error>?
    private var months: [String: Task<Month, Error>] = [:]
    private var videos: Task<SearchResponse.Assets, Error>?
    private let query = TimelineQuery(withPartners: true)

    init(store: LibraryIndexStore, client: ImmichClient, owner: String) {
        self.store = store
        self.client = client
        self.owner = owner
        background = LibraryIndexSync(store: store, owner: owner, client: client)
    }

    func stop() {
        retired = true
        cancel()
    }

    private func cancel() {
        background.suspend()
        lease.cancel()
        directory?.cancel()
        directory = nil
        for task in months.values { task.cancel() }
        months.removeAll()
        videos?.cancel()
        videos = nil
    }

    func invalidate() {
        cancel()
        renewLeaseIfReady()
    }

    private func renewLeaseIfReady() {
        guard !retired, pendingMutations == 0 else { return }
        lease = IndexLease()
        background.restart(lease)
    }

    func beforeMutation(_ ids: Set<String>?) async throws {
        pendingMutations += 1
        cancel()
        do {
            try await store.invalidate(ids)
            guard !retired else { throw CancellationError() }
        } catch {
            afterMutation()
            throw error
        }
    }

    func afterMutation() {
        pendingMutations -= 1
        renewLeaseIfReady()
    }

    private func summaries() async throws -> [TimeBucket] {
        if let directory { return try await directory.value }
        let task = Task { [client, query] in
            let buckets = try await client.timeBuckets(query)
            guard Set(buckets.map(\.timeBucket)).count == buckets.count,
                  buckets.allSatisfy({ !$0.timeBucket.isEmpty && $0.count >= 0 }) else { throw URLError(.cannotParseResponse) }
            return buckets
        }
        directory = task
        defer { if directory == task { directory = nil } }
        return try await task.value
    }

    private func month(_ key: String) async throws -> Month {
        if let task = months[key] { return try await task.value }
        let task = Task { [client, query, owner] in
            let columns = try await client.timeBucket(key, query)
            return try await Month.decode(columns, key: key, owner: owner)
        }
        months[key] = task
        defer { if months[key] == task { months[key] = nil } }
        return try await task.value
    }

    struct Refresh {
        let buckets: [TimeBucket]
        let months: [String: Month]
        let complete: Bool

        func units(excluding hidden: Set<String>) -> [LibraryIndexStore.Unit] {
            months.values.map { month in
                if month.items.contains(where: { hidden.contains($0.id) }) {
                    return .init(key: month.unit.key, rows: nil)
                }
                return month.unit
            }
        }
    }

    /// A count mismatch can be an upload racing the directory request. Retry once against a new directory.
    func refresh(visible: Set<String>, lease: IndexLease, retry: Bool = true) async throws -> Refresh {
        let buckets = try await summaries()
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        let opening = Set(buckets.prefix(2).map(\.timeBucket))
        let requested = buckets.filter { opening.contains($0.timeBucket) || visible.contains($0.timeBucket) }
        var values: [String: Month] = [:]
        var seen = Set<String>()
        var complete = true
        for pair in stride(from: 0, to: requested.count, by: 2) {
            let first = requested[pair]
            let second = pair + 1 < requested.count ? requested[pair + 1] : nil
            async let concurrent = fetchIfPresent(second)
            let primary = try await month(first.timeBucket)
            let results = try await [primary, concurrent].compactMap { $0 }
            guard lease.valid, !Task.isCancelled else { throw CancellationError() }
            for (bucket, result) in zip(requested[pair...], results) {
                let unique = result.items.filter { seen.insert($0.id).inserted }
                if result.count != bucket.count || unique.count != result.items.count {
                    if retry { return try await refresh(visible: visible, lease: lease, retry: false) }
                    // Only the live response can confirm visibility. Never retire other months on a partial refresh.
                    complete = false
                    values[bucket.timeBucket] = Month(count: result.count, items: unique, unit: .init(key: bucket.timeBucket, rows: nil))
                } else {
                    values[bucket.timeBucket] = result
                }
            }
        }
        return Refresh(buckets: buckets, months: values, complete: complete)
    }

    private func fetchIfPresent(_ bucket: TimeBucket?) async throws -> Month? {
        guard let bucket else { return nil }
        return try await month(bucket.timeBucket)
    }

    func visitedMonth(_ key: String, expected: Int, lease: IndexLease) async throws -> Month {
        let value = try await month(key)
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        if value.count == expected { return value }
        let updated = try await summaries().first { $0.timeBucket == key }
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        let retry = try await month(key)
        guard updated?.count == retry.count else {
            return Month(count: retry.count, items: retry.items, unit: .init(key: key, rows: nil))
        }
        return retry
    }

    func videoPage() async throws -> SearchResponse.Assets {
        if let videos { return try await videos.value }
        let task = Task { [client] in
            try await client.metadataSearch(type: .video, visibility: "timeline", page: .init(page: 1))
        }
        videos = task
        defer { if videos == task { videos = nil } }
        return try await task.value
    }

    func saveVideos(_ items: [AssetResponse], hidden: Set<String>, started: ContinuousClock.Instant, lease: IndexLease) async {
        let rows = items.compactMap { IndexedAsset(AssetItem($0), owner: owner, revision: $0.updatedAt) }
        let complete = rows.count == items.count && Set(rows.map(\.id)).count == items.count &&
            items.allSatisfy { $0.type == .video && !hidden.contains($0.id) }
        let unit = LibraryIndexStore.Unit(key: "first", rows: complete ? rows : nil)
        try? await store.publish(.videos, units: [unit], started: started, lease: lease)
    }
}
