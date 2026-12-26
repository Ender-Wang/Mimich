import Foundation

extension IndexedCollection.Child {
    var card: LibraryCard {
        switch self {
        case .person: .people
        case .tag: .tags
        case .folder: .folders
        }
    }
}

extension GridSource {
    var membershipChild: IndexedCollection.Child? {
        switch self {
        case .person(let id): .person(id)
        case .explore(.tag(let id)): .tag(id)
        case .explore(.folder(let path)): .folder(path)
        default: nil
        }
    }
}

/// A card describes the same collection in Library, Search, the grid and the sync pass.
enum LibraryCard: String, CaseIterable, Sendable {
    case favorites, recentlyTaken, recentlyAdded, places, albums, people, tags, folders, memories
    case archive, trash, partners, sharedLinks

    var title: LocalizedStringResource {
        switch self {
        case .favorites: "Favorites"
        case .recentlyTaken: "Recently Taken"
        case .recentlyAdded: "Recently Added"
        case .places: "Places"
        case .albums: "Albums"
        case .people: "People"
        case .tags: "Tags"
        case .folders: "Folders"
        case .memories: "Memories"
        case .archive: "Archive"
        case .trash: "Trash"
        case .partners: "Partner Sharing"
        case .sharedLinks: "Public Links"
        }
    }

    @MainActor static func enabled(in services: AccountServices) -> [Self] {
        allCases.filter { card in
            switch card {
            case .recentlyAdded: GridArrangement.supportsDateAdded(services.version)
            case .people: services.features.facialRecognition
            case .tags: services.exploreTagsEnabled
            case .folders: services.explorePreferences?.folders?.enabled == true
            case .memories: services.explorePreferences?.memories?.enabled == true
            case .trash: services.features.trash
            case .partners: services.sharing.partnersAvailable
            case .sharedLinks: services.sharing.linksAvailable
            default: true
            }
        }
    }

    init?(source: GridSource) {
        switch source {
        case .favorites: self = .favorites
        case .recentlyTaken: self = .recentlyTaken
        case .recentlyAdded: self = .recentlyAdded
        case .archive: self = .archive
        case .trash: self = .trash
        default: return nil
        }
    }

    func selection(_ options: GridArrangement) -> LibraryIndexStore.Selection? {
        var options = options
        switch self {
        case .recentlyTaken:
            options.show = .withCameraInfo
            options.sortBy = .dateTaken
        case .recentlyAdded: options.sortBy = .dateAdded
        case .favorites: options.show = .favorites
        default: return nil
        }
        return .browsing(options)
    }

    var restrictedQuery: TimelineQuery? {
        switch self {
        case .archive: GridSource.archive.timelineQuery
        case .trash: GridSource.trash.timelineQuery
        default: nil
        }
    }
}

/// These are display labels only. Never persist a share key, URL, password, email or permission.
struct IndexedShare: Codable, Identifiable, Sendable {
    let id: String
    let title: String
}

extension SharingModel {
    func summaries(_ card: LibraryCard) -> [IndexedShare] {
        switch card {
        case .partners where partnersAvailable:
            receivedPartners.map { IndexedShare(id: $0.id, title: $0.name) }
        case .sharedLinks where linksAvailable:
            links.map { IndexedShare(id: $0.id, title: $0.title) }
        default: []
        }
    }
}

/// Archive and Trash never contribute rows to Photos, search facets or the offline launch grid.
/// Keep just enough information for a preview after this account has checked the directory.
struct IndexedCardTimeline: Codable, Sendable {
    struct Tile: Codable, Sendable {
        let id: String
        let video: Bool
        let ratio: Double
        let date: Date?
        let favorite: Bool
        let projection: String

        init?(_ item: AssetItem, card: LibraryCard, owner: String) {
            guard item.ownerId == owner, item.ratio.isFinite, item.ratio > 0,
                  item.visibility == "timeline" || item.visibility == "archive",
                  card == .trash ? item.isTrashed : card == .archive && item.visibility == "archive" && !item.isTrashed
            else { return nil }
            id = item.id
            video = item.isVideo
            ratio = item.ratio
            date = item.date
            favorite = item.isFavorite
            projection = item.projection.rawValue
        }
    }

    var months: [String: [Tile]] = [:]
    var counts: [String: Int] = [:]
    var cursor = 0

    func plan(_ buckets: [TimeBucket], force: Bool) throws -> (refresh: Set<String>, cursor: Int) {
        let keys = buckets.map(\.timeBucket)
        guard Set(keys).count == keys.count, !keys.contains(""), buckets.allSatisfy({ $0.count >= 0 }) else {
            throw URLError(.cannotParseResponse)
        }
        if force { return (Set(keys), 0) }
        let older = Array(keys.dropFirst(2))
        var refresh = Set(keys.prefix(2))
        for bucket in buckets where counts[bucket.timeBucket] != bucket.count || months[bucket.timeBucket] == nil {
            refresh.insert(bucket.timeBucket)
        }
        let take = min(2, older.count)
        for i in 0..<take { refresh.insert(older[(cursor + i) % older.count]) }
        return (refresh, older.isEmpty ? 0 : (cursor + take) % older.count)
    }
}

extension LibraryIndex {
    /// A local miss falls back to the existing live reader. An accepted empty card is a real result.
    func preview(_ card: LibraryCard, limit: Int, hidden: Set<String>) async -> [AssetItem]? {
        let ticket = lease
        guard ticket.valid, limit > 0 else { return nil }
        var items: [AssetItem] = []
        if let selection = card.selection(GridArrangement()) {
            guard let months = try? await store.localDirectory(selection, lease: ticket) else { return nil }
            for month in months {
                guard let rows = try? await store.localRows(selection, month: month.id, limit: limit, lease: ticket)
                else { return nil }
                items += rows.filter { !hidden.contains($0.id) }.map(AssetItem.preview)
                if items.count >= limit { break }
            }
        } else if let timeline = await restrictedTimeline(card) {
            for month in timeline.months.keys.sorted(by: >) {
                for tile in timeline.months[month] ?? [] where !hidden.contains(tile.id) {
                    items.append(AssetItem(tile: tile, card: card, owner: owner))
                    if items.count == limit { break }
                }
                if items.count == limit { break }
            }
        } else { return nil }
        guard ticket.valid, !Task.isCancelled else { return nil }
        return Array(items.prefix(limit))
    }

    func restrictedTimeline(_ card: LibraryCard) async -> IndexedCardTimeline? {
        guard card.restrictedQuery != nil, background.accepted.contains(card) else { return nil }
        let value = await read(IndexedCardTimeline.self, .restrictedTimeline, key: card.rawValue)
        return background.accepted.contains(card) ? value : nil
    }
}
