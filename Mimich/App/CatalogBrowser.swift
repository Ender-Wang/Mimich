import Foundation
import Observation

/// The read-only window uses the same membership queries and account lease as the timeline.
/// No signed-in session, mutation handlers or network fallback are available here.
@MainActor @Observable
final class CatalogBrowser {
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
        case photos, videos, map, mapSelection, library, search
        case card(LibraryCard)
        case detail(Entry)

        /// Only these queries can apply the full grid arrangement to the owned catalog.
        var optionsSource: GridSource? {
            switch self {
            case .photos: .library
            case .videos: .videos
            case .card(.favorites): .favorites
            default: nil
            }
        }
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
    private(set) var path: [Page] = [.photos]
    @ObservationIgnored private var tabPaths: [Page: [Page]] = [:]
    private(set) var directories: [LibraryCard: [Entry]] = [:]
    private(set) var enabled: Set<LibraryCard>?
    private(set) var markers: [ExploreMarker] = []
    @ObservationIgnored private var selectedMarkers: [String] = []
    @ObservationIgnored private var membership: [GridSource: [String]] = [:]
    @ObservationIgnored private var feeds: [Page: [Section]] = [:]
    @ObservationIgnored private var reads: [LibraryCard: Task<Void, Never>] = [:]
    #if DEBUG
    @ObservationIgnored private var tabStart: UInt64?
    #endif

    var page: Page { path.last ?? .photos }
    var root: Page { path.first ?? .photos }

    func path(for tab: Page) -> [Page] {
        tab == root ? path : tabPaths[tab] ?? [tab]
    }

    init(store: LibraryIndexStore, lease: IndexLease, options: WindowBrowsing) {
        self.store = store
        self.lease = lease
        self.options = options
    }

    func select(_ root: Page) {
        guard self.root != root else { return }
        #if DEBUG
        if LibraryIndexLog.tracing { tabStart = DispatchTime.now().uptimeNanoseconds }
        #endif
        tabPaths[self.root] = path
        path = tabPaths.removeValue(forKey: root) ?? [root]
    }

    func traceTab(_ target: Page, ready: Bool = false) {
        #if DEBUG
        guard let tabStart, target == page, !Task.isCancelled, lease.valid else { return }
        let label: String
        switch root {
        case .photos: label = "photos"
        case .videos: label = "videos"
        case .card(let card): label = card.rawValue
        case .map: label = "map"
        case .library: label = "library"
        case .search: label = "search"
        default: return
        }
        let elapsed = (DispatchTime.now().uptimeNanoseconds - tabStart) / 1_000_000
        LibraryIndexLog.event("offline tab=\(label) stage=\(ready ? "content" : "appear") elapsedMs=\(elapsed)")
        if ready { self.tabStart = nil }
        #endif
    }

    func open(_ next: Page) { path.append(next) }
    func back() {
        if page == .mapSelection { selectedMarkers = [] }
        if path.count > 1 { path.removeLast() }
    }

    func openCluster(_ cluster: ExploreMapCluster) {
        guard page == .map, lease.valid else { return }
        selectedMarkers = cluster.assets
        open(.mapSelection)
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

    var shortcuts: [LibraryCard] {
        let timelines: [LibraryCard] = [.favorites, .recentlyTaken, .recentlyAdded]
        return timelines.filter { enabled?.contains($0) != false } + categories
    }

    var searchShortcuts: [LibraryCard] {
        [.people, .places, .recentlyTaken, .recentlyAdded].filter { enabled?.contains($0) != false }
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
        case .mapSelection:
            guard !selectedMarkers.isEmpty else { return nil }
            return [Section(id: "", count: selectedMarkers.count, members: selectedMarkers)]
        case .card(let card):
            guard enabled?.contains(card) != false else { return nil }
            selection = card.selection(card == .favorites ? options[.favorites] : GridArrangement())
        case .detail(let entry):
            guard directories[entry.card]?.contains(entry) == true else { return nil }
            if let ids = membership[entry.source] {
                return [Section(id: "", count: ids.count, members: ids)]
            }
            return try await collection(entry.source)
        default: return nil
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
        return (markers, groups.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending })
    }
}
