import Foundation

extension LibraryIndexStore.Feed {
    static func timeline(_ options: GridArrangement, videos: Bool) -> Self {
        let oldest = options.order == .oldestFirst
        if videos { return oldest ? .videosOldest : .videos }
        if options.sortBy == .dateAdded { return oldest ? .addedOldest : .added }
        return oldest ? .photosOldest : .photos
    }

    var query: TimelineQuery {
        TimelineQuery(withPartners: true, order: ascending ? GridOrder.oldestFirst.rawValue : nil,
                      orderBy: byUpload ? GridSortBy.dateAdded.rawValue : nil)
    }

    var videoOrder: String { (ascending ? GridOrder.oldestFirst : .newestFirst).rawValue }
}

extension LibraryIndexStore.Selection {
    static func browsing(_ arrangement: GridArrangement, videos: Bool = false, favorites: Bool = false) -> Self? {
        var options = arrangement
        if options.searchesTimeline { options.sortBy = .dateTaken }
        let type: Bool? = videos || options.mediaType == .videos ? true : (options.mediaType == .photos ? false : nil)
        return .init(feed: .timeline(options, videos: videos), favorites: favorites || options.show == .favorites,
                     camera: options.show == .withCameraInfo, videos: type, missingLocation: options.hidesLocated)
    }
}

extension IndexedAsset {
    init?(_ item: AssetItem, owner: String, revision: String? = nil) {
        guard item.ownerId == owner, !owner.isEmpty, item.visibility == "timeline", !item.isTrashed,
              !item.id.isEmpty, item.ratio.isFinite, item.ratio > 0 else { return nil }
        self.init(id: item.id, owner: owner, video: item.isVideo, favorite: item.isFavorite, ratio: item.ratio,
                  projection: item.projection.rawValue, taken: item.date, added: item.addedDate, duration: item.durationMS,
                  liveVideo: item.livePhotoVideoID, stackCount: item.stackCount, thumbhash: item.thumbhash, serverRevision: revision,
                  latitude: item.latitude, longitude: item.longitude, city: item.city, country: item.country)
    }
}

/// One set of live reads per signed-in account. Windows never share selection or grid state.
@MainActor final class LibraryIndex {
    struct Month: Sendable {
        let count: Int
        let items: [AssetItem]
        let unit: LibraryIndexStore.Unit

        @concurrent static func validatedItems(_ columns: TimeBucketAssets) async throws -> [AssetItem] {
            let count = columns.id.count
            guard [columns.isImage.count, columns.isFavorite.count, columns.isTrashed.count, columns.thumbhash.count,
                   columns.ratio.count, columns.duration.count, columns.fileCreatedAt.count, columns.livePhotoVideoId.count]
                .allSatisfy({ $0 == count }), Set(columns.id).count == count, !columns.id.contains("") else {
                throw URLError(.cannotParseResponse)
            }
            return AssetItem.from(columns).filter { $0.visibility != "hidden" }
        }

        @concurrent static func decode(_ columns: TimeBucketAssets, key: String, owner: String) async throws -> Month {
            let count = columns.id.count
            let items = try await validatedItems(columns).filter { !$0.isTrashed && $0.visibility != "archive" }
            let rows = items.compactMap { IndexedAsset($0, owner: owner) }
            let complete = rows.count == count && columns.ownerId?.count == count && columns.visibility?.count == count
            return Month(count: count, items: items, unit: .init(key: key, rows: complete ? rows : nil))
        }
    }

    private let client: ImmichClient
    let owner: String
    let store: LibraryIndexStore
    let background: LibraryIndexSync
    private(set) var lease = IndexLease()
    private(set) var detailLease = IndexLease()

    func clearCachedDetails() async throws {
        detailLease.cancel()
        defer { if lease.valid { detailLease = IndexLease() } }
        try await store.clearMetadata()
        try await background.detailsCleared()
    }
    private var pendingMutations = 0
    private var retired = false
    private typealias Feed = LibraryIndexStore.Feed
    private struct MonthKey: Hashable {
        let feed: Feed
        let bucket: String
    }
    private var directories: [Feed: Task<[TimeBucket], Error>] = [:]
    private var months: [MonthKey: Task<Month, Error>] = [:]
    private var videos: [Feed: Task<SearchResponse.Assets, Error>] = [:]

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
        detailLease.cancel()
        for task in directories.values { task.cancel() }
        directories.removeAll()
        for task in months.values { task.cancel() }
        months.removeAll()
        for task in videos.values { task.cancel() }
        videos.removeAll()
    }

    func invalidate() {
        cancel()
        renewLeaseIfReady()
    }

    private func renewLeaseIfReady() {
        guard !retired, pendingMutations == 0 else { return }
        lease = IndexLease()
        detailLease = IndexLease()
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

    private func summaries(_ feed: Feed) async throws -> [TimeBucket] {
        if let task = directories[feed] { return try await task.value }
        let task = Task { [client] in
            let buckets = try await client.timeBuckets(feed.query)
            guard Set(buckets.map(\.timeBucket)).count == buckets.count,
                  buckets.allSatisfy({ !$0.timeBucket.isEmpty && $0.count >= 0 }) else { throw URLError(.cannotParseResponse) }
            return buckets
        }
        directories[feed] = task
        defer { if directories[feed] == task { directories[feed] = nil } }
        return try await task.value
    }

    private func month(_ key: String, feed: Feed) async throws -> Month {
        let request = MonthKey(feed: feed, bucket: key)
        if let task = months[request] { return try await task.value }
        let task = Task { [client, owner] in
            let columns = try await client.timeBucket(key, feed.query)
            return try await Month.decode(columns, key: key, owner: owner)
        }
        months[request] = task
        defer { if months[request] == task { months[request] = nil } }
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
    func refresh(_ feed: LibraryIndexStore.Feed, visible: Set<String>, lease: IndexLease, retry: Bool = true) async throws -> Refresh {
        let buckets = try await summaries(feed)
        LaunchTrace.mark("month-directory")
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        let opening = Set(buckets.prefix(2).map(\.timeBucket))
        let requested = buckets.filter { opening.contains($0.timeBucket) || visible.contains($0.timeBucket) }
        var values: [String: Month] = [:]
        var seen = Set<String>()
        var complete = true
        for pair in stride(from: 0, to: requested.count, by: 2) {
            let first = requested[pair]
            let second = pair + 1 < requested.count ? requested[pair + 1] : nil
            async let concurrent = fetchIfPresent(second, feed: feed)
            let primary = try await month(first.timeBucket, feed: feed)
            let results = try await [primary, concurrent].compactMap { $0 }
            guard lease.valid, !Task.isCancelled else { throw CancellationError() }
            for (bucket, result) in zip(requested[pair...], results) {
                let unique = result.items.filter { seen.insert($0.id).inserted }
                if result.count != bucket.count || unique.count != result.items.count {
                    if retry { return try await refresh(feed, visible: visible, lease: lease, retry: false) }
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

    private func fetchIfPresent(_ bucket: TimeBucket?, feed: Feed) async throws -> Month? {
        guard let bucket else { return nil }
        return try await month(bucket.timeBucket, feed: feed)
    }

    func visitedMonth(_ key: String, feed: LibraryIndexStore.Feed, expected: Int, lease: IndexLease) async throws -> Month {
        let value = try await month(key, feed: feed)
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        if value.count == expected { return value }
        let updated = try await summaries(feed).first { $0.timeBucket == key }
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        let retry = try await month(key, feed: feed)
        guard updated?.count == retry.count else {
            return Month(count: retry.count, items: retry.items, unit: .init(key: key, rows: nil))
        }
        return retry
    }

    func videoPage(_ feed: LibraryIndexStore.Feed) async throws -> SearchResponse.Assets {
        if let task = videos[feed] { return try await task.value }
        let task = Task { [client] in
            try await client.metadataSearch(type: .video, visibility: "timeline", order: feed.videoOrder, page: .init(page: 1))
        }
        videos[feed] = task
        defer { if videos[feed] == task { videos[feed] = nil } }
        return try await task.value
    }

    func retainDetails(_ items: [AssetResponse], excluding hidden: Set<String>, versions: [String: String]? = nil,
                       lease: IndexLease) async throws {
        var details: [String: IndexedDetail] = [:]
        for item in items where !hidden.contains(item.id) {
            if let detail = IndexedDetail(item, owner: owner) { details[item.id] = detail }
        }
        try await store.saveDetails(details, versions: versions, lease: lease)
    }

    func saveVideos(_ items: [AssetResponse], feed: LibraryIndexStore.Feed, hidden: Set<String>, started: ContinuousClock.Instant, lease: IndexLease) async {
        let rows = items.compactMap { IndexedAsset(AssetItem($0), owner: owner, revision: $0.updatedAt) }
        let complete = rows.count == items.count && Set(rows.map(\.id)).count == items.count &&
            items.allSatisfy { $0.type == .video && !hidden.contains($0.id) }
        let unit = LibraryIndexStore.Unit(key: "first", rows: complete ? rows : nil)
        try? await store.publish(feed, units: [unit], started: started, lease: lease)
    }
}

/// Only the private album directory is restored. Sharing roles and edit access always come from Immich.
struct IndexedAlbum: Codable, Sendable {
    let id: String
    let title: String
    let count: Int
    let cover: String?
    let modified: String?
    let start: String?
    let end: String?
    let created: String?

    init?(_ source: Album, owner: String) {
        guard !source.shared, (source.albumOwner?.id ?? source.ownerId) == owner else { return nil }
        id = source.id
        title = source.albumName
        count = source.assetCount
        cover = source.albumThumbnailAssetId
        modified = source.lastModifiedAssetTimestamp
        start = source.startDate
        end = source.endDate
        created = source.createdAt
    }

    var album: Album {
        Album(id: id, albumName: title, albumThumbnailAssetId: cover, assetCount: count, shared: false,
              startDate: start, endDate: end, lastModifiedAssetTimestamp: modified, createdAt: created)
    }
}

/// Presentation data only. Never supply this snapshot to an editor, permission check or bulk operation.
struct IndexedDetail: Codable, Sendable {
    let row: IndexedAsset
    let name: String
    let mime: String?
    let created: String
    let local: String
    let width: Int?
    let height: Int?
    let exif: Exif?

    init?(_ source: AssetResponse, owner: String) {
        guard let row = IndexedAsset(AssetItem(source), owner: owner, revision: source.updatedAt) else { return nil }
        self.row = row
        name = source.originalFileName
        mime = source.originalMimeType
        created = source.fileCreatedAt
        local = source.localDateTime
        width = source.width
        height = source.height
        exif = source.exifInfo
    }

    var asset: AssetResponse {
        AssetResponse(id: row.id, ownerId: row.owner, type: row.video ? .video : .image, originalFileName: name,
                      originalMimeType: mime, fileCreatedAt: created, localDateTime: local, updatedAt: row.serverRevision,
                      isFavorite: row.favorite, isTrashed: false, visibility: "timeline", thumbhash: row.thumbhash,
                      livePhotoVideoId: row.liveVideo, width: width, height: height, exifInfo: exif)
    }
}

extension LibraryIndex: PhotonResultCache {
    func read<T: Decodable & Sendable>(_ type: T.Type, _ kind: LibraryIndexStore.Record, key: String = "") async -> T? {
        let ticket = kind == .detail || kind == .place ? detailLease : lease
        let value = try? await store.cached(type, kind: kind, key: key, lease: ticket)
        guard ticket.valid, !Task.isCancelled else { return nil }
        return value
    }

    func write<T: Encodable & Sendable>(_ value: T, _ kind: LibraryIndexStore.Record, key: String = "", lease ticket: IndexLease) async {
        try? await store.save(value, kind: kind, key: key, lease: ticket)
    }

    func place(for key: String) async -> PlaceLocation? {
        await read(PlaceLocation.self, .place, key: key)
    }

    func remember(_ location: PlaceLocation, for key: String) async throws {
        try await store.save(location, kind: .place, key: key, lease: detailLease)
    }

    func localLocations(favorites: Bool = false) async -> [LibraryIndexStore.Location] {
        let ticket = lease
        guard let rows = try? await store.locations(favorites: favorites, lease: ticket),
              ticket.valid, !Task.isCancelled else { return [] }
        return rows
    }
}

extension IndexedCollection {
    static func revision(_ album: Album) -> String {
        [album.updatedAt ?? "", album.lastModifiedAssetTimestamp ?? "", String(album.assetCount)].joined(separator: "|")
    }
}

struct IndexedMemory: Codable, Sendable {
    let id: String
    let type: String
    let year: Int
    let timestamp: String?
    let saved: Bool?
    let ids: [String]

    init?(_ memory: ExploreMemory, owner: String, hidden: Set<String>) {
        let visible = memory.assets.filter {
            $0.ownerId == owner && $0.visibility == "timeline" && !$0.isTrashed && !hidden.contains($0.id)
        }
        guard !visible.isEmpty else { return nil }
        id = memory.id
        type = memory.type
        year = memory.data.year
        timestamp = memory.memoryAt
        saved = memory.isSaved
        ids = visible.map(\.id)
    }
}

@MainActor protocol LibraryCatalogReader {
    var store: LibraryIndexStore { get }
    var lease: IndexLease { get }
    func read<T: Decodable & Sendable>(_ type: T.Type, _ kind: LibraryIndexStore.Record, key: String) async -> T?
}

extension LibraryIndex: LibraryCatalogReader {}

extension LibraryCatalogReader {
    func memoryPreviews(saved: Bool, hidden: Set<String>, limit: Int? = nil, day: String? = nil) async -> [ExploreMemory] {
        let ticket = lease
        let complete = await read([IndexedMemory].self, .memories, key: "complete")
        var cards: [IndexedMemory]
        if let complete, !saved || complete.contains(where: { $0.saved != nil }) {
            cards = saved ? complete.filter { $0.saved == true } : complete
        } else {
            cards = await read([IndexedMemory].self, .memories, key: saved ? "saved" : "all") ?? []
        }
        if let day {
            cards = cards.filter { $0.type == "on_this_day" && ($0.timestamp == nil || $0.timestamp?.prefix(10).suffix(5) == day.suffix(5)) }
        }
        if let limit { cards = Array(cards.prefix(limit)) }
        guard ticket.valid, !Task.isCancelled,
              let rows = try? await store.members(Array(Set(cards.flatMap(\.ids))), lease: ticket),
              ticket.valid, !Task.isCancelled else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        return cards.compactMap { card in
            let assets = card.ids.compactMap { id -> AssetResponse? in
                guard !hidden.contains(id), let row = byID[id] else { return nil }
                let date = row.taken?.ISO8601Format() ?? ""
                return AssetResponse(id: row.id, ownerId: row.owner, type: row.video ? .video : .image,
                                     originalFileName: "", fileCreatedAt: date, localDateTime: date,
                                     isFavorite: row.favorite, isTrashed: false, visibility: "timeline",
                                     thumbhash: row.thumbhash, livePhotoVideoId: row.liveVideo)
            }
            guard !assets.isEmpty else { return nil }
            return ExploreMemory(id: card.id, type: card.type, data: .init(year: card.year),
                                 assets: assets, memoryAt: card.timestamp, isSaved: card.saved)
        }
    }
}
