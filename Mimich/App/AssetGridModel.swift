import AppKit
import Foundation
import Observation

/// What a grid shows.
enum GridSource: Hashable {
    case library, favorites, videos, archive, trash, recentlyTaken, recentlyAdded
    case locked // Explore: only shown in an unlocked Locked Folder session
    case largeFiles, geolocation // Assets
    case album(String)
    case memory(String) // A fixed preview in the server's playback order.
    case partner(String) // Sharing
    case person(String)
    case search(String)
    case filteredSearch(SearchQuery) // Search

    case explore(ExploreSource) // Explore

    var isPartner: Bool { if case .partner = self { true } else { false } }
    var supportsDateGrouping: Bool { self == .library || self == .videos }

    var excludesArchived: Bool {
        switch self {
        case .library, .videos, .recentlyTaken, .recentlyAdded, .geolocation, .largeFiles, .person, .explore(.city), .explore(.folder): true
        case .explore(.map(let query)): !query.archived
        default: false
        }
    }

    var timelineQuery: TimelineQuery? {
        switch self {
        case .library: TimelineQuery(withPartners: true)
        case .recentlyAdded: TimelineQuery(withPartners: true, orderBy: "createdAt")
        case .geolocation: TimelineQuery(withPartners: false, withCoordinates: true)
        case .favorites: TimelineQuery(visibility: nil, isFavorite: true)
        case .archive: TimelineQuery(visibility: "archive")
        case .trash: TimelineQuery(visibility: nil, isTrashed: true)
        case .locked: TimelineQuery(visibility: "locked")
        case .album(let id): TimelineQuery(visibility: nil, albumId: id)
        case .partner(let id): TimelineQuery(userId: id) // Sharing
        case .person(let id): TimelineQuery(personId: id)
        case .explore(.tag(let id)): TimelineQuery(visibility: nil, tagId: id)
        case .explore(.map(let query)): query.timeline
        case .explore: nil
        case .videos, .search, .filteredSearch, .largeFiles, .recentlyTaken, .memory: nil
        }
    }
}

extension GridSource {
    /// Grid pages with view options (GridArrangement).
    var gridPage: GridPage? {
        switch self {
        case .library: .library
        case .favorites: .favorites
        case .videos: .videos
        case .archive: .archive
        case .largeFiles: .largeFiles // Assets
        case .geolocation: .geolocation
        case .partner: .partner // Sharing
        case .person: .person
        case .explore(.tag): .tag // Explore
        case .locked: .locked // Explore
        default: nil
        }
    }
}

/// Lightweight asset used by grids and the viewer.
struct AssetItem: Identifiable, Hashable, Sendable {
    let id: String
    let ownerId: String?
    let isVideo: Bool
    var isFavorite: Bool
    var isTrashed: Bool
    let thumbhash: String?
    let ratio: Double
    var projection: PhotoProjection = .unknown
    var showsGlobe: Bool { projection == .equirectangular }
    var gridRatio: Double { showsGlobe ? 1 : ratio }
    let durationMS: Int?
    let date: Date?
    var addedDate: Date?
    let livePhotoVideoID: String?
    let stackCount: Int?
    var fileSizeInBytes: Int64? = nil
    // Assign Location: only filled for timelines loaded with coordinates.
    var latitude: Double? = nil
    var longitude: Double? = nil
    var city: String? = nil
    var country: String? = nil
    var visibility: String? = nil
    var provisional = false
    var hasLocation: Bool { latitude != nil && longitude != nil }

    init(_ r: AssetResponse) {
        id = r.id
        ownerId = r.ownerId
        isVideo = r.type == .video
        projection = r.photoProjection
        isFavorite = r.isFavorite
        isTrashed = r.isTrashed
        thumbhash = r.thumbhash
        if let w = r.width, let h = r.height, h > 0 { ratio = Double(w) / Double(h) } else { ratio = 1 }
        durationMS = r.duration?.milliseconds
        date = ImmichDate.parse(r.localDateTime)
        addedDate = r.createdAt.flatMap(ImmichDate.parse)
        livePhotoVideoID = r.livePhotoVideoId
        stackCount = r.stack?.assetCount
        fileSizeInBytes = r.exifInfo?.fileSizeInByte
        latitude = r.exifInfo?.latitude
        longitude = r.exifInfo?.longitude
        city = r.exifInfo?.city
        country = r.exifInfo?.country
        visibility = r.visibility
    }

    static func from(_ c: TimeBucketAssets, includingLocked: Bool = false) -> [AssetItem] {
        c.id.indices.filter { includingLocked || c.visibility?.indices.contains($0) != true || c.visibility?[$0] != "locked" }.map { i in
            var item = AssetItem(
                id: c.id[i], ownerId: c.ownerId.flatMap { $0.indices.contains(i) ? $0[i] : nil }, isVideo: !c.isImage[i], isFavorite: c.isFavorite[i], isTrashed: c.isTrashed[i],
                thumbhash: c.thumbhash[i], ratio: c.ratio[i] ?? 1, durationMS: c.duration[i]?.milliseconds,
                date: ImmichDate.parse(c.fileCreatedAt[i]), livePhotoVideoID: c.livePhotoVideoId[i],
                stackCount: c.stack.flatMap { $0.indices.contains(i) ? $0[i] : nil }.flatMap { $0.count > 1 ? Int($0[1]) : nil })
            item.projection = c.projection(at: i)
            item.latitude = c.latitude.flatMap { $0.indices.contains(i) ? $0[i] : nil }
            item.longitude = c.longitude.flatMap { $0.indices.contains(i) ? $0[i] : nil }
            item.city = c.city.flatMap { $0.indices.contains(i) ? $0[i] : nil }
            item.country = c.country.flatMap { $0.indices.contains(i) ? $0[i] : nil }
            item.visibility = c.visibility.flatMap { $0.indices.contains(i) ? $0[i] : nil }
            item.addedDate = c.createdAt.flatMap { $0.indices.contains(i) ? $0[i] : nil }.flatMap(ImmichDate.parse)
            return item
        }
    }

    init(indexed row: IndexedAsset) {
        self.init(id: row.id, ownerId: row.owner, isVideo: row.video, isFavorite: row.favorite,
                  isTrashed: false, thumbhash: row.thumbhash, ratio: row.ratio, durationMS: row.duration,
                  date: row.taken, livePhotoVideoID: row.liveVideo, stackCount: row.stackCount)
        projection = PhotoProjection(rawValue: row.projection) ?? .unknown
        addedDate = row.added
        latitude = row.latitude
        longitude = row.longitude
        city = row.city
        country = row.country
        visibility = "timeline"
    }

    static func preview(_ row: IndexedAsset) -> AssetItem {
        var item = AssetItem(indexed: row)
        item.provisional = true
        return item
    }

    init(tile: IndexedCardTimeline.Tile, card: LibraryCard, owner: String) {
        self.init(id: tile.id, ownerId: owner, isVideo: tile.video, isFavorite: tile.favorite,
                  isTrashed: card == .trash, thumbhash: nil, ratio: tile.ratio, durationMS: nil,
                  date: tile.date, livePhotoVideoID: nil, stackCount: nil)
        visibility = card == .archive ? "archive" : "timeline"
        projection = PhotoProjection(rawValue: tile.projection) ?? .unknown
        provisional = true
    }

    private init(id: String, ownerId: String?, isVideo: Bool, isFavorite: Bool, isTrashed: Bool, thumbhash: String?, ratio: Double,
                 durationMS: Int?, date: Date?, livePhotoVideoID: String?, stackCount: Int?) {
        self.ownerId = ownerId
        self.id = id; self.isVideo = isVideo; self.isFavorite = isFavorite; self.isTrashed = isTrashed
        self.thumbhash = thumbhash; self.ratio = ratio; self.durationMS = durationMS; self.date = date
        self.livePhotoVideoID = livePhotoVideoID; self.stackCount = stackCount
    }
}

struct GridSection: Identifiable, Sendable {
    struct Placeholder: Sendable {
        let date: Date?
        let ratio: Double
    }
    let id: String
    let title: String?
    var count: Int
    let identity = UUID()
    private(set) var assetRevision = 0
    var placeholders: [Placeholder]?
    /// `nil` until the bucket has been fetched.
    var assets: [AssetItem]? {
        didSet { assetRevision &+= 1 }
    }
}

struct TimelineViewport: Equatable {
    /// Nil keeps the header above the first visible photo on return.
    let offset: CGFloat?
    let width: CGFloat
    let thumbnailSize: Double
    let naturalAspect: Bool

    init(offset: CGFloat, topInset: CGFloat, width: CGFloat, thumbnailSize: Double, source: GridSource, naturalAspect: Bool = false) {
        // Albums use safe-area padding. A scroll request after layout measures from the padded top.
        let distance = offset + topInset
        self.offset = distance > 0.5 ? (source.albumID == nil ? offset : distance) : nil
        self.width = width
        self.thumbnailSize = thumbnailSize
        self.naturalAspect = naturalAspect
    }

    /// Only compensate for header changes once the entire header has scrolled away.
    func offsetBelowHeader(_ height: CGFloat) -> CGFloat? {
        guard let offset, offset > height else { return nil }
        return offset - height
    }
}

@MainActor @Observable
final class AssetGridModel {
    enum LoadState: Equatable { case idle, loading, loaded, failed(String) }

    let source: GridSource
    /// The session that owns this grid (Locked Folder: its own session, so menu commands use its client).
    @ObservationIgnored private(set) weak var session: LibrarySession?

    var albumOrder = "desc" // Albums
    /// The page's view options, read from its saved settings on every reload.
    private(set) var arrangement: GridArrangement?
    private(set) var sections: [GridSection] = [] {
        didSet {
            sectionsRevision &+= 1
            cachedGroups.removeAll(keepingCapacity: true)
        }
    }
    @ObservationIgnored private var sectionsRevision = 0
    private(set) var state: LoadState = .idle
    private(set) var searchResultsLoaded = 0
    @ObservationIgnored private var sortedSmartResults: [AssetResponse]?

    // Memories for the Photos timeline belong to the grid across tab and grouping changes.
    struct TimelineMemories {
        let day: String
        let duration: Int
        var cards: [ExploreMemory]
    }
    var timelineMemories: TimelineMemories? {
        didSet {
            if let id = selectedMemoryID, timelineMemories?.cards.contains(where: { $0.id == id }) != true {
                endSelection()
            }
        }
    }
    var hasTimelineMemories: Bool { timelineMemories?.cards.isEmpty == false }

    // A memory is a playback target. Its cover must never become the target of an asset command.
    private(set) var selectedMemoryID: String?
    /// A browsing target for Info, keyboard navigation and opening. Only checked items enter selection.
    private(set) var focusedID: String?
    var selection: Set<String> = [] {
        didSet {
            selectedMemoryID = nil
            if !selection.isEmpty { focusedID = nil }
            if selection != oldValue { keyboardMoveGeneration = UUID() }
            if currentAssetID == nil, infoAnchor == .grid { infoAnchor = nil }
        }
    }
    var viewerID: String? {
        didSet {
            if oldValue != viewerID {
                viewerPlace = nil
                viewerDetail?.task.cancel()
                viewerDetail = nil
            }
            if (oldValue == nil) != (viewerID == nil) { infoAnchor = nil }
            if oldValue != viewerID, memoryPlayback?.status == .finished { memoryPlayback?.status = .paused }
        }
    }
    private(set) var memoryPlayback: MemoryPlayback?
    // A grid and its viewer can both be mounted during transitions. Only one toolbar owns Info.
    enum InfoAnchor { case grid, viewer, fullScreen }
    var infoAnchor: InfoAnchor?
    var infoSwipeProgress: CGFloat = 0
    var currentAssetID: String? { viewerID ?? focusedID ?? (selection.count == 1 ? selection.first : nil) }

    // Info can describe one checked asset. Only browsing focus colors the window.
    var backdropAssetID: String? {
        guard source != .locked, source != .trash, viewerID == nil else { return nil }
        return focusedID
    }

    struct PlaceRequest: Equatable {
        let id: String
        let point: PlaceCoordinate?
        let city: String?
        let country: String?
        let metadataRevision: Int
        let settingsRevision: UUID
    }

    private struct ViewerPlace {
        let request: PlaceRequest
        let point: PlaceCoordinate?
        let city: String?
        var location: PlaceLocation?
        var resolving = false
        var fetched = false
    }

    private var viewerPlace: ViewerPlace?

    // HDR, projection detection and place names can all need the same open asset.
    @ObservationIgnored private var viewerDetail: (revision: Int, task: Task<AssetResponse?, Never>)?

    func viewerAsset(_ id: String) async -> AssetResponse? {
        guard let session, id == viewerID, !Task.isCancelled else { return nil }
        if let catalog = session.services.catalog { return await catalog.detail(id) }
        let revision = session.metadata.revision
        if viewerDetail?.revision != revision {
            viewerDetail?.task.cancel()
            viewerDetail = (revision, Task { [client = session.client] in try? await client.asset(id) })
        }
        let asset = await viewerDetail?.task.value
        guard !Task.isCancelled, id == viewerID, asset?.id == id, session.metadata.revision == revision else { return nil }
        return asset
    }

    var placeRequest: PlaceRequest? {
        guard let id = viewerID, let session, session.user != nil || session.services.catalog != nil, session.lockedFolder == nil,
              source != .locked, source != .trash, !isTrashPreview, memoryPlayback == nil,
              session.services.photon.preferences.enabled, !session.services.photon.retired,
              !session.services.hiddenAssetIDs.contains(id),
              let asset = item(id) ?? session.metadata.viewerSnapshot, asset.id == id,
              !asset.isTrashed, asset.visibility != "locked", asset.visibility != "hidden" else { return nil }
        return PlaceRequest(id: id, point: .init(latitude: asset.latitude, longitude: asset.longitude),
                            city: asset.city, country: asset.country, metadataRevision: session.metadata.revision,
                            settingsRevision: session.services.photon.revision)
    }

    func viewerPlaceTitle(for asset: AssetItem) -> String? {
        guard asset.id == viewerID else { return nil }
        guard let request = placeRequest else { return asset.city }
        if let corrected = session?.services.placeSync?.correction(asset.id, point: request.point) { return corrected.title }
        let current = viewerPlace?.request == request ? viewerPlace : nil
        if let title = current?.location?.title { return title }
        if current?.resolving != true, let saved = savedPlace(request) { return saved.title }
        if session?.services.catalog != nil { return asset.city }
        if let city = (current?.city ?? request.city)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !city.isEmpty { return city }
        guard current?.point != nil || request.point != nil else { return nil }
        return current?.resolving == false ? String(localized: "Location unavailable") : String(localized: "Locating…")
    }

    private func savedPlace(_ request: PlaceRequest) -> PlaceLocation? {
        session?.services.placeSync?.location(request.id, point: request.point)
    }

    func fetchedViewerPlace(_ id: String) -> Bool {
        session?.services.placeSync?.correction(id) == nil &&
            viewerPlace?.request.id == id && viewerPlace?.request == placeRequest && viewerPlace?.fetched == true
    }

    func isResolvingPlace(for id: String) -> Bool {
        guard let request = placeRequest, request.id == id, session?.services.catalog == nil,
              savedPlace(request) == nil else { return false }
        return viewerPlace?.request != request || viewerPlace?.resolving == true
    }

    func viewerAddress(for asset: AssetResponse) -> String? {
        guard !asset.isTrashed, asset.visibility != "locked", asset.visibility != "hidden" else { return nil }
        let point = PlaceCoordinate(latitude: asset.exifInfo?.latitude, longitude: asset.exifInfo?.longitude)
        if let point, let saved = session?.services.placeSync?.location(asset.id, point: point) { return saved.address }
        guard let viewerPlace, viewerPlace.request.id == asset.id, viewerPlace.request == placeRequest,
              viewerPlace.point == point else { return nil }
        return viewerPlace.location?.address
    }

    func resolveViewerPlace(_ request: PlaceRequest) async {
        guard let session, request == placeRequest, !Task.isCancelled, session.services.catalog == nil,
              savedPlace(request) == nil else { return }
        var point = request.point
        var country = request.country
        var city = request.city
        if point == nil || city == nil {
            if let asset = await viewerAsset(request.id) {
                guard asset.id == request.id, !asset.isTrashed, asset.visibility != "locked",
                      asset.visibility != "hidden" else { return }
                if let exif = asset.exifInfo {
                    point = PlaceCoordinate(latitude: exif.latitude, longitude: exif.longitude)
                    city = exif.city ?? city
                    country = exif.country ?? country
                }
            }
        }
        guard !Task.isCancelled, request == placeRequest else { return }
        guard let point else {
            viewerPlace = ViewerPlace(request: request, point: nil, city: city)
            return
        }
        // Some timelines only provide GPS in the asset details. Reserve the place row
        // as soon as those coordinates are known, before waiting for Photon.
        if savedPlace(request) != nil { return }
        viewerPlace = ViewerPlace(request: request, point: point, city: city, resolving: true)
        do {
            let asset = item(request.id)
            let cacheAllowed = asset?.ownerId == session.user?.id && asset?.visibility == "timeline"
            let result = try await session.services.photon.lookupResult(point, country: country, allowPublic: true,
                                                                       cacheAllowed: cacheAllowed)
            guard !Task.isCancelled, request == placeRequest else { return }
            let location = result.location
            viewerPlace = ViewerPlace(request: request, point: point, city: city, location: location,
                                      fetched: !result.cached && location != nil)
        } catch {
            guard !Task.isCancelled, request == placeRequest else { return }
            viewerPlace = ViewerPlace(request: request, point: point, city: city)
            PhotonLog.failure("viewer", error)
        }
    }

    func toggleInfo(at anchor: InfoAnchor) {
        guard currentAssetID != nil else { return }
        infoAnchor = infoAnchor == nil ? anchor : nil
    }

    var viewerScrollTarget: String? // Viewer
    var viewerDirection = 1
    @ObservationIgnored var viewportAnchor: (asset: String?, section: String, item: Int)?
    @ObservationIgnored private var unrestrictedAnchor: (asset: String?, section: String, item: Int, loaded: Int)?
    @ObservationIgnored var timelineViewport: TimelineViewport?
    var timelineMode: LibraryMode { session?.browsing.timelineModes[source] ?? .days }
    // A page push can render two modes at once. Keep their grouping work independent.
    @ObservationIgnored private var cachedGroups: [LibraryMode: (firstWeekday: Int, columns: Int, gallery: JustifiedGallery?, groups: [TimelineGrouping.Group])] = [:]
    @ObservationIgnored private var cachedRuns: [LibraryMode: [String: CachedRuns]] = [:]
    private struct CachedRuns {
        let identity: UUID
        let revision: Int
        let firstWeekday: Int
        let runs: [TimelineGrouping.Run]
    }

    private(set) var isTrashPreview = false
    struct TimelineJump: Equatable {
        let section: String
        var item = 0
        var atStart = false
        var animated = true
        private let ticket = UUID()
    }
    var timelineJump: TimelineJump?

    private var openingMonths: [(id: String, count: Int)] = []

    var timelineRailSections: [(id: String, count: Int)] {
        if !openingMonths.isEmpty { return openingMonths }
        return sections.map { ($0.id, shownCount($0)) }
    }

    func waitForRailDirectory() async {
        if !openingMonths.isEmpty { await loadTask?.value }
    }

    func changeTimelineMode(_ mode: LibraryMode) {
        guard source.supportsDateGrouping, mode != timelineMode else { return }
        // Header counts and row breaks change. Restore the anchor asset, never the old pixel offset.
        if let timelineViewport, timelineViewport.offset == nil { viewportAnchor = nil }
        timelineViewport = nil
        session?.browsing.timelineModes[source] = mode
    }

    func dateGroups(for mode: LibraryMode, columns: Int = 1, gallery: JustifiedGallery? = nil) -> [TimelineGrouping.Group] {
        let firstWeekday = Calendar.autoupdatingCurrent.firstWeekday
        let dayColumns = mode == .days && source.supportsDateGrouping ? max(1, columns) : 1
        // Scrolling and selection redraw the grid without changing any section boundaries or titles.
        if let cached = cachedGroups[mode], cached.firstWeekday == firstWeekday, cached.columns == dayColumns, cached.gallery == gallery {
            return cached.groups
        }
        let byDateAdded = arrangement?.sortsByDateAdded(dateAdded) == true
        var grouping = TimelineGrouping(mode: mode, firstWeekday: firstWeekday)
        for (index, section) in sections.enumerated() {
            guard source.supportsDateGrouping, section.assets != nil || section.placeholders != nil else {
                grouping.appendBucket(section: index, id: section.id, title: section.title, count: shownCount(section))
                continue
            }
            let runs: [TimelineGrouping.Run]
            if let cached = cachedRuns[mode]?[section.id], cached.identity == section.identity,
               cached.revision == section.assetRevision, cached.firstWeekday == firstWeekday {
                runs = cached.runs
            } else {
                runs = grouping.runs(count: section.assets?.count ?? section.placeholders?.count ?? 0) {
                    if let assets = section.assets { return byDateAdded ? assets[$0].addedDate : assets[$0].date }
                    return section.placeholders?[$0].date
                }
                cachedRuns[mode, default: [:]][section.id] = CachedRuns(identity: section.identity,
                    revision: section.assetRevision, firstWeekday: firstWeekday, runs: runs)
            }
            grouping.append(section: index, id: section.id, runs: runs)
        }
        let groups = grouping.layout(columns: dayColumns, gallery: gallery, ratio: aspectRatio)
        cachedGroups[mode] = (firstWeekday, dayColumns, gallery, groups)
        return groups
    }

    func aspectRatio(_ section: Int, _ item: Int) -> Double? {
        if let asset = asset(section, item) { return asset.gridRatio }
        guard sections.indices.contains(section), let layout = sections[section].placeholders,
              layout.indices.contains(item) else { return nil }
        return layout[item].ratio
    }

    func galleryRow(section: Int, item: Int, gallery: JustifiedGallery) -> (group: TimelineGrouping.Group, row: JustifiedGallery.Row)? {
        let groups = dateGroups(for: timelineMode, columns: columns, gallery: gallery)
        for group in groups where group.slices.contains(where: { $0.section == section && $0.indices.contains(item) }) {
            if let row = group.rows.first(where: { $0.section == section && $0.indices.contains(item) }) { return (group, row) }
        }
        return nil
    }

    convenience init(source: GridSource, session: LibrarySession, preview items: [AssetItem]) {
        self.init(source: source, session: session)
        isTrashPreview = source == .trash
        sections = [GridSection(id: "preview", title: nil, count: items.count, assets: items)]
        state = .loaded
        rebuildIndex()
    }

    convenience init?(memory: ExploreMemory, duration: Int, session: LibrarySession, changed: @escaping (ExploreMemory) -> Void) {
        guard let visible = memory.visible(excluding: session.services.hiddenAssetIDs), let first = visible.assets.first else { return nil }
        self.init(source: .memory(visible.id), session: session, preview: visible.assets.map(AssetItem.init))
        memoryPlayback = MemoryPlayback(memory: visible, duration: duration, changed: changed)
        open(first.id)
    }

    func removeMemoryItems(_ ids: Set<String>) {
        guard memoryPlayback != nil else { return }
        let removed = ids.filter { index[$0] != nil }
        if !removed.isEmpty { remove(Array(removed)) }
    }

    func viewerLoadSection(_ section: Int) async {
        guard sections.indices.contains(section), sections[section].assets == nil else { return }
        await loadSection(id: sections[section].id).value
    }

    /// Locate an asset even when media filters make the Library a paged search.
    func loadForReveal(_ asset: AssetResponse) async throws {
        if let arrangement {
            guard arrangement.isFavorite != true || asset.isFavorite,
                  arrangement.assetType == nil || arrangement.assetType == asset.type.rawValue else { return }
        }
        let generation = loadGeneration
        if isPaged {
            while item(asset.id) == nil, nextPage != nil {
                try Task.checkCancellation()
                guard generation == loadGeneration else { throw CancellationError() }
                if let pageTask { await pageTask.value }
                else { try await fetchNextPage() }
                if pageFailed { break }
            }
            guard generation == loadGeneration else { throw CancellationError() }
        } else if let month = sectionMonth(of: asset),
                  let section = sections.firstIndex(where: { $0.id.prefix(7) == month }) {
            await viewerLoadSection(section)
        }
    }

    func viewerAllItems() async throws -> [AssetItem] {
        for i in sections.indices { await viewerLoadSection(i) }
        while isPaged, nextPage != nil { try await fetchNextPage() }
        return sections.flatMap { $0.assets ?? [] }
    }

    @ObservationIgnored private var anchorID: String?
    @ObservationIgnored private var index: [String: (section: Int, item: Int)] = [:]
    @ObservationIgnored private var sectionTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var isStale = false
    @ObservationIgnored private var loadGeneration = UUID()
    @ObservationIgnored private var visibleKeys = Set<String>()
    @ObservationIgnored private var refreshingIndex = false
    @ObservationIgnored private var localSelection: LibraryIndexStore.Selection?
    @ObservationIgnored private var preparedCatalogLease: IndexLease?
    @ObservationIgnored private var localCollection: IndexedCollection?
    @ObservationIgnored private var restricted: IndexedCardTimeline?
    private var offlineSections: [String: CatalogBrowser.Section] = [:]
    private var showingCatalog: Bool { !offlineSections.isEmpty || localSelection != nil || localCollection != nil || restricted != nil }

    private var collectionKey: String? {
        if case .explore(.folder(let path)) = source { return IndexedCollection.folder(path) }
        guard !isPaged, arrangement?.isFiltered != true else { return nil }
        switch source {
        case .album(let id):
            guard let album = session?.albums.first(where: { $0.id == id }) else { return nil }
            return album.shared ? "shared:" + id : IndexedCollection.key(id)
        case .person(let id): return IndexedCollection.person(id, sort: arrangement?.sortBy.rawValue ?? "")
        case .partner(let id):
            guard session?.sharing.receivedPartners.contains(where: { $0.id == id }) == true else { return nil }
            return "partner:" + id + ":" + (arrangement?.sortBy.rawValue ?? "")
        case .explore(.tag(let id)): return IndexedCollection.tag(id, sort: arrangement?.sortBy.rawValue ?? "")
        default: return nil
        }
    }
    @ObservationIgnored private var localTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var indexScrolling = false { didSet { resumeIndexRefresh() } }
    @ObservationIgnored var indexTransition = false { didSet { resumeIndexRefresh() } }
    @ObservationIgnored private var waitingRefresh: CheckedContinuation<Void, Never>?
    var hasDeferredRefresh: Bool { waitingRefresh != nil }
    struct Restoration: Equatable {
        let id = UUID()
        let asset: String
        let frame: CGRect
    }
    struct AnchorSample: Equatable {
        let asset: String
        let frame: CGRect
    }
    @ObservationIgnored var measuredAnchor: AnchorSample?
    private(set) var restoration: Restoration?

    private var libraryIndex: LibraryIndex? {
        guard source.supportsDateGrouping, let arrangement, !arrangement.isFiltered else { return nil }
        return session?.services.libraryIndex
    }

    private var indexFeed: LibraryIndexStore.Feed {
        var options = arrangement ?? GridArrangement()
        if !dateAdded { options.sortBy = .dateTaken }
        return .timeline(options, videos: source == .videos)
    }

    private func resumeIndexRefresh(force: Bool = false) {
        guard force || (!indexScrolling && !indexTransition) else { return }
        waitingRefresh?.resume()
        waitingRefresh = nil
    }
    // Paged sources (search, videos)
    private var nextPage: ImmichClient.SearchPage?
    @ObservationIgnored private var cameraUploadMonths: ArraySlice<String> = []
    @ObservationIgnored private var pageFailed = false
    @ObservationIgnored private var pageTask: Task<Void, Never>?
    @ObservationIgnored private var videoPageTask: Task<Void, Error>?
    /// The first load, shared so a second caller waits for it instead of returning early (Widget).
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var loadAllTask: Task<Void, Never>? // Assign Location
    @ObservationIgnored private var assignedLocations: [String: (latitude: Double, longitude: Double)] = [:]

    #if DEBUG
    struct Retention: Sendable {
        var sections = 0
        var loadedSections = 0
        var assets = 0
        var indexEntries = 0
        var smartResults = 0

        mutating func add(_ other: Self) {
            sections += other.sections
            loadedSections += other.loadedSections
            assets += other.assets
            indexEntries += other.indexEntries
            smartResults += other.smartResults
        }

        func report(_ label: String) -> String {
            "\(label)Sections=\(sections) \(label)LoadedSections=\(loadedSections) \(label)RetainedAssets=\(assets) \(label)IndexEntries=\(indexEntries) \(label)InlineRowBytes=\(assets * MemoryLayout<AssetItem>.stride) \(label)SmartResponses=\(smartResults)"
        }
    }

    var retention: Retention {
        var result = Retention(sections: sections.count, indexEntries: index.count, smartResults: sortedSmartResults?.count ?? 0)
        for section in sections {
            guard let assets = section.assets else { continue }
            result.loadedSections += 1
            result.assets += assets.count
        }
        return result
    }
    #endif

    init(source: GridSource, session: LibrarySession, reusing previous: AssetGridModel? = nil) {
        self.source = source
        self.session = session
        if case .filteredSearch(var query) = source, query.sort != .automatic,
           case .filteredSearch(var oldQuery) = previous?.source, oldQuery.sort != .automatic,
           previous?.isStale == false, let items = previous?.sortedSmartResults {
            let order = query.sort
            query.sort = .automatic; oldQuery.sort = .automatic
            if query == oldQuery {
                sortedSmartResults = items
                append(ImmichClient.sortSearchAssets(items, order: order).items.map(AssetItem.init))
                state = .loaded
            }
        }
    }

    var totalCount: Int { sections.reduce(0) { $0 + shownCount($1) } }

    /// Assign Location: a month shows once it has been checked for items without a location, instead of
    /// placeholders for items that are mostly located.
    func shownCount(_ section: GridSection) -> Int { arrangement?.hidesLocated == true && section.assets == nil ? 0 : section.count }
    /// Assign Location: still loading months to find the items without a location.
    private(set) var checkingLocations = false
    /// Assign Location: months whose check failed once the scan ended. Their items without a location are
    /// unknown, so the list is incomplete; `retryLocationCheck()` loads them again.
    var uncheckedLocationMonths: Int {
        guard arrangement?.hidesLocated == true, state == .loaded, !checkingLocations else { return 0 }
        return sections.filter { $0.assets == nil }.count
    }

    private var dateAdded: Bool { session?.services.catalog != nil || GridArrangement.supportsDateAdded(session?.version) }

    /// The source's timeline filters with the page's view options applied.
    private var timelineQuery: TimelineQuery? {
        guard let query = source.timelineQuery else { return nil }
        return arrangement.map { $0.applied(to: query, dateAdded: dateAdded) } ?? query
    }

    /// The ID prefix ("2026-11") of the section that holds an asset, following the view options.
    func sectionMonth(of asset: AssetResponse) -> Substring? {
        let fallback = GridArrangement(sortBy: source == .recentlyAdded ? .dateAdded : .dateTaken)
        return (arrangement ?? fallback).month(localDateTime: asset.localDateTime, createdAt: asset.createdAt, dateAdded: dateAdded)
    }

    /// A timeline page showing photos or videos only, through the search API.
    private var searchesTimeline: Bool { source.timelineQuery != nil && arrangement?.searchesTimeline == true }

    private var filtersByCameraMetadata: Bool { source == .recentlyTaken || arrangement?.show == .withCameraInfo }

    /// A filtered catalog already has every month. Keep its rail while checking visible
    /// months instead of replacing it with the first page of a metadata search.
    private var usesIndexedMonths: Bool {
        guard let localSelection, !sections.isEmpty else { return false }
        return (source == .library || source == .videos || source == .recentlyTaken)
            && (localSelection.camera || localSelection.favorites || localSelection.videos != nil)
    }

    var isPaged: Bool { session?.services.catalog == nil && !usesIndexedMonths && (source.timelineQuery == nil || searchesTimeline || filtersByCameraMetadata) }
    var showsSectionHeaders: Bool {
        switch source { case .search, .filteredSearch, .largeFiles: false; default: true }
    }

    func asset(_ section: Int, _ item: Int) -> AssetItem? {
        guard sections.indices.contains(section), let assets = sections[section].assets,
              assets.indices.contains(item) else { return nil }
        return assets[item]
    }

    func item(_ id: String) -> AssetItem? {
        guard let pos = index[id] else { return nil }
        return asset(pos.section, pos.item)
    }

    func canMutate(_ ids: [String]) -> Bool {
        guard !source.isPartner, source != .trash, !ids.isEmpty, let userID = session?.user?.id else { return false }
        return ids.allSatisfy { item($0)?.ownerId == userID && item($0)?.provisional == false }
    }

    func canDelete(_ ids: [String]) -> Bool {
        guard !isTrashPreview, !source.isPartner, !ids.isEmpty, let userID = session?.user?.id else { return false }
        return ids.allSatisfy { item($0)?.ownerId == userID && item($0)?.provisional == false }
    }

    var selectedItems: [AssetItem] { selection.compactMap(item) }
    var downloadItems: [AssetItem] {
        if let viewerID { return [viewerID].compactMap(item) }
        return selectedItems
    }

    /// A viewer export targets the open asset independently of the grid behind it.
    func didQueueDownload(_ ids: [String]) {
        guard viewerID == nil, !selection.isDisjoint(with: ids) else { return }
        selection.subtract(ids)
        if selection.isEmpty {
            endSelection()
        } else {
            if let anchorID, !selection.contains(anchorID) { self.anchorID = nil }
            if let cursorID, !selection.contains(cursorID) { self.cursorID = nil }
        }
    }

    func endSelection() {
        focusedID = nil
        selection.removeAll()
        anchorID = nil
        cursorID = nil
        infoAnchor = nil
        keyboardMoveGeneration = UUID()
    }

    func restartBrowsing() {
        endSelection()
        viewportAnchor = nil
        timelineViewport = nil
        if let first = sections.first {
            timelineJump = .init(section: first.id, atStart: true, animated: false)
        }
    }

    private var requestedArrangement: GridArrangement? {
        guard source.gridPage != nil else { return nil }
        return session?.browsing[source]
    }

    /// A change in membership starts a new result set. Remember just one
    /// unfiltered location, valid only while the ordering is unchanged.
    private func changeArrangement(to next: GridArrangement?) {
        defer { arrangement = next }
        guard let previous = arrangement, let next, previous != next else { return }
        if previous.sortBy != next.sortBy || previous.order != next.order {
            unrestrictedAnchor = nil
        } else if !previous.isFiltered && next.isFiltered {
            let atTop = timelineViewport != nil && timelineViewport?.offset == nil
            unrestrictedAnchor = atTop ? nil : viewportAnchor.map { ($0.asset, $0.section, $0.item, index.count) }
        }
        endSelection()
        viewportAnchor = nil
        timelineViewport = nil
    }

    private func revealArrangement() {
        guard let first = sections.first, viewerScrollTarget == nil else { return }
        var jump = TimelineJump(section: first.id, atStart: true, animated: false)
        if arrangement?.isFiltered == false, let saved = unrestrictedAnchor {
            unrestrictedAnchor = nil
            if let id = saved.asset, let position = index[id] {
                jump = .init(section: sections[position.section].id, item: position.item, animated: false)
            } else if let section = sections.first(where: { $0.id == saved.section && $0.count > 0 }) {
                jump = .init(section: section.id, item: min(saved.item, section.count - 1), animated: false)
            }
        }
        visibleSectionID = jump.section
        timelineJump = jump
    }

    // MARK: Loading

    private var canDeferCollectionRefresh: Bool {
        if let id = source.albumID { return session?.services.privateCatalogAlbum(id) != nil }
        return source.membershipChild != nil
    }

    func loadIfNeeded() async {
        let wasLoading = loadTask != nil
        if let loadTask { await loadTask.value }
        // View options changed while this grid was off screen.
        let arrangementChanged = arrangement != requestedArrangement
        guard state == .idle || isStale || arrangementChanged else {
            // Revisit after a failed refresh. Keep local sections mounted during the retry.
            if !wasLoading, localCollection != nil, canDeferCollectionRefresh,
               session?.services.deferringCatalogRefresh == false {
                await startReload().value
            }
            return
        }
        await reload()
    }

    /// Prepare the next timeline without replacing any of the currently visible buckets.
    func prepareViewOptions(_ options: GridArrangement) async -> AssetGridModel? {
        guard let session, source.supportsDateGrouping, arrangement != options else { return nil }
        let candidate = AssetGridModel(source: source, session: session)
        return await withTaskCancellationHandler {
            if let library = session.services.libraryIndex,
               await candidate.prepareCatalogOptions(options, library: library) {
                return candidate
            }
            guard !Task.isCancelled else { return nil }
            await candidate.loadIfNeeded()
            // Videos arrive in pages. When clearing Favorites, fetch only as far
            // as the previous visit, even if the saved video has been deleted.
            if source == .videos, !options.isFiltered, options.order == arrangement?.order,
               let saved = unrestrictedAnchor, let id = saved.asset {
                do {
                    while candidate.item(id) == nil, candidate.index.count < saved.loaded, candidate.nextPage != nil {
                        try await candidate.fetchNextPage()
                    }
                } catch { return nil }
            }
            for index in candidate.sections.indices.prefix(2) {
                guard !Task.isCancelled else { return nil }
                await candidate.viewerLoadSection(index)
            }
            guard !Task.isCancelled, candidate.state == .loaded, candidate.arrangement == options,
                  candidate.sections.first.map({ $0.assets != nil }) != false else { return nil }
            return candidate
        } onCancel: {
            Task { @MainActor in candidate.cancelLoading() }
        }
    }

    /// Prepare a local page and the complete rail before fading the previous arrangement.
    /// Zero matches is a valid result once the index is ready.
    private func prepareCatalogOptions(_ options: GridArrangement, library: LibraryIndex) async -> Bool {
        arrangement = options
        let lease = library.lease
        guard let query = catalogSelection, !query.feed.byUpload || dateAdded,
              let months = try? await library.store.localDirectory(query, lease: lease),
              lease.valid, !Task.isCancelled else { return false }
        var preview = Self.catalogSections(months)
        if let first = months.first {
            guard let page = try? await library.store.localRows(query, month: first.id, lease: lease),
                  !page.isEmpty, let session, lease.valid, !Task.isCancelled,
                  !page.contains(where: { session.services.hiddenAssetIDs.contains($0.id) }) else { return false }
            preview[0].assets = page.map(AssetItem.preview)
            preview[0].count = page.count
        }
        sections = preview
        rebuildIndex()
        state = .loaded
        localSelection = query
        preparedCatalogLease = lease
        return true
    }

    func applyPreparedViewOptions(_ candidate: AssetGridModel) {
        guard let session, candidate.arrangement == requestedArrangement, candidate.arrangement != arrangement else { return }
        if let lease = candidate.preparedCatalogLease, !lease.valid || session.services.libraryIndex?.lease !== lease {
            // A mutation or account change revoked the snapshot during the fade.
            session.browsing[source] = arrangement ?? GridArrangement()
            return
        }
        cancelLoading()
        pageTask = nil
        changeArrangement(to: candidate.arrangement)
        offlineSections = candidate.offlineSections
        sections = candidate.sections
        nextPage = candidate.nextPage
        cameraUploadMonths = candidate.cameraUploadMonths
        let hidden = session.services.hiddenAssetIDs
        for i in sections.indices where sections[i].assets?.contains(where: { hidden.contains($0.id) }) == true {
            sections[i].assets?.removeAll { hidden.contains($0.id) }
            sections[i].count = sections[i].assets?.count ?? 0
        }
        rebuildIndex()
        cachedRuns.removeAll()
        state = .loaded
        isStale = false
        pageFailed = false
        revealArrangement()
        if candidate.preparedCatalogLease != nil, let query = candidate.localSelection {
            visibleKeys.removeAll()
            localSelection = query
            startReload()
        }
    }

    // Explore: remove sensitive items immediately from every cached grid and viewer.
    func exploreRemove(_ ids: Set<String>) {
        keyboardMoveGeneration = UUID()
        if let cards = timelineMemories?.cards {
            timelineMemories?.cards = cards.compactMap { $0.visible(excluding: ids) }
        }
        if let viewerID, ids.contains(viewerID) { self.viewerID = nil }
        selection.subtract(ids)
        for i in sections.indices {
            sections[i].assets?.removeAll { ids.contains($0.id) }
            if let assets = sections[i].assets { sections[i].count = assets.count }
        }
        rebuildIndex()
        markStale()
    }

    func markStale() {
        isStale = true
        resumeIndexRefresh(force: true)
    }

    func cancelLoading() {
        endLocalRead()
        openingMonths = []
        resumeIndexRefresh(force: true)
        refreshingIndex = false
        loadGeneration = UUID()
        loadTask?.cancel()
        pageTask?.cancel()
        videoPageTask?.cancel()
        videoPageTask = nil
        loadAllTask?.cancel()
        checkingLocations = false // an interrupted check is incomplete, not done
        sectionTasks.values.forEach { $0.cancel() }
        sectionTasks = [:]
    }

    func reload() async {
        if case .memory = source { return }
        openingMonths = []
        resumeIndexRefresh(force: true)
        refreshingIndex = false
        loadGeneration = UUID()
        let generation = loadGeneration
        videoPageTask?.cancel()
        videoPageTask = nil
        if let previous = loadTask {
            previous.cancel()
            await previous.value
            guard generation == loadGeneration else { return }
        }
        endLocalRead()
        await startReload().value
    }

    @discardableResult
    private func startReload() -> Task<Void, Never> {
        let generation = loadGeneration
        let options = requestedArrangement
        let task = Task {
            guard generation == loadGeneration, !Task.isCancelled else { return }
            await performReload(options: options)
            if generation == loadGeneration { loadTask = nil }
        }
        loadTask = task
        return task
    }

    private func endLocalRead() {
        offlineSections = [:]
        localSelection = nil
        localCollection = nil
        restricted = nil
        localTasks.values.forEach { $0.cancel() }
        localTasks.removeAll()
    }

    private var catalogSelection: LibraryIndexStore.Selection? {
        let options = arrangement ?? GridArrangement()
        if let card = LibraryCard(source: source) { return card.selection(options) }
        switch source {
        case .library, .videos, .geolocation: break
        default: return nil
        }
        return .browsing(options, videos: source == .videos)
    }

    private static func catalogSections(_ directory: [(id: String, count: Int)]) -> [GridSection] {
        directory.map { GridSection(id: $0.id, title: ImmichDate.monthTitle($0.id), count: $0.count) }
    }

    /// The complete directory and the viewport have different budgets. Never use a local count as
    /// a live page cursor. Server results will replace the provisional sections under the same anchor.
    private func restoreCatalog(_ library: LibraryIndex, generation: UUID) async {
        guard sections.isEmpty, !showingCatalog else { return }
        let lease = library.lease
        let directory: [(id: String, count: Int)]
        if let query = catalogSelection {
            guard let months = try? await library.store.localDirectory(query, lease: lease),
                  !months.isEmpty, generation == loadGeneration, lease.valid, !Task.isCancelled else { return }
            localSelection = query
            directory = months
        } else if let card = LibraryCard(source: source), card.restrictedQuery != nil,
                  arrangement?.isFiltered != true, arrangement?.sortBy != .dateAdded {
            guard let saved = await library.restrictedTimeline(card),
                  generation == loadGeneration, lease.valid, !Task.isCancelled else { return }
            let ascending = arrangement?.order == .oldestFirst
            directory = saved.months.filter { !$0.value.isEmpty }.map { (id: $0.key, count: $0.value.count) }
                .sorted { ascending ? $0.id < $1.id : $0.id > $1.id }
            guard !directory.isEmpty else { return }
            restricted = saved
        } else if let key = collectionKey {
            let collection: IndexedCollection
            let completeMembership: Bool
            if let child = source.membershipChild,
               let saved = try? await library.store.indexedMembership(child, byUpload: arrangement?.sortBy == .dateAdded, lease: lease) {
                collection = saved
                completeMembership = true
            } else if let saved = await library.read(IndexedCollection.self, .collection, key: key) {
                collection = saved
                completeMembership = false
            } else { return }
            guard generation == loadGeneration, lease.valid, !Task.isCancelled, key == collectionKey else { return }
            if let id = source.albumID {
                guard let album = session?.albums.first(where: { $0.id == id }),
                      !album.shared || (album.updatedAt != nil && collection.revision == IndexedCollection.revision(album))
                else { return }
            }
            let ascending = source.albumID != nil ? albumOrder == "asc" : arrangement?.order == .oldestFirst
            let counts = collection.directory ?? collection.months.mapValues(\.count)
            directory = counts.filter { $0.value > 0 }.map { (id: $0.key, count: $0.value) }
                .sorted { ascending ? $0.id < $1.id : $0.id > $1.id }
            guard !directory.isEmpty || completeMembership ||
                (source.albumID != nil && canDeferCollectionRefresh && collection.directory?.isEmpty == true) else { return }
            localCollection = collection
        } else { return }
        sections = Self.catalogSections(directory)
        rebuildIndex()
        state = .loaded
        LaunchTrace.mark("catalog-directory")
        if let query = catalogSelection {
            LibraryIndexLog.event("catalog source=\(query.feed) railMonths=\(directory.count) tiles=\(directory.reduce(0) { $0 + $1.count })")
        } else if source.albumID != nil {
            LibraryIndexLog.event("catalog source=album months=\(directory.count) tiles=\(directory.reduce(0) { $0 + $1.count })")
        } else {
            LibraryIndexLog.event("catalog source=collection months=\(directory.count)")
        }
    }

    @discardableResult
    private func loadLocalSection(_ id: String, startingWith initial: [AssetItem] = []) -> Task<Void, Never> {
        if let task = localTasks[id] { return task }
        if let browser = session?.services.catalog?.launch.browser {
            guard let section = offlineSections[id] else { return Task {} }
            let generation = loadGeneration
            let task = Task { [weak self] in
                do {
                    var items: [AssetItem] = []
                    var offset = 0
                    let total = section.selection == nil ? section.members.count : section.count
                    while offset < total {
                        let size = min(LibraryIndexStore.localPageSize, total - offset)
                        let rows = try await browser.rows(section, offset: offset, limit: size)
                        guard browser.lease.valid, !Task.isCancelled, self?.loadGeneration == generation else { return }
                        items += rows.map(AssetItem.init(indexed:))
                        offset += size
                    }
                    guard let self, generation == loadGeneration, browser.lease.valid, !Task.isCancelled,
                          let slot = sections.firstIndex(where: { $0.id == id }) else { return }
                    // Leave a known month as placeholders until its membership is available.
                    guard total > 0 || section.count == 0 else { return }
                    sections[slot].assets = items
                    sections[slot].count = items.count
                    rebuildIndex()
                } catch {
                    if self?.loadGeneration == generation { self?.localTasks[id] = nil }
                }
            }
            localTasks[id] = task
            return task
        }
        guard let library = session?.services.libraryIndex else { return Task {} }
        let query = localSelection
        let collection = localCollection
        let ascending = source.albumID != nil ? albumOrder == "asc" : arrangement?.order == .oldestFirst
        let generation = loadGeneration
        let lease = library.lease
        let task = Task { [weak self] in
            guard let self else { return }
            if let tiles = restricted?.months[id], let card = LibraryCard(source: source) {
                guard generation == loadGeneration, lease.valid, !Task.isCancelled,
                      let session, let i = sections.firstIndex(where: { $0.id == id }) else { return }
                let visible = tiles.filter { !session.services.hiddenAssetIDs.contains($0.id) }
                let items = (ascending ? Array(visible.reversed()) : visible).map {
                    AssetItem(tile: $0, card: card, owner: library.owner)
                }
                sections[i].assets = items
                sections[i].count = items.count
                rebuildIndex()
                return
            }
            if let ids = collection?.months[id], !ids.isEmpty {
                guard let rows = try? await library.store.members(ascending ? Array(ids.reversed()) : ids, lease: lease),
                      generation == loadGeneration, lease.valid, !Task.isCancelled,
                      let session, let i = sections.firstIndex(where: { $0.id == id }) else { return }
                let items = rows.filter { !session.services.hiddenAssetIDs.contains($0.id) }.map(AssetItem.preview)
                guard !items.isEmpty else { return }
                sections[i].assets = items
                sections[i].count = items.count
                rebuildIndex()
                return
            }
            guard let query else { return }
            var rows = initial
            var seen = Set(initial.map(\.id))
            var needsPage = initial.isEmpty || initial.count == LibraryIndexStore.localPageSize
            while needsPage {
                guard let page = try? await library.store.localRows(query, month: id, offset: rows.count, lease: lease),
                      generation == loadGeneration, localSelection == query, lease.valid, !Task.isCancelled,
                      let session, let i = sections.firstIndex(where: { $0.id == id }) else { return }
                // A month can be replaced between pages. Never publish duplicate tile identities.
                guard page.allSatisfy({ seen.insert($0.id).inserted }) else { return }
                rows.append(contentsOf: page.map(AssetItem.preview))
                let lastPage = page.count < LibraryIndexStore.localPageSize
                if rows.count == page.count || lastPage {
                    let visible = rows.filter { !session.services.hiddenAssetIDs.contains($0.id) }
                    sections[i].assets = visible
                    sections[i].count = visible.count
                    rebuildIndex()
                }
                needsPage = !lastPage
            }
            if usesIndexedMonths, generation == loadGeneration, localSelection == query, lease.valid, !Task.isCancelled {
                await loadSection(id: id, verifying: query).value
            }
        }
        localTasks[id] = task
        return task
    }

    private func loadCatalog(_ browser: CatalogBrowser, generation: UUID) async {
        let directory = try? await browser.gridSections(source)
        guard generation == loadGeneration, browser.lease.valid, !Task.isCancelled else { return }
        guard let directory else {
            state = .failed(String(localized: "Reconnect to load this collection."))
            return
        }
        offlineSections = Dictionary(uniqueKeysWithValues: directory.map { ($0.id, $0) })
        sections = directory.map {
            GridSection(id: $0.id, title: $0.id.isEmpty || $0.id == "results" ? nil : ImmichDate.monthTitle($0.id), count: $0.count)
        }
        rebuildIndex()
        state = .loaded
        for section in directory.prefix(2) {
            guard generation == loadGeneration, browser.lease.valid, !Task.isCancelled else { return }
            await loadLocalSection(section.id).value
        }
    }

    private func performReload(options: GridArrangement?) async {
        guard let session else { return }
        let generation = loadGeneration
        isStale = false
        sortedSmartResults = nil
        cachedRuns.removeAll()
        searchResultsLoaded = 0
        assignedLocations = [:] // A new generation fetches locations confirmed before its requests.
        pageFailed = false
        sectionTasks.values.forEach { $0.cancel() }
        sectionTasks = [:]
        pageTask?.cancel()
        pageTask = nil
        loadAllTask?.cancel()
        loadAllTask = nil
        checkingLocations = false
        if sections.isEmpty, !showingCatalog { state = .loading }
        let changed = arrangement != nil && arrangement != options
        changeArrangement(to: options)
        cameraUploadMonths = []
        if changed, session.services.libraryIndex != nil, catalogSelection != nil {
            sections = []
            rebuildIndex()
        }
        if let catalog = session.services.catalog {
            await loadCatalog(catalog.launch.browser, generation: generation)
            return
        }
        if let library = session.services.libraryIndex { await restoreCatalog(library, generation: generation) }
        guard generation == loadGeneration, !Task.isCancelled else { return }
        if showingCatalog {
            for section in sections.prefix(2) {
                loadLocalSection(section.id, startingWith: section.assets ?? [])
            }
            let deferred = localCollection != nil && canDeferCollectionRefresh && session.services.deferringCatalogRefresh
            if deferred { LibraryIndexLog.event("refresh source=collection deferred=true") }
            if usesIndexedMonths || deferred {
                nextPage = nil
                if changed { revealArrangement() }
                return
            }
        }
        do {
            if arrangement?.sortBy == .dateAdded, libraryIndex == nil {
                await session.services.resolveVersion()
                guard generation == loadGeneration, !Task.isCancelled else { throw CancellationError() }
            }
            if let libraryIndex {
                try await reloadIndexed(libraryIndex, session: session, generation: generation)
            } else if let query = timelineQuery, !isPaged {
                let ticket = session.services.libraryIndex?.lease
                var buckets = try await source.albumID != nil
                    ? session.client.albumTimeBuckets(query, order: albumOrder)
                    : session.client.timeBuckets(query)
                try Task.checkCancellation()
                guard generation == loadGeneration else { return }
                session.services.catalogRefreshSucceeded()
                if case .explore(.map(let map)) = source {
                    buckets.removeAll { !map.includesMonth(start: ImmichDate.parse($0.timeBucket)) }
                }
                if let key = collectionKey, source.albumID == nil, let library = session.services.libraryIndex,
                   let ticket, ticket.valid, Set(buckets.map(\.timeBucket)).count == buckets.count {
                    let counts = Dictionary(uniqueKeysWithValues: buckets.map { ($0.timeBucket, $0.count) })
                    try? await library.store.updateDirectory(key: key, counts: counts, lease: ticket)
                    guard generation == loadGeneration, !Task.isCancelled, ticket.valid else { return }
                }
                let replacingPreview = showingCatalog
                endLocalRead()
                sections = buckets.map {
                    GridSection(id: $0.timeBucket, title: ImmichDate.monthTitle($0.timeBucket), count: $0.count)
                }
                rebuildIndex()
                state = .loaded
                if replacingPreview { reconcileCatalogSelection() }
                // Load the first screenful right away.
                for i in sections.indices.prefix(2) { ensureLoaded(i) }
                if arrangement?.hidesLocated == true { loadAllSections() }
            } else {
                if filtersByCameraMetadata, arrangement?.sortsByDateAdded(dateAdded) == true, var query = timelineQuery {
                    query.withPartners = false
                    let months = try await session.client.timeBuckets(query)
                    try Task.checkCancellation()
                    guard generation == loadGeneration else { return }
                    cameraUploadMonths = months.map(\.timeBucket)[...]
                }
                if !showingCatalog {
                    sections = []
                    rebuildIndex()
                }
                nextPage = .init(page: 1)
                try await fetchNextPage()
                guard generation == loadGeneration else { return }
                state = .loaded
            }
            if changed { revealArrangement() }
        } catch {
            guard generation == loadGeneration else { return }
            if error.isCancellation {
                if sections.isEmpty { state = .idle }
                return
            }
            session.handle(error)
            if canDeferCollectionRefresh, session.services.catalogRefreshFailed(error) {
                nextPage = nil
            }
            if showingCatalog {
                switch error {
                case ImmichError.unauthorized, ImmichError.http(403, _), ImmichError.http(404, _):
                    endLocalRead()
                    sections = []
                    rebuildIndex()
                    endSelection()
                    viewerID = nil
                default:
                    state = .loaded
                    return
                }
            }
            state = .failed(error.localizedDescription)
        }
    }

    /// Only a lease validated in this account session can produce interactive cells.
    private func restoreOpening(_ opening: [LibraryIndexStore.Opening], feed: LibraryIndexStore.Feed, hidden: Set<String>) {
        var result: [GridSection] = []
        for unit in opening {
            guard !unit.rows.contains(where: { hidden.contains($0.id) }) else { break }
            for row in unit.rows {
                let key = source == .library ? unit.key : row.taken.map(ImmichDate.monthKey) ?? "unknown"
                if result.last?.id != key {
                    result.append(GridSection(id: key, title: ImmichDate.monthTitle(key), count: 0,
                                              placeholders: unit.verified ? nil : [], assets: unit.verified ? [] : nil))
                }
                let i = result.count - 1
                let item = AssetItem(indexed: row)
                result[i].assets?.append(item)
                result[i].placeholders?.append(.init(date: feed.byUpload ? row.added : row.taken, ratio: item.gridRatio))
                result[i].count += 1
            }
        }
        guard !result.isEmpty else { return }
        sections = result
        rebuildIndex()
        state = .loaded
        LaunchTrace.mark("local-layout")
        LibraryIndexLog.event("restore source=\(feed) placeholders=\(totalCount - index.count) verified=\(index.count) railMonths=\(timelineRailSections.count)")
    }

    private func reloadIndexed(_ library: LibraryIndex, session: LibrarySession, generation: UUID) async throws {
        let started = ContinuousClock.now
        let lease = library.lease
        try checkRefresh(generation, lease)
        refreshingIndex = true
        nextPage = nil
        // Restore the saved order while capabilities are in flight. A server downgrade
        // can change the live order, so never publish a late mismatched disk read.
        let requested = LibraryIndexStore.Feed.timeline(arrangement ?? GridArrangement(), videos: source == .videos)
        LaunchTrace.mark("opening-request")
        let disk = Task {
            guard sections.isEmpty else { return }
            if source == .library, let directory = try? await library.store.railDirectory(requested, lease: lease) {
                guard generation == loadGeneration, lease.valid, !Task.isCancelled, sections.isEmpty else { return }
                openingMonths = directory
                if !directory.isEmpty { LaunchTrace.mark("local-rail") }
            }
            guard let opening = try? await library.store.opening(requested, lease: lease, allowLayoutPrefix: true) else {
                LibraryIndexLog.event("read source=\(requested) result=failed", issue: true)
                return
            }
            guard generation == loadGeneration, lease.valid, !Task.isCancelled, sections.isEmpty else { return }
            LaunchTrace.mark(opening.isEmpty ? "local-miss" : "local-read")
            restoreOpening(opening, feed: requested, hidden: session.services.hiddenAssetIDs)
        }
        defer {
            disk.cancel()
            if generation == loadGeneration {
                openingMonths = []
                refreshingIndex = false
            }
        }
        if requested.byUpload { await session.services.resolveVersion() }
        let feed = indexFeed
        do {
            try checkRefresh(generation, lease)
            if requested != feed { disk.cancel() }
            if source == .library {
                var visible = visibleKeys
                if let anchor = viewportAnchor { visible.insert(anchor.section) }
                for id in selection.union([viewerID, cursorID].compactMap({ $0 })) {
                    if let position = index[id] { visible.insert(sections[position.section].id) }
                }
                let refresh = try await library.refresh(feed, visible: visible, lease: lease)
                LaunchTrace.mark("opening-response")
                disk.cancel()
                try checkRefresh(generation, lease)
                let hidden = session.services.hiddenAssetIDs
                let old = Dictionary(uniqueKeysWithValues: sections.map { ($0.id, $0) })
                let updated = refresh.buckets.map { bucket -> GridSection in
                    let key = bucket.timeBucket
                    let items = refresh.months[key]?.items.filter { !hidden.contains($0.id) }
                    if let items, let previous = old[key], previous.assets == items { return previous }
                    return GridSection(id: key, title: ImmichDate.monthTitle(key), count: items?.count ?? bucket.count, assets: items)
                }
                try await replaceOpening(updated, generation: generation, lease: lease)
                LibraryIndexLog.event("refresh source=\(feed) railMonths=\(updated.count)")
                let counts = Dictionary(uniqueKeysWithValues: refresh.buckets.map { ($0.timeBucket, $0.count) })
                for i in sections.indices where i < 2 || visibleKeys.contains(sections[i].id) { ensureLoaded(i) }
                try? await library.store.publish(feed, units: refresh.units(excluding: hidden),
                                                 directory: refresh.complete ? counts : nil, started: started, lease: lease)
            } else {
                let first = try await library.videoPage(feed)
                let hidden = session.services.hiddenAssetIDs
                var page = first
                var updated: [GridSection] = []
                let depth = index.count
                var seen = Set<String>()
                var loaded = 0
                repeat {
                    let items = page.items.filter { seen.insert($0.id).inserted }
                    let prepared = try await PreparedVideoPage.make(from: items, appendingTo: updated, hidden: hidden)
                    try checkRefresh(generation, lease)
                    loaded += prepared.count
                    updated = prepared.sections
                    guard loaded == 0 || loaded < depth, let next = page.followingPage else { break }
                    page = try await session.client.metadataSearch(type: .video, visibility: "timeline", order: feed.videoOrder, page: next)
                } while true
                disk.cancel()
                try await replaceOpening(updated, generation: generation, lease: lease)
                nextPage = page.followingPage
                await library.saveVideos(first.items, feed: feed, hidden: hidden, started: started, lease: lease)
            }
        } catch {
            if lease.valid, !error.isCancellation { LibraryIndexLog.event("refresh source=\(feed) phase=failed", issue: true) }
            guard generation == loadGeneration else { throw CancellationError() }
            let denied: Bool
            switch error {
            case ImmichError.unauthorized, ImmichError.http(403, _): denied = true
            default: denied = false
            }
            if denied || sections.contains(where: { $0.placeholders != nil }) {
                sections = []
                rebuildIndex()
                selection = []
                viewerID = nil
            }
            if denied { library.invalidate() }
            if !lease.valid { markStale() }
            throw error
        }
    }

    private func checkRefresh(_ generation: UUID, _ lease: IndexLease) throws {
        guard generation == loadGeneration, lease.valid, !Task.isCancelled else { throw CancellationError() }
    }

    private func replaceOpening(_ updated: [GridSection], generation: UUID, lease: IndexLease) async throws {
        try checkRefresh(generation, lease)
        let survivors = Set(updated.flatMap { $0.assets?.map(\.id) ?? [] })
        // A summary-only month has no new membership evidence. Only confirmed removals interrupt gestures.
        if !index.isEmpty, (indexScrolling || indexTransition), !hasConfirmedRemoval(in: updated, survivors: survivors) {
            await withTaskCancellationHandler {
                await withCheckedContinuation {
                    waitingRefresh = $0
                    if Task.isCancelled { resumeIndexRefresh(force: true) }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    if self?.loadGeneration == generation { self?.resumeIndexRefresh(force: true) }
                }
            }
            try checkRefresh(generation, lease)
        }
        if let measuredAnchor, index[measuredAnchor.asset] != nil, timelineViewport?.offset != nil {
            if let target = survivingAnchor(measuredAnchor.asset, in: survivors) {
                restoration = Restoration(asset: target, frame: measuredAnchor.frame)
            }
        }
        endLocalRead()
        openingMonths = []
        sections = updated
        rebuildIndex()
        reconcileCatalogSelection()
        refreshingIndex = false
        state = .loaded
        LaunchTrace.mark("live-layout")
    }

    /// A live month can replace an open cached photo even when its count has not changed.
    private func reconcileCatalogSelection() {
        if selection.contains(where: { index[$0] == nil }) { selection = selection.filter { index[$0] != nil } }
        if let viewerID, index[viewerID] == nil { self.viewerID = nil }
        if let cursorID, index[cursorID] == nil { self.cursorID = nil }
        if let anchorID, index[anchorID] == nil { self.anchorID = nil }
    }

    private func hasConfirmedRemoval(in updated: [GridSection], survivors: Set<String>) -> Bool {
        let unchecked = Set(updated.lazy.filter { $0.assets == nil && $0.count > 0 }.map(\.id))
        return sections.contains { section in
            !unchecked.contains(section.id) && section.assets?.contains { !survivors.contains($0.id) } == true
        }
    }

    private func survivingAnchor(_ id: String, in survivors: Set<String>) -> String? {
        if survivors.contains(id) { return id }
        var previous: String?
        var passedAnchor = false
        for section in sections {
            for item in section.assets ?? [] {
                if item.id == id { passedAnchor = true }
                if survivors.contains(item.id) {
                    if passedAnchor { return item.id }
                    previous = item.id
                }
            }
        }
        return previous
    }

    /// Called as cells scroll into view.
    func cellAppeared(section: Int, item: Int) {
        if showingCatalog, sections.indices.contains(section) {
            ensureLoaded(section)
            if item >= sections[section].count - 30 { ensureLoaded(section + 1) }
            return
        }
        guard !refreshingIndex else { return }
        // The cell's section offset can outlive a month removed or reloaded since it was laid out.
        guard sections.indices.contains(section) else { return }
        if isPaged {
            if section == sections.count - 1, item >= sections[section].count - 60 { loadNextPage() }
        } else {
            ensureLoaded(section)
            if item > sections[section].count - 30 { ensureLoaded(section + 1) }
        }
    }

    func ensureLoaded(_ section: Int) {
        guard sections.indices.contains(section), sections[section].assets == nil else { return }
        _ = loadSection(id: sections[section].id)
    }

    @discardableResult
    private func loadSection(id: String, verifying filter: LibraryIndexStore.Selection? = nil) -> Task<Void, Never> {
        if showingCatalog, filter == nil { return loadLocalSection(id) }
        if refreshingIndex { return Task {} }
        if let task = sectionTasks[id] { return task }
        let generation = loadGeneration
        let task = Task { [weak self] in
            guard let self, let session else { return }
            let owned = filter.map { _ in
                (self.arrangement ?? GridArrangement()).applied(to: TimelineQuery(withPartners: false), dateAdded: self.dateAdded)
            }
            guard let query = owned ?? timelineQuery else { return }
            do {
                let includingLocked = source == .locked
                let items: [AssetItem]
                if let filter, let library = session.services.libraryIndex {
                    let lease = library.lease
                    let columns = try await session.client.timeBucket(id, query)
                    let month = try await LibraryIndex.Month.decode(columns, key: id, owner: session.user?.id ?? "")
                    try checkRefresh(generation, lease)
                    guard localSelection == filter, let local = sections.first(where: { $0.id == id }) else { return }
                    let cameraIDs = filter.camera ? Set(local.assets?.map(\.id) ?? []) : nil
                    items = month.items.filter { item in
                        item.ownerId == session.user?.id && item.visibility == "timeline"
                            && (!filter.favorites || item.isFavorite)
                            && (filter.videos == nil || filter.videos == item.isVideo)
                            && (cameraIDs?.contains(item.id) ?? true)
                    }
                } else if let libraryIndex, let section = sections.first(where: { $0.id == id }) {
                    let lease = libraryIndex.lease
                    let feed = indexFeed
                    // Later scrolls can use the same catalog while the exact shared month is in flight.
                    if let query = catalogSelection,
                       let saved = try? await libraryIndex.store.localRows(query, month: id, lease: lease),
                       saved.count == section.count, !saved.isEmpty, lease.valid, !Task.isCancelled,
                       generation == loadGeneration, let i = sections.firstIndex(where: { $0.id == id }),
                       !saved.contains(where: { session.services.hiddenAssetIDs.contains($0.id) }) {
                        sections[i].assets = saved.map(AssetItem.preview)
                        rebuildIndex()
                    }
                    let month = try await libraryIndex.visitedMonth(id, feed: feed, expected: section.count, lease: lease)
                    guard generation == loadGeneration, lease.valid, !Task.isCancelled else { throw CancellationError() }
                    items = month.items
                    let hidden = session.services.hiddenAssetIDs
                    let unit = items.contains { hidden.contains($0.id) } ? LibraryIndexStore.Unit(key: id, rows: nil) : month.unit
                    try? await libraryIndex.store.publish(feed, units: [unit], lease: lease)
                    guard lease.valid else { throw CancellationError() }
                } else {
                    let ticket = session.services.libraryIndex?.lease
                    let columns = try await source.albumID != nil
                        ? session.client.albumTimeBucket(id, query, order: albumOrder)
                        : session.client.timeBucket(id, query)
                    items = await Task.detached { AssetItem.from(columns, includingLocked: includingLocked) }.value
                    if let key = collectionKey, source.albumID == nil, let library = session.services.libraryIndex,
                       let ticket, ticket.valid, let owner = session.user?.id, generation == loadGeneration,
                       !Task.isCancelled {
                        let ids = items.filter {
                            $0.ownerId == owner && $0.visibility == "timeline" && !$0.isTrashed &&
                                !session.services.hiddenAssetIDs.contains($0.id)
                        }.map(\.id)
                        let descending = arrangement?.order == .oldestFirst ? Array(ids.reversed()) : ids
                        try? await library.store.updateCollection(key: key, month: id, ids: descending, lease: ticket)
                    }
                }
                try Task.checkCancellation()
                guard generation == loadGeneration,
                      let i = sections.firstIndex(where: { $0.id == id }) else { return }
                let commit = MimichPerformanceTrace.startWork(in: session.macWindow)
                var assets = items.filter { self.source != .geolocation || (session.user?.id != nil && $0.ownerId == session.user?.id) }
                if !includingLocked { assets.removeAll { session.services.hiddenAssetIDs.contains($0.id) } }
                // Another window may have assigned a location after this request began.
                for i in assets.indices {
                    if let location = assignedLocations[assets[i].id] {
                        assets[i].latitude = location.latitude
                        assets[i].longitude = location.longitude
                        assets[i].city = nil
                        assets[i].country = nil
                    }
                }
                if case .explore(.map(let query)) = source { assets.removeAll { !query.includes($0.date) } }
                if arrangement?.hidesLocated == true { assets.removeAll(where: \.hasLocation) }
                let replacingPreview = sections[i].assets?.first?.provisional == true
                sections[i].assets = assets
                sections[i].count = assets.count
                rebuildIndex()
                if replacingPreview { reconcileCatalogSelection() }
                MimichPerformanceTrace.sectionCommitted(commit, items: assets.count)
            } catch {
                guard generation == loadGeneration else { return }
                if let i = sections.firstIndex(where: { $0.id == id }), sections[i].assets?.first?.provisional == true {
                    switch error {
                    case ImmichError.unauthorized, ImmichError.http(403, _), ImmichError.http(404, _):
                        sections[i].assets = nil
                        rebuildIndex()
                        reconcileCatalogSelection()
                    default: break
                    }
                }
                sectionTasks[id] = nil // allow retry on next appearance or location check
                if !error.isCancellation { session.handle(error) }
            }
        }
        sectionTasks[id] = task
        return task
    }

    /// Assign Location: without located items most months are empty or nearly so. Loading every month,
    /// one at a time, finds the items that are left and makes the item count true. A month that fails
    /// stays unloaded and is counted by `uncheckedLocationMonths` instead of passing as checked.
    private func loadAllSections() {
        let generation = loadGeneration
        let ids = sections.map(\.id)
        checkingLocations = true
        loadAllTask = Task { [weak self] in
            for id in ids {
                guard let self, generation == loadGeneration, !Task.isCancelled else { return }
                await loadSection(id: id).value
            }
            guard let self, generation == loadGeneration else { return }
            checkingLocations = false
        }
    }

    /// Assign Location: checks the months that failed again, keeping the ones already checked.
    func retryLocationCheck() {
        guard arrangement?.hidesLocated == true, state == .loaded, !checkingLocations, !isPaged else { return }
        loadAllSections()
    }

    private func loadNextPage() {
        guard !pageFailed, pageTask == nil, nextPage != nil else { return }
        let generation = loadGeneration
        pageTask = Task { [weak self] in
            guard let self else { return }
            do { try await fetchNextPage() }
            catch { if generation == loadGeneration, !error.isCancellation { pageFailed = true; report(error) } }
            if generation == loadGeneration { pageTask = nil }
        }
    }

    private func fetchNextPage() async throws {
        try Task.checkCancellation()
        guard let session, let page = nextPage else { return }
        let generation = loadGeneration
        let ticket = session.services.libraryIndex?.lease
        if filtersByCameraMetadata, arrangement?.sortsByDateAdded(dateAdded) == true {
            while let month = cameraUploadMonths.first {
                let items = try await Self.cameraUploads(in: month, client: session.client, version: session.version,
                                                         order: arrangement?.order ?? .newestFirst)
                try Task.checkCancellation()
                guard generation == loadGeneration, cameraUploadMonths.first == month else { return }
                cameraUploadMonths.removeFirst()
                if showingCatalog { endLocalRead() }
                let visible = items.filter { !session.services.hiddenAssetIDs.contains($0.id) }
                if !visible.isEmpty {
                    append(visible, byDateAdded: true)
                    break
                }
            }
            if cameraUploadMonths.isEmpty { nextPage = nil }
            return
        }
        if source == .videos {
            if let videoPageTask {
                try await videoPageTask.value
            } else {
                // Grid cells and viewer navigation can reach the same page while it is being prepared.
                let task = Task {
                    defer { if generation == loadGeneration { videoPageTask = nil } }
                    try await fetchVideoPages(in: session, startingAt: page, generation: generation)
                }
                videoPageTask = task
                try await task.value
            }
            try Task.checkCancellation()
            return
        }
        let result: SearchResponse.Assets
        switch source {
        case _ where filtersByCameraMetadata:
            result = try await session.client.searchRecentCameraAssets(
                page: page, type: arrangement?.assetType.flatMap(AssetType.init),
                order: (arrangement?.order ?? .newestFirst).rawValue, serverVersion: session.version)
        case _ where searchesTimeline:
            // Photos or videos only on a timeline page: the timeline API has no type filter, search does.
            guard let query = source.timelineQuery, let arrangement else { return }
            result = try await session.client.metadataSearch(
                type: arrangement.mediaType == .videos ? .video : .image, visibility: query.visibility,
                isFavorite: query.isFavorite ?? arrangement.isFavorite, personIds: query.personId.map { [$0] },
                tagIds: query.tagId.map { [$0] }, order: arrangement.order.rawValue, page: page)
        case .largeFiles:
            let assets = try await session.client.assetsLargeFiles(type: arrangement?.assetType, isFavorite: arrangement?.isFavorite, serverVersion: session.version)
            try Task.checkCancellation()
            guard generation == loadGeneration else { throw CancellationError() }
            nextPage = nil
            append(assets.filter { $0.visibility != "locked" }.map(AssetItem.init))
            return
        case .search(let text):
            if session.features.smartSearch {
                result = try await session.client.smartSearch(text, page: page.page ?? 1)
            } else {
                result = try await session.client.metadataSearch(fileName: text, page: page)
            }
        case .filteredSearch(let query):
            result = try await session.client.advancedSearch(query, smartEnabled: session.features.smartSearch, page: page) { [weak self] count in
                guard self?.loadGeneration == generation else { return }
                self?.searchResultsLoaded = count
            }
        case .explore(let source):
            result = try await session.client.exploreAssets(source, page: page)
            if case .folder = source { session.services.catalogRefreshSucceeded() }
        default:
            return
        }
        try Task.checkCancellation()
        guard generation == loadGeneration else { throw CancellationError() }
        let replacingPreview = showingCatalog
        if replacingPreview {
            endLocalRead()
            sections = []
            rebuildIndex()
        }
        let commit = MimichPerformanceTrace.startWork(in: session.macWindow)
        nextPage = result.followingPage
        // Search without a visibility also finds Live Photos' hidden video parts.
        let keepsLocked = source == .locked
        let visibleItems = result.items.filter {
            $0.visibility != "hidden"
                && (keepsLocked || ($0.visibility != "locked" && !session.services.hiddenAssetIDs.contains($0.id)))
        }
        if case .filteredSearch(let query) = source, query.mode == .context, session.features.smartSearch,
           !query.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           query.sort != .automatic, result.nextPage == nil, result.nextCursor == nil {
            sortedSmartResults = visibleItems
        }
        append(visibleItems.map(AssetItem.init))
        if replacingPreview { reconcileCatalogSelection() }
        MimichPerformanceTrace.sectionCommitted(commit, items: visibleItems.count)
        if case .explore(.folder) = source, nextPage == nil, let key = collectionKey,
           let library = session.services.libraryIndex, let ticket, ticket.valid {
            let owned = visibleItems.filter { $0.ownerId == library.owner && $0.visibility == "timeline" && !$0.isTrashed }
            let months = Dictionary(grouping: owned) { ImmichDate.parse($0.fileCreatedAt).map(ImmichDate.monthKey) ?? "unknown" }
            await library.write(IndexedCollection(months: months.mapValues { $0.map(\.id) }), .collection,
                                key: key, lease: ticket)
        }
        // Any fully filtered page must advance, since it has no cells to trigger pagination.
        if visibleItems.isEmpty, nextPage != nil {
            try await fetchNextPage()
        }
    }

    private func fetchVideoPages(in session: LibrarySession, startingAt page: ImmichClient.SearchPage, generation: UUID) async throws {
        var requestPage = page
        repeat {
            try Task.checkCancellation()
            guard generation == loadGeneration else { throw CancellationError() }
            // Live Photo motion components are hidden and have no standalone thumbnails.
            let result = try await session.client.metadataSearch(type: .video, visibility: "timeline", isFavorite: arrangement?.isFavorite,
                                                                 order: (arrangement?.order ?? .newestFirst).rawValue, page: requestPage)
            let replacingPreview = showingCatalog
            if replacingPreview {
                guard generation == loadGeneration, !Task.isCancelled else { throw CancellationError() }
                endLocalRead()
                sections = []
                rebuildIndex()
            }
            let count = try await publishVideoPage(result, in: session, generation: generation)
            if replacingPreview { reconcileCatalogSelection() }
            // A fully filtered page has no cells to request the next one.
            guard count == 0, let nextPage else { return }
            requestPage = nextPage
        } while true
    }

    private func publishVideoPage(_ result: SearchResponse.Assets, in session: LibrarySession, generation: UUID) async throws -> Int {
        while generation == loadGeneration {
            try Task.checkCancellation()
            let revision = sectionsRevision
            let hidden = session.services.hiddenAssetIDs
            let fresh = result.items.filter { index[$0.id] == nil }
            let prepared = try await PreparedVideoPage.make(from: fresh, appendingTo: sections, hidden: hidden)
            try Task.checkCancellation()
            guard generation == loadGeneration else { throw CancellationError() }
            // Keep edits made during prep, and never republish a newly locked asset.
            guard revision == sectionsRevision, hidden == session.services.hiddenAssetIDs else { continue }

            let commit = MimichPerformanceTrace.startWork(in: session.macWindow)
            nextPage = result.followingPage
            if !prepared.positions.isEmpty {
                index.merge(prepared.positions) { _, new in new }
                sections = prepared.sections
            }
            MimichPerformanceTrace.sectionCommitted(commit, items: prepared.count)
            return prepared.count
        }
        throw CancellationError()
    }

    private struct PreparedVideoPage: Sendable {
        var sections: [GridSection]
        var positions: [String: (section: Int, item: Int)] = [:]
        var count = 0

        @concurrent static func make(from responses: [AssetResponse], appendingTo snapshot: [GridSection],
                                     hidden: Set<String>) async throws -> PreparedVideoPage {
            try PreparedVideoPage(responses, appendingTo: snapshot, hidden: hidden)
        }

        init(_ responses: [AssetResponse], appendingTo snapshot: [GridSection], hidden: Set<String>) throws {
            sections = snapshot
            positions.reserveCapacity(responses.count)
            for response in responses where positions[response.id] == nil && !response.isTrashed && response.visibility != "archive" &&
                response.visibility != "hidden" && response.visibility != "locked" && !hidden.contains(response.id) {
                try Task.checkCancellation()
                let asset = AssetItem(response)
                let key = asset.date.map(ImmichDate.monthKey) ?? "unknown"
                if sections.last?.id != key {
                    sections.append(GridSection(id: key, title: ImmichDate.monthTitle(key), count: 0, assets: []))
                }
                let section = sections.count - 1
                positions[asset.id] = (section, sections[section].count)
                sections[section].assets!.append(asset)
                sections[section].count += 1
                count += 1
            }
        }
    }

    /// Appends paged results. Search keeps the requested order in one section;
    /// other paged sources are grouped by month like the timeline.
    // Metadata search can filter by upload time but only orders by capture time.
    // Finish one UTC month before publishing it so page boundaries cannot reorder photos.
    @concurrent static func cameraUploads(in month: String, client: ImmichClient, version: ServerVersion?,
                                          order: GridOrder) async throws -> [AssetItem] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard let start = ImmichDate.parse(String(month.prefix(7)) + "-01"),
              let end = calendar.date(byAdding: .month, value: 1, to: start) else { throw URLError(.cannotParseResponse) }
        let range = start..<end
        var page: ImmichClient.SearchPage? = .init(page: 1)
        var items: [(date: Date, asset: AssetItem)] = []
        while let current = page {
            try Task.checkCancellation()
            let result = try await client.searchRecentCameraAssets(page: current, order: order.rawValue,
                                                                    created: range, serverVersion: version)
            for response in result.items {
                let item = AssetItem(response)
                guard let date = item.addedDate else { throw URLError(.cannotParseResponse) }
                // Legacy createdBefore is inclusive. Midnight belongs to the next month.
                if range.contains(date) { items.append((date, item)) }
            }
            page = result.followingPage
        }
        try Task.checkCancellation()
        items.sort {
            let lhs = ($0.date, $0.asset.id)
            let rhs = ($1.date, $1.asset.id)
            return order == .oldestFirst ? lhs < rhs : lhs > rhs
        }
        return items.map(\.asset)
    }

    private func append(_ items: [AssetItem], byDateAdded: Bool = false) {
        let hidden = session?.services.hiddenAssetIDs ?? []
        let items = source == .locked || hidden.isEmpty ? items : items.filter { !hidden.contains($0.id) }
        guard !items.isEmpty else { return }
        if !showsSectionHeaders {
            if sections.isEmpty { sections = [GridSection(id: "results", title: nil, count: 0, assets: [])] }
            sections[0].assets!.append(contentsOf: items)
            sections[0].count = sections[0].assets!.count
        } else {
            for item in items {
                let key = (byDateAdded ? item.addedDate : item.date).map(ImmichDate.monthKey) ?? "unknown"
                if sections.last?.id != key {
                    sections.append(GridSection(id: key, title: ImmichDate.monthTitle(key), count: 0, assets: []))
                }
                sections[sections.count - 1].assets!.append(item)
                sections[sections.count - 1].count += 1
            }
        }
        rebuildIndex()
    }

    private func rebuildIndex() {
        var index: [String: (Int, Int)] = [:]
        for (s, section) in sections.enumerated() {
            for (i, asset) in (section.assets ?? []).enumerated() { index[asset.id] = (s, i) }
        }
        self.index = index
        if let focusedID, index[focusedID] == nil { endSelection() }
    }

    // MARK: Viewer navigation

    func neighbor(of id: String, delta: Int) async -> AssetItem? {
        guard let pos = index[id] else { return nil }
        let generation = loadGeneration
        var s = pos.section
        var i = pos.item + delta
        while sections.indices.contains(s) {
            let sectionID = sections[s].id
            if sections[s].assets == nil {
                await loadSection(id: sectionID).value
                guard generation == loadGeneration, !Task.isCancelled, index[id] != nil,
                      let current = sections.firstIndex(where: { $0.id == sectionID }) else { return nil }
                s = current
            }
            let count = sections[s].assets?.count ?? 0
            if i < 0 {
                s -= 1
                guard sections.indices.contains(s) else { return nil }
                let previousID = sections[s].id
                if sections[s].assets == nil {
                    await loadSection(id: previousID).value
                    guard generation == loadGeneration, !Task.isCancelled, index[id] != nil,
                          let current = sections.firstIndex(where: { $0.id == previousID }) else { return nil }
                    s = current
                }
                i = (sections[s].assets?.count ?? 0) - 1
            } else if i >= count {
                if isPaged, s == sections.count - 1, nextPage != nil, !pageFailed {
                    do { try await fetchNextPage() }
                    catch {
                        guard generation == loadGeneration, !Task.isCancelled else { return nil }
                        if !error.isCancellation { pageFailed = true; report(error) }
                        return nil
                    }
                    guard generation == loadGeneration, !Task.isCancelled, index[id] != nil,
                          let current = sections.firstIndex(where: { $0.id == sectionID }) else { return nil }
                    s = current
                    continue
                }
                s += 1
                i = 0
            } else {
                return sections[s].assets?[i]
            }
        }
        return nil
    }

    // MARK: Selection

    func selectMemory(_ id: String) {
        endSelection()
        selectedMemoryID = id
    }

    func focus(_ id: String) {
        keyboardMoveGeneration = UUID()
        focusedID = id
        selection = []
        anchorID = id
        cursorID = id
    }

    func toggleSelection(_ id: String) {
        keyboardMoveGeneration = UUID()
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        anchorID = id
        cursorID = id
    }

    func click(_ id: String, flags: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        if flags.contains(.command) {
            // Finder-style extension includes the initial click. A badge toggles only its own tile.
            if let focusedID, focusedID != id { selection.insert(focusedID) }
            toggleSelection(id)
        } else if flags.contains(.shift), let anchor = anchorID ?? cursorID ?? orderedSelection.first, index[anchor] != nil {
            selection = range(from: anchor, to: id)
            anchorID = anchor
            cursorID = id
        } else {
            focus(id)
        }
    }

    func finishMarquee() {
        if selection.isEmpty { endSelection(); return }
        anchorID = orderedSelection.first
        cursorID = anchorID
    }

    /// Every item from one to the other, in the grid's order, both included.
    private func range(from first: String, to last: String) -> Set<String> {
        guard let a = index[first], let b = index[last] else { return [last] }
        let (from, to) = (a.section, a.item) < (b.section, b.item) ? (a, b) : (b, a)
        var ids: Set<String> = []
        for s in from.section...to.section {
            guard let assets = sections[s].assets else { continue }
            let start = s == from.section ? from.item : 0
            let end = s == to.section ? to.item : assets.count - 1
            if start <= end { ids.formUnion(assets[start...end].map(\.id)) }
        }
        return ids
    }

    var orderedSelection: [String] {
        selection.compactMap { id in index[id].map { (id, $0) } }
            .sorted { ($0.1.section, $0.1.item) < ($1.1.section, $1.1.item) }.map(\.0)
    }

    // MARK: Keyboard

    /// The item the arrow keys move from: the last one clicked or reached, as in Photos and Finder.
    @ObservationIgnored private var cursorID: String?
    @ObservationIgnored private var keyboardMoveGeneration = UUID()
    /// How many items a row of the grid holds, set by the grid from its width.
    @ObservationIgnored var columns = 1
    @ObservationIgnored var gallery: JustifiedGallery?
    /// The grid's visible height, a row's and a month header's, set by the grid, for Page Up and Page Down.
    struct PageMetrics: Equatable {
        var height: CGFloat = 0
        var row: CGFloat = 0
        var header: CGFloat = 0
    }
    @ObservationIgnored var page = PageMetrics()
    /// The item the arrow keys reached, for the grid to scroll to.
    var keyboardScrollTarget: String?
    /// Whether a page header above the photos (an album's, a person's) is in view: while it is, it names the page
    /// and the toolbar doesn't repeat it.
    var headerInView = true
    /// Counts removals, so the grid animates the photos into their new places.
    private(set) var removals = 0
    /// The months of the photos in view, for the window's subtitle as in Photos.
    private(set) var visibleMonths: String?
    private(set) var visibleSectionID: String?

    func showing(sections ids: some Sequence<String>) {
        let keys = Set(ids)
        visibleKeys = keys
        if let first = sections.first(where: { keys.contains($0.id) }) {
            visibleSectionID = first.id
        }
        let months = showsSectionHeaders ? ImmichDate.monthRange(keys) : nil
        if months != visibleMonths { visibleMonths = months }
    }

    enum Move {
        case left, right, up, down
        /// A page of rows: Page Up and Page Down, or Option with the up and down arrows.
        case pageUp, pageDown
        /// The first or last item: Home and End, or Command with the up and down arrows.
        case first, last

        var isBackward: Bool { [.left, .up, .pageUp, .first].contains(self) }
    }

    /// Arrow keys move focus. Shift extends an explicit selection from the anchor.
    func move(_ direction: Move, extending: Bool) async {
        let request = UUID(), generation = loadGeneration
        keyboardMoveGeneration = request
        let start = focusedID ?? cursorID.flatMap { selection.contains($0) && index[$0] != nil ? $0 : nil }
            ?? (direction.isBackward ? orderedSelection.first : orderedSelection.last)
        guard let start else {
            // Nothing selected: the first item, as Photos does, or the last one for End.
            guard let target = await edgeItem(last: direction == .last), !Task.isCancelled,
                  generation == loadGeneration, request == keyboardMoveGeneration, index[target] != nil else { return }
            focus(target)
            keyboardScrollTarget = target
            return
        }
        guard let target = await self.target(from: start, direction), !Task.isCancelled,
              generation == loadGeneration, request == keyboardMoveGeneration,
              index[start] != nil, index[target] != nil else { return }
        if extending {
            let anchor = anchorID.flatMap { index[$0] != nil ? $0 : nil } ?? start
            // Every month in between, so the range holds all of their items.
            guard await loadSections(between: anchor, and: target, request: request) else { return }
            cursorID = target
            anchorID = anchor
            selection = range(from: anchor, to: target)
        } else {
            focus(target)
        }
        keyboardScrollTarget = target
    }

    /// Loads the months from one item to another, both still in the grid, unless the load or the move is
    /// replaced, or a month fails to load.
    private func loadSections(between a: String, and b: String, request: UUID) async -> Bool {
        let generation = loadGeneration
        while let pa = index[a], let pb = index[b] {
            let span = min(pa.section, pb.section)...max(pa.section, pb.section)
            guard let s = span.first(where: { sections[$0].assets == nil && shownCount(sections[$0]) > 0 }) else { return true }
            let sectionID = sections[s].id
            await loadSection(id: sectionID).value
            guard generation == loadGeneration, request == keyboardMoveGeneration, !Task.isCancelled,
                  sections.first(where: { $0.id == sectionID })?.assets != nil else { return false }
        }
        return false
    }

    /// The range under one pinned header. A shared day row still has just one column origin.
    private func gridRange(section: Int, item: Int) -> Range<Int> {
        if source.supportsDateGrouping, timelineMode == .days {
            let groups = dateGroups(for: .days, columns: columns)
            for group in groups {
                if let slice = group.slices.first(where: { $0.section == section && $0.indices.contains(item) }) {
                    return slice.indices
                }
            }
        }
        return 0..<(sections[section].assets?.count ?? 0)
    }

    /// Move across months for left and right, by visible row for up and down.
    private func target(from id: String, _ direction: Move) async -> String? {
        let generation = loadGeneration
        switch direction {
        case .first: return await edgeItem(last: false)
        case .last: return await edgeItem(last: true)
        case .pageUp, .pageDown:
            // Row by row, so a page crosses months as the arrows do, and stops at either end: as many rows, and
            // the month headers crossed, as the grid's height holds, at least one.
            var current = id, room = page.height
            while let next = await target(from: current, direction == .pageUp ? .up : .down),
                  generation == loadGeneration, !Task.isCancelled,
                  let from = index[current], let to = index[next] {
                let crossesHeader: Bool
                let pitch: CGFloat
                if let gallery, let destination = galleryRow(section: to.section, item: to.item, gallery: gallery) {
                    crossesHeader = !destination.group.slices.contains { $0.section == from.section && $0.indices.contains(from.item) }
                    pitch = destination.row.height + gallery.spacing
                } else {
                    crossesHeader = from.section != to.section || !gridRange(section: from.section, item: from.item).contains(to.item)
                    pitch = page.row
                }
                let height = pitch + (showsSectionHeaders && crossesHeader ? page.header : 0)
                if current != id && height > room { break }
                room -= height
                current = next
            }
            return current == id ? nil : current
        case .left: return await neighbor(of: id, delta: -1)?.id
        case .right: return await neighbor(of: id, delta: 1)?.id
        case .up, .down:
            guard let pos = index[id] else { return nil }
            if let gallery {
                guard let current = galleryRow(section: pos.section, item: pos.item, gallery: gallery) else { return nil }
                let tiles = gallery.tiles(in: current.row, days: current.group.days, ratio: aspectRatio)
                let x = tiles[pos.item - current.row.indices.lowerBound].frame.midX
                let edge = direction == .up ? current.row.indices.lowerBound : current.row.indices.upperBound - 1
                guard let edgeID = asset(pos.section, edge)?.id,
                      let next = await neighbor(of: edgeID, delta: direction == .up ? -1 : 1),
                      let target = index[next.id],
                      let adjacent = galleryRow(section: target.section, item: target.item, gallery: gallery) else { return nil }
                let candidates = gallery.tiles(in: adjacent.row, days: adjacent.group.days, ratio: aspectRatio)
                let closest = candidates.min { abs($0.frame.midX - x) < abs($1.frame.midX - x) }
                return closest.flatMap { asset(target.section, $0.index)?.id }
            }
            let range = gridRange(section: pos.section, item: pos.item)
            let width = max(1, columns), column = (pos.item - range.lowerBound) % width
            let count = sections[pos.section].assets?.count ?? 0
            if direction == .down {
                let start = min(pos.item - column + width, range.upperBound)
                if start < count {
                    let next = gridRange(section: pos.section, item: start)
                    return asset(pos.section, min(start + column, next.upperBound - 1))?.id
                }
                var s = pos.section + 1
                while sections.indices.contains(s) {
                    let sectionID = sections[s].id
                    if sections[s].assets == nil {
                        await loadSection(id: sectionID).value
                        guard generation == loadGeneration, !Task.isCancelled, index[id] != nil,
                              let current = sections.firstIndex(where: { $0.id == sectionID }) else { return nil }
                        s = current
                    }
                    if let assets = sections[s].assets, !assets.isEmpty {
                        let first = gridRange(section: s, item: 0)
                        return assets[min(column, first.upperBound - 1)].id
                    }
                    s += 1
                }
            } else {
                if pos.item - width >= range.lowerBound { return asset(pos.section, pos.item - width)?.id }
                if range.lowerBound > 0 {
                    let previous = gridRange(section: pos.section, item: range.lowerBound - 1)
                    return asset(pos.section, lastRowItem(in: previous, column: column))?.id
                }
                var s = pos.section - 1
                while sections.indices.contains(s) {
                    let sectionID = sections[s].id
                    if sections[s].assets == nil {
                        await loadSection(id: sectionID).value
                        guard generation == loadGeneration, !Task.isCancelled, index[id] != nil,
                              let current = sections.firstIndex(where: { $0.id == sectionID }) else { return nil }
                        s = current
                    }
                    if let assets = sections[s].assets, !assets.isEmpty {
                        let last = gridRange(section: s, item: assets.count - 1)
                        return assets[lastRowItem(in: last, column: column)].id
                    }
                    s -= 1
                }
            }
            return nil
        }
    }

    private func lastRowItem(in range: Range<Int>, column: Int) -> Int {
        let width = max(1, columns)
        let start = range.lowerBound + (range.count - 1) / width * width
        return min(start + column, range.upperBound - 1)
    }

    /// The grid's first or last item, loading its month, or a paged source's remaining pages, if needed. Stops if
    /// a load fails, or the load or the move is replaced.
    private func edgeItem(last: Bool) async -> String? {
        let generation = loadGeneration, request = keyboardMoveGeneration
        func current() -> Bool { generation == loadGeneration && request == keyboardMoveGeneration && !Task.isCancelled }
        if last, isPaged {
            while nextPage != nil, !pageFailed {
                let loaded = sections.reduce(0) { $0 + ($1.assets?.count ?? 0) }
                if let pageTask {
                    await pageTask.value
                } else {
                    do { try await fetchNextPage() } catch {
                        if current(), !error.isCancellation { pageFailed = true; report(error) }
                        return nil
                    }
                }
                guard current() else { return nil }
                // A page that added nothing, or a load that ended without one: no further to go.
                if sections.reduce(0, { $0 + ($1.assets?.count ?? 0) }) == loaded { break }
            }
        }
        var s = last ? sections.count - 1 : 0
        while sections.indices.contains(s) {
            let sectionID = sections[s].id
            // Months a filter hides until they load (Assign Location) aren't in the grid.
            if sections[s].assets == nil, shownCount(sections[s]) > 0 {
                await loadSection(id: sectionID).value
                guard current(), let i = sections.firstIndex(where: { $0.id == sectionID }) else { return nil }
                // A month that failed to load: don't skip past it to the wrong end.
                guard sections[i].assets != nil else { return nil }
                s = i
            }
            if let assets = sections[s].assets, let item = last ? assets.last : assets.first { return item.id }
            s += last ? -1 : 1
        }
        return nil
    }

    /// A bounded window around the displayed item, including adjacent loaded sections.
    func filmstrip(around id: String, radius: Int = 12) -> [AssetItem] {
        guard let position = index[id], let current = sections[position.section].assets else { return [] }
        var before = Array(current[max(0, position.item - radius)..<position.item])
        var after = Array(current[(position.item + 1)..<min(current.count, position.item + radius + 1)])
        var section = position.section - 1
        while section >= 0, before.count < radius, let assets = sections[section].assets {
            before.insert(contentsOf: assets.suffix(radius - before.count), at: 0)
            section -= 1
        }
        section = position.section + 1
        while section < sections.count, after.count < radius, let assets = sections[section].assets {
            after.append(contentsOf: assets.prefix(radius - after.count))
            section += 1
        }
        return before + [current[position.item]] + after
    }

    /// Whether an item is the grid's first, with nothing loaded or waiting to load before it.
    func isFirst(_ id: String) -> Bool {
        guard let pos = index[id], pos.item == 0 else { return false }
        return sections[..<pos.section].allSatisfy { $0.assets?.isEmpty ?? (shownCount($0) == 0) }
    }

    /// Where an item sits, for scrolling to it.
    func position(of id: String) -> (section: String, item: Int)? {
        index[id].map { (sections[$0.section].id, $0.item) }
    }

    /// Every photo, as in Photos: the loaded ones now, and the months not loaded yet as they load, unless the selection
    /// changes meanwhile.
    func selectAll() {
        keyboardMoveGeneration = UUID()
        let loaded = Set(sections.flatMap { $0.assets ?? [] }.map(\.id))
        selection = loaded
        guard sections.contains(where: { $0.assets == nil }) || (isPaged && nextPage != nil) else { return }
        let generation = loadGeneration
        Task { [weak self] in
            guard let self, let all = try? await viewerAllItems(), generation == loadGeneration,
                  focusedID == nil, selection == loaded else { return }
            selection = Set(all.map(\.id))
        }
    }

    func open(_ id: String) {
        keyboardMoveGeneration = UUID()
        if focusedID != nil {
            focus(id)
        } else {
            selection = [id]
            anchorID = id
        }
        viewerID = id
    }

    // MARK: Actions

    func setFavorite(_ ids: [String], _ value: Bool) async {
        guard canMutate(ids), let session else { return }
        do {
            try await session.client.setFavorite(ids, value)
            if (source == .favorites || arrangement?.show == .favorites) && !value {
                remove(ids)
            } else {
                update(ids) { $0.isFavorite = value }
                memoryPlayback?.setFavorite(Set(ids), value)
            }
            session.invalidateGrids(except: self)
            if let library = session.services.libraryIndex {
                do { try await library.store.updateFavorites(ids, value: value) }
                catch { LibraryIndexLog.event("favorites result=failed", issue: true) }
            }
        } catch { report(error) }
    }

    func toggleFavorite(_ ids: [String]) async {
        let items = ids.compactMap(item)
        await setFavorite(ids, !items.allSatisfy(\.isFavorite))
    }

    func moveToLockedFolder(_ ids: [String]) async {
        guard canMutate(ids), source != .locked, let session else { return }
        do {
            try await session.services.invalidateOfflineForMutation(ids: Set(ids)) {
                try await session.client.setVisibility(ids, "locked")
            }
            session.exploreRemoveFromGrids(Set(ids))
            session.pipeline.evict(ids: ids)
            Task {
                try? await Task.sleep(for: .seconds(2))
                session.pipeline.evict(ids: ids)
            }
            session.invalidateGrids()
            await reload()
        } catch { report(error) }
    }

    func removeFromLockedFolder(_ ids: [String]) async {
        guard canMutate(ids), source == .locked, let session else { return }
        do {
            try await session.client.setVisibility(ids, "timeline")
            remove(ids)
            session.services.hiddenAssetIDs.subtract(ids)
            session.invalidateGrids(except: self)
        } catch { report(error) }
    }

    func setArchived(_ ids: [String], _ archived: Bool) async {
        guard canMutate(ids), source != .locked, let session else { return }
        do {
            try await session.services.invalidateOfflineForMutation(ids: Set(ids)) {
                try await session.client.setVisibility(ids, archived ? "archive" : "timeline")
            }
            if source == .archive || source.excludesArchived {
                remove(ids)
            }
            session.invalidateGrids(except: self)
        } catch { report(error) }
    }

    func delete(_ ids: [String], permanently: Bool) async {
        guard canDelete(ids), let session else { return }
        do {
            // Locked items are deleted permanently, as in Immich: trash doesn't show them.
            try await session.services.invalidateOfflineForMutation(ids: Set(ids)) {
                try await session.client.delete(ids, force: permanently || source == .locked)
            }
            remove(ids)
            session.invalidateGrids(except: self)
            await session.reloadAlbums()
        } catch { report(error) }
    }

    /// Takes photos out of the album the grid shows; they stay in the library.
    func removeFromAlbum(_ ids: [String]) async throws {
        guard !ids.contains(where: { item($0)?.provisional == true }) else { throw CancellationError() }
        guard let albumID = source.albumID, let session else { return }
        try await session.client.changeAlbumAssets(albumID, ids: ids, removing: true)
        remove(ids)
    }

    func restore(_ ids: [String]) async {
        guard canDelete(ids), let session else { return }
        do {
            try await session.client.restore(ids)
            remove(ids)
            session.invalidateGrids(except: self)
        } catch { report(error) }
    }

    var lastError: String?

    private func report(_ error: Error) {
        session?.handle(error)
        lastError = error.localizedDescription
    }

    /// Assign Location: located items leave a Without Location list; elsewhere the GPS badges follow.
    func setLocation(_ ids: [String], latitude: Double, longitude: Double) {
        for id in ids { assignedLocations[id] = (latitude, longitude) }
        if arrangement?.hidesLocated == true { remove(ids) }
        else { update(ids) { $0.latitude = latitude; $0.longitude = longitude; $0.city = nil; $0.country = nil } }
    }

    private func update(_ ids: [String], _ change: (inout AssetItem) -> Void) {
        sortedSmartResults = nil
        for id in ids {
            guard let pos = index[id] else { continue }
            change(&sections[pos.section].assets![pos.item])
        }
    }

    private func remove(_ ids: [String]) {
        keyboardMoveGeneration = UUID()
        sortedSmartResults = nil
        let removed = Set(ids)
        // Move the viewer to a neighbour before the current asset disappears.
        if let viewerID, removed.contains(viewerID), let pos = index[viewerID] {
            let remaining = (sections[pos.section].assets ?? []).filter { !removed.contains($0.id) }
            self.viewerID = remaining.isEmpty ? nil : remaining[min(pos.item, remaining.count - 1)].id
        }
        for s in sections.indices {
            guard let assets = sections[s].assets else { continue }
            let kept = assets.filter { !removed.contains($0.id) }
            if kept.count != assets.count {
                sections[s].assets = kept
                sections[s].count = kept.count
            }
        }
        sections.removeAll { $0.count == 0 && $0.assets != nil }
        selection.subtract(removed)
        rebuildIndex()
        if let memoryPlayback {
            if let viewerID { open(viewerID) }
            memoryPlayback.remove(removed)
        }
        removals += 1
    }
}

extension Error {
    var isCancellation: Bool {
        self is CancellationError || (self as? URLError)?.code == .cancelled
    }
}

extension ImmichDate {
    /// "2025-04-01" style key for grouping by month.
    static func monthKey(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d-01", c.year ?? 0, c.month ?? 0)
    }
}
