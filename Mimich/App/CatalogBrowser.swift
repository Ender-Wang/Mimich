import Foundation
import Observation

/// The read-only window uses the same membership queries and account lease as the timeline.
/// No signed-in session, mutation handlers or network fallback are available here.
@MainActor @Observable
final class CatalogBrowser: LibraryCatalogReader {
    struct Entry: Identifiable, Hashable {
        let source: GridSource
        let title: String
        let card: LibraryCard
        var cover: String?
        var coverHash: String?
        var album: Album?
        var count: Int?
        var id: GridSource { source }
    }

    enum Page: Hashable {
        case photos, videos
        case card(LibraryCard)
        case detail(Entry)
    }

    struct Section: Identifiable {
        let id: String
        let count: Int
        var selection: LibraryIndexStore.Selection?
        var members: [String] = []
    }

    let store: LibraryIndexStore
    let lease: IndexLease
    let options: WindowBrowsing
    /// Reconnect handoff only. PageNavigation owns the window history.
    var page: SidebarItem = .library
    private(set) var directories: [LibraryCard: [Entry]] = [:]
    private(set) var enabled: Set<LibraryCard>?
    private(set) var markers: [ExploreMarker] = []
    @ObservationIgnored private var membership: [GridSource: [String]] = [:]
    @ObservationIgnored private var feeds: [Page: [Section]] = [:]
    @ObservationIgnored private var reads: [LibraryCard: Task<Void, Never>] = [:]

    init(store: LibraryIndexStore, lease: IndexLease, options: WindowBrowsing) {
        self.store = store
        self.lease = lease
        self.options = options
    }

    func matches(_ search: String, in card: LibraryCard) -> [Entry] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return (directories[card] ?? []).filter { $0.title.localizedCaseInsensitiveContains(query) }
    }

    /// Only the directories in this allowlist can be restored. Older indexes have no feature list.
    var categories: [LibraryCard] {
        [.albums, .people, .memories, .tags, .folders, .places].filter { enabled?.contains($0) != false }
    }

    func read<T: Decodable & Sendable>(_ type: T.Type, _ kind: LibraryIndexStore.Record, key: String = "") async -> T? {
        let value = try? await store.cached(type, kind: kind, key: key, lease: lease)
        return lease.valid && !Task.isCancelled ? value : nil
    }

    func people() async -> [Person] {
        guard categories.contains(.people) else { return [] }
        return (await read([Person].self, .people) ?? []).filter { !$0.isHidden }
    }

    func preview(_ source: GridSource, limit: Int) async throws -> [AssetItem] {
        guard let directory = try await gridSections(source) else { return [] }
        var items: [AssetItem] = []
        for section in directory where items.count < limit {
            let page = try await rows(section, offset: 0, limit: limit - items.count)
            items += page.map(AssetItem.init(indexed:))
        }
        return items
    }

    /// Resolve the standard grid's source against the authorized catalog, without a server fallback.
    func gridSections(_ source: GridSource) async throws -> [Section]? {
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        switch source {
        case .library: return try await sections(for: .photos)
        case .videos: return try await sections(for: .videos)
        case .favorites, .recentlyAdded, .recentlyTaken:
            guard let card = LibraryCard(source: source) else { return nil }
            return try await sections(for: .card(card))
        case .explore(.city(let name)):
            await load(.places)
            let ids = markers.compactMap { $0.city == name ? $0.id : nil }
            return ids.isEmpty ? nil : [Section(id: "", count: ids.count, members: ids)]
        case .explore(.map(let query)):
            guard categories.contains(.places) else { return nil }
            let bounds = query.bbox.split(separator: ",").compactMap { Double($0) }
            let filter = LibraryIndexStore.LocalFilter(favorites: query.favorites, after: query.after, before: query.before, bounds: bounds)
            let ids = try await store.filteredAssets(filter, lease: lease)
            return [Section(id: "", count: ids.count, members: ids)]
        case .filteredSearch(let query):
            return try await search(query)
        default:
            let card: LibraryCard
            switch source {
            case .album: card = .albums
            case .memory: card = .memories
            default:
                guard let child = source.membershipChild else { return nil }
                card = child.card
            }
            await load(card)
            guard let entry = directories[card]?.first(where: { $0.source == source }) else { return nil }
            guard let directory = try await sections(for: .detail(entry)) else { return nil }
            guard source.gridPage != nil, options[source].isFiltered,
                  let selection = LibraryIndexStore.Selection.browsing(options[source]) else { return directory }
            let filter = LibraryIndexStore.LocalFilter(favorites: selection.favorites, camera: selection.camera,
                                                       video: selection.videos)
            let matches = Set(try await store.filteredAssets(filter, members: Set(directory.flatMap(\.members)), lease: lease))
            return directory.compactMap { section in
                let ids = section.members.filter(matches.contains)
                return ids.isEmpty ? nil : Section(id: section.id, count: ids.count, members: ids)
            }
        }
    }

    func cities() async -> [AssetResponse] {
        guard categories.contains(.places), let points = try? await store.locations(favorites: false, lease: lease),
              lease.valid, !Task.isCancelled else { return [] }
        var seen = Set<[String]>()
        return points.compactMap { row -> AssetResponse? in
            guard let city = row.city, seen.insert([row.country ?? "", city]).inserted else { return nil }
            return AssetResponse(id: row.id, type: .image, originalFileName: "", fileCreatedAt: "",
                                 localDateTime: "", isFavorite: false, isTrashed: false,
                                 exifInfo: Exif(city: city, country: row.country))
        }.sorted { ($0.exifInfo?.city ?? "").localizedStandardCompare($1.exifInfo?.city ?? "") == .orderedAscending }
    }

    func mapMarkers(_ query: ExploreMapQuery) async throws -> [ExploreMarker] {
        await load(.places)
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        guard query.favorites || query.after != nil || query.before != nil else { return markers }
        let filter = LibraryIndexStore.LocalFilter(favorites: query.favorites, after: query.after, before: query.before)
        let ids = Set(try await store.filteredAssets(filter, lease: lease))
        return markers.filter { ids.contains($0.id) }
    }

    /// Text searches saved collection names. Resolve matches to owned assets so
    /// the normal Search grid, filters and viewer all use the same result order.
    private func search(_ query: SearchQuery) async throws -> [Section]? {
        guard query.make.isEmpty, query.model.isEmpty, query.lensModel.isEmpty, query.state.isEmpty,
              !query.archived, !query.notInAlbum, query.rating == nil else { return nil }
        var candidates: Set<String>?
        if !query.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var union = Set<String>()
            for card in categories {
                await load(card)
                for entry in matches(query.text, in: card) {
                    guard let parts = try await sections(for: .detail(entry)) else { continue }
                    for part in parts { union.formUnion(part.members) }
                }
            }
            candidates = union
        }
        // Search is independent of any filters set on a person's own timeline.
        if !query.personIDs.isEmpty { await load(.people) }
        for id in query.personIDs {
            guard let entry = directories[.people]?.first(where: { $0.source == .person(id) }),
                  let parts = try await sections(for: .detail(entry)) else { return nil }
            let ids = Set(parts.flatMap(\.members))
            candidates = candidates?.intersection(ids) ?? ids
        }
        let calendar = Calendar.current
        let start = query.takenAfter.map { calendar.startOfDay(for: $0) }
        let end = query.takenBefore.flatMap { calendar.dateInterval(of: .day, for: $0)?.end }
        let filter = LibraryIndexStore.LocalFilter(favorites: query.favorites, after: start, before: end,
                                                   video: query.mediaType.isEmpty ? nil : query.mediaType == "VIDEO",
                                                   city: query.city, country: query.country, oldest: query.sort == .oldest)
        let ids = try await store.filteredAssets(filter, members: candidates, lease: lease)
        return ids.isEmpty ? [] : [Section(id: "results", count: ids.count, members: ids)]
    }

    func useSnapshot() {
        enabled = [.favorites]
    }

    func prepare() async throws {
        enabled = try await store.cached([String].self, kind: .enabledCards, lease: lease)
            .map { Set($0.compactMap(LibraryCard.init(rawValue:))) }
        if try await sections(for: .photos) != nil { return }
        // A partial timeline can lack stack coverage while another directory is intact.
        for card in categories {
            await load(card)
            if directories[card]?.isEmpty == false { return }
        }
        throw CancellationError()
    }

    var opening: [Section] { feeds[.photos] ?? [] }

    func preload() async {
        guard lease.valid, !Task.isCancelled else { return }
        _ = try? await sections(for: .videos)
        for card in categories where card != .places {
            guard lease.valid, !Task.isCancelled else { return }
            await load(card)
        }
    }

    func load(_ card: LibraryCard) async {
        guard lease.valid, !Task.isCancelled, categories.contains(card), directories[card] == nil else { return }
        if let task = reads[card] { await task.value; return }
        let task = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            defer { reads[card] = nil }
            do {
                var entries = try await readDirectory(card)
                // Validate cover ownership in one catalog read. Place covers already come from owned coordinates.
                if card == .albums || card == .memories {
                    let covers = entries.compactMap(\.cover)
                    let rows = (try? await store.members(covers, lease: lease)) ?? []
                    let owned = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    for index in entries.indices {
                        guard let id = entries[index].cover else { continue }
                        entries[index].cover = owned[id]?.id
                        entries[index].coverHash = owned[id]?.thumbhash
                    }
                    LibraryIndexLog.event("offline covers card=\(card.rawValue) requested=\(covers.count) owned=\(rows.count) hashes=\(rows.compactMap(\.thumbhash).count)")
                }
                guard lease.valid, !Task.isCancelled else { return }
                var seen = Set<GridSource>()
                directories[card] = entries.filter { seen.insert($0.source).inserted }
                LibraryIndexLog.event("offline card=\(card.rawValue) entries=\(seen.count)")
            } catch {
                if lease.valid, !Task.isCancelled { LibraryIndexLog.event("offline card=\(card.rawValue) unavailable", issue: true) }
            }
        }
        reads[card] = task
        await task.value
    }

    private func readDirectory(_ card: LibraryCard) async throws -> [Entry] {
        switch card {
        case .albums:
            let albums = try await store.cached([IndexedAlbum].self, kind: .albums, lease: lease)
            return (albums ?? []).map {
                Entry(source: .album($0.id), title: $0.title, card: card, cover: $0.cover, album: $0.album)
            }
        case .people:
            let people = try await store.cached([Person].self, kind: .people, lease: lease)
            return (people ?? []).filter { !$0.isHidden }.map {
                Entry(source: .person($0.id), title: $0.name.isEmpty ? String(localized: "Unnamed Person") : $0.name, card: card)
            }
        case .tags:
            let tags = try await store.cached([ExploreTag].self, kind: .tags, lease: lease)
            return (tags ?? []).map { Entry(source: .explore(.tag($0.id)), title: $0.value, card: card) }
        case .folders:
            let paths = try await store.cached([String].self, kind: .folders, lease: lease)
            return (paths ?? []).map { Entry(source: .explore(.folder($0)), title: $0, card: card) }
        case .memories:
            var cards = try await store.cached([IndexedMemory].self, kind: .memories, key: "complete", lease: lease)
            if cards == nil { cards = try await store.cached([IndexedMemory].self, kind: .memories, key: "all", lease: lease) }
            return (cards ?? []).map { memory in
                let source = GridSource.memory(memory.id)
                membership[source] = memory.ids
                let title = memory.timestamp.flatMap(ImmichDate.parse).map {
                    $0.formatted(Date.FormatStyle(timeZone: .gmt).month(.wide).day()) + " · " + String(memory.year)
                } ?? String(memory.year)
                return Entry(source: source, title: title, card: card, cover: memory.ids.first, count: memory.ids.count)
            }
        case .places:
            let (points, groups) = try await store.offlinePlaces(lease: lease)
            guard lease.valid, !Task.isCancelled else { throw CancellationError() }
            markers = points
            return groups.map { name, ids in
                let source = GridSource.explore(.city(name))
                membership[source] = ids
                return Entry(source: source, title: name, card: card, cover: ids.first, count: ids.count)
            }
        default: return []
        }
    }

    /// Nil means insufficient local coverage. An empty result is authoritative for a complete query.
    func sections(for page: Page) async throws -> [Section]? {
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        let selection: LibraryIndexStore.Selection?
        switch page {
        case .photos: selection = .browsing(options[.library])
        case .videos: selection = .browsing(options[.videos], videos: true)
        case .card(let card):
            guard enabled?.contains(card) != false else { return nil }
            selection = card.selection(card == .favorites ? options[.favorites] : GridArrangement())
        case .detail(let entry):
            guard directories[entry.card]?.contains(entry) == true else { return nil }
            if let ids = membership[entry.source] {
                return [Section(id: "", count: ids.count, members: ids)]
            }
            return try await collection(entry.source)
        }
        guard let selection else { return nil }
        if let saved = feeds[page], saved.first?.selection == selection { return saved }
        guard let directory = try await store.localDirectory(selection, lease: lease) else { return nil }
        let result = directory.map { Section(id: $0.id, count: $0.count, selection: selection) }
        feeds[page] = result
        return result
    }

    private func collection(_ source: GridSource) async throws -> [Section]? {
        let preferences = options[source]
        let ascending = preferences.order == .oldestFirst
        func sections(_ saved: IndexedCollection) -> [Section] {
            let counts = saved.directory ?? saved.months.mapValues(\.count)
            return counts.keys.sorted { ascending ? $0 < $1 : $0 > $1 }.compactMap { id in
                guard let count = counts[id], count > 0 else { return nil }
                let ids = saved.months[id] ?? []
                return Section(id: id, count: count, members: ascending ? Array(ids.reversed()) : ids)
            }
        }
        if let child = source.membershipChild,
           let saved = try await store.indexedMembership(child, byUpload: preferences.sortBy == .dateAdded, lease: lease) {
            return sections(saved)
        }
        // Keep visited ranges usable while the first complete membership is still pending.
        let sorts = [preferences.sortBy, preferences.sortBy == .dateAdded ? GridSortBy.dateTaken : .dateAdded]
        let keys: [String]
        switch source {
        case .album(let id): keys = [IndexedCollection.key(id)]
        case .person(let id): keys = (sorts.map(\.rawValue) + [""]).map { IndexedCollection.person(id, sort: $0) }
        case .explore(.tag(let id)): keys = (sorts.map(\.rawValue) + [""]).map { IndexedCollection.tag(id, sort: $0) }
        case .explore(.folder(let path)): keys = [IndexedCollection.folder(path)]
        default: return nil
        }
        for key in keys {
            guard let saved = try await store.cached(IndexedCollection.self, kind: .collection, key: key, lease: lease) else { continue }
            return sections(saved)
        }
        return nil
    }

    func rows(_ section: Section, offset: Int, limit: Int) async throws -> [IndexedAsset] {
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        if let selection = section.selection {
            return try await store.localRows(selection, month: section.id, offset: offset, limit: limit, lease: lease)
        }
        return try await store.members(Array(section.members.dropFirst(offset).prefix(limit)), lease: lease)
    }
}

extension LibraryIndexStore {
    func offlinePlaces(lease: IndexLease) throws -> ([ExploreMarker], [(String, [String])]) {
        var groups: [String: [String]] = [:]
        var markers: [ExploreMarker] = []
        for point in try locations(favorites: false, lease: lease) {
            guard lease.valid, !Task.isCancelled else { throw CancellationError() }
            guard abs(point.latitude) <= 90, abs(point.longitude) <= 180 else { continue }
            markers.append(ExploreMarker(id: point.id, lat: point.latitude, lon: point.longitude, city: point.city))
            let name = [point.city, point.country].compactMap { $0 }.joined(separator: ", ")
            groups[name.isEmpty ? String(localized: "Other Locations") : name, default: []].append(point.id)
        }
        // The map groups by city like Immich. Library and Search also index country-only locations.
        return (markers, groups.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending })
    }
}
