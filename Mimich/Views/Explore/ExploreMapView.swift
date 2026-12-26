import MapKit
import SwiftUI

@MainActor @Observable
private final class ExploreMapWindowState {
    private static let windows = NSMapTable<LibrarySession, ExploreMapWindowState>.weakToStrongObjects()

    static func forWindow(_ session: LibrarySession) -> ExploreMapWindowState {
        if let state = windows.object(forKey: session) { return state }
        let state = ExploreMapWindowState()
        windows.setObject(state, forKey: session)
        return state
    }

    #if DEBUG
    static func peek(_ session: LibrarySession) -> ExploreMapWindowState? { windows.object(forKey: session) }
    #endif

    static let world = MKCoordinateRegion(center: .init(latitude: 0, longitude: 0),
                                          span: .init(latitudeDelta: 180, longitudeDelta: 360))
    var region = world
    var zoomLevel: Double?
    var cameraRevision = 0
    var cameraMovedByUser = false
    var didFitMarkers = false
    var markers: [ExploreMarker] = []
    var clusters: [ExploreMapCluster] = []
    var histogram = MapTimeline()
    var places: [ExploreMapPlace] = []
    var markerKey: String?
    var localMarkerKey: String?
    var histogramKey: String?
    let filters = ExploreMapFilters()
    var labels: [String: String] = [:]
}

#if DEBUG
extension LibrarySession {
    func mapMemoryReport() -> String {
        let map = ExploreMapWindowState.peek(self)
        let memberships = map?.clusters.reduce(0) { $0 + $1.assets.count } ?? 0
        return "retainedMapMarkers=\(map?.markers.count ?? 0) retainedMapClusters=\(map?.clusters.count ?? 0) retainedMapClusterMemberships=\(memberships) retainedMapPlaces=\(map?.places.count ?? 0) retainedMapLabels=\(map?.labels.count ?? 0)"
    }
}
#endif

struct ExploreMapView: View {
    @Environment(\.pageSwipePreview) private var pagePreview
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mimichPrimaryChromeHeight) private var primaryChromeHeight
    @Environment(\.mimichNativePrimaryToolbar) private var usesNativeToolbar
    @WindowValue(\.heatmap) private var heatmap
    @WindowValue(\.placeSort) private var placeSort
    private var photon: PhotonPlaceLookup { session.services.photon }
    @State private var error: String?
    @State private var retry = 0
    @State private var styleError: String?
    @State private var placeError: String?
    @State private var scrollOffset: CGFloat = 0
    @State private var clusterTask: Task<Void, Never>?
    @FocusState private var focusedPlace: SidebarItem?

    private var state: ExploreMapWindowState { ExploreMapWindowState.forWindow(session) }
    private var filters: ExploreMapFilters { state.filters }
    // Give white streets contrast against the same neutral surface used behind the cards.
    private var placesBackground: Color { ExploreMapSurface.background(for: colorScheme) }
    private var railTopInset: CGFloat {
        primaryChromeHeight + (usesNativeToolbar ? MimichChromeMetrics.secondaryPillTopInset : MimichChromeMetrics.secondaryRowHeight)
    }
    private var histogramKey: String { "\(filters.favorites)-\(filters.archived)-\(filters.partners)-\(session.macGridRevision)" }
    private var filterKey: String { "\(histogramKey)-\(String(describing: filters.afterDay))-\(String(describing: filters.beforeDay))" }

    private var placeCard: SidebarItem? {
        guard let card = navigation.card(for: .explore(.map), preview: pagePreview), case .placeCard(.city) = card else { return nil }
        return card
    }

    var body: some View {
        MimichCardReveal(destination: placeCard, cover: placeCover, onReturn: { focusedPlace = $0 }) { phase in
            catalog(phase)
                .mimichPageToolbar { mapZoomControls } actions: { mapFiltersControl }
        } detail: { card in
            if case .placeCard(.city(_, let city)) = card { ExplorePlaceTimeline(city: city) }
        }
        .task(id: "\(filterKey)-\(retry)") { await loadMarkers() }
        .task(id: histogramKey) { await loadHistogram() }
        .onDisappear { clusterTask?.cancel() }
        .onChange(of: placeSort, initial: true) { _, sort in
            state.places.sort(by: sort.precedes)
        }
        .onChange(of: session.services.hiddenAssetIDs, initial: true) { _, hidden in
            guard !hidden.isEmpty, state.markers.contains(where: { hidden.contains($0.id) }) else { return }
            removeHiddenMarkers(hidden)
            state.clusters.removeAll { $0.assets.contains(where: hidden.contains) }
            recluster()
        }
        .onChange(of: photon.revision) {
            state.labels.removeAll()
            placeError = nil
            recluster()
        }
        .alert("Couldn’t Look Up Place", isPresented: Binding(get: { placeError != nil }, set: { if !$0 { placeError = nil } })) {
            Button("OK") { placeError = nil }
        } message: { Text(placeError ?? "") }
    }

    private func catalog(_ phase: MimichCardCatalogPhase) -> some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Group {
                        // Keep the list's scroll position while releasing the renderer behind a settled timeline.
                        if phase == .covered { Color.clear }
                        else { map }
                    }
                    .frame(height: max(380, geometry.size.height - 86))
                    .browseItem("map")
                    placesList.padding(.bottom, 18)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .suppressHoverWhileScrolling()
            .rememberPosition(session.browsing.map, ids: ["map"] + state.places.map { "city." + $0.city },
                              scope: BrowseScope(order: placeSort.rawValue))
            .background(placesBackground)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, offset in
                if !usesNativeToolbar { scrollOffset = offset }
            }
            // Move the scroll host so a native map mounted mid-push shares its position.
            .mimichSlidingPageContent()
            .overlay(alignment: .top) {
                if !usesNativeToolbar {
                    HStack {
                        mapZoomControls
                        Spacer()
                        mapFiltersControl
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: MimichChromeMetrics.secondaryRowHeight)
                    .padding(.top, primaryChromeHeight)
                    .offset(y: -scrollOffset)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .clipped()
                    .mimichPageControlsHandoff()
                }
            }
        }
    }

    private func placeCover(_ route: SidebarItem) -> CGImage? {
        guard case .placeCard(.city(let id, _)) = route else { return nil }
        return session.pipeline.cachedDisplayThumbnailForTransition(id, surface: .mapPlace)
    }

    private var mapCanvas: some View {
        let library = ExploreMapSurface.Library(
            region: state.region, zoomLevel: state.zoomLevel, cameraRevision: state.cameraRevision,
            clusters: MimichPerformanceTrace.showsMapBaseOnly ? [] : state.clusters,
            labels: photon.preferences.enabled ? state.labels : [:],
            heatmap: heatmap, pipeline: session.pipeline,
            onOpen: { open(bbox: $0.bbox) },
            onLookup: photon.preferences.enabled ? { cluster in Task { await resolve(cluster, userInitiated: true) } } : nil,
            onCamera: { region, zoomLevel, movedByUser in
                session.services.maps?.center = MapArea(latitude: region.center.latitude, longitude: region.center.longitude)
                state.region = region
                state.zoomLevel = zoomLevel
                state.cameraMovedByUser = state.cameraMovedByUser || movedByUser
                recluster()
                MimichUITrace.changed("map.camera")
            })
        return ExploreMapSurface(content: .library(library), styleError: $styleError, onRenderer: traceMapCanvas)
    }

    private var map: some View {
        mapCanvas
        .onAppear { traceMapCanvas("appeared") }
        .onDisappear { traceMapCanvas("disappeared") }
        .overlay(alignment: .trailing) {
            ExploreMapTimeline(timeline: state.histogram, after: filters.afterDay, before: filters.beforeDay) { first, last in
                MimichUITrace.action(.mapTimeMachine, "changeRange")
                if let first, let last {
                    filters.after = first
                    filters.before = last
                    filters.select(.custom)
                } else {
                    filters.select(.all)
                }
            }
            .traceMimichElement(.mapTimeMachine)
            .padding(.trailing, MimichChromeMetrics.windowSideInset)
            .padding(.top, railTopInset)
            .padding(.bottom, MimichChromeMetrics.primaryPillHeight + MimichChromeMetrics.dateRowInset)
        }
        .overlay {
            if let error {
                ContentUnavailableView {
                    Label("Map Unavailable", systemImage: "map")
                } description: {
                    Text(error)
                } actions: {
                    Button("Retry") { retry += 1 }
                }
            } else if let styleError {
                ContentUnavailableView("Map Unavailable", systemImage: "map", description: Text(styleError))
                    .allowsHitTesting(false)
            } else if state.markerKey != filterKey && state.localMarkerKey != filterKey {
                ProgressView().controlSize(.small).allowsHitTesting(false)
            } else if state.markers.isEmpty {
                VStack(spacing: 8) {
                    if let clear = filters.scope.clear {
                        Text("No Matching Items").font(.headline)
                        Button("Clear Filters", action: clear)
                    } else {
                        Text("No Items with a Location").font(.headline)
                    }
                }
                .padding().background(.regularMaterial, in: .rect(cornerRadius: 14))
            }
        }
    }

    private func traceMapCanvas(_ phase: String) {
        MimichPerformanceTrace.mapCanvas(phase, in: session.macWindow, markers: state.markers.count,
                                           clusters: state.clusters.count, places: state.places.count)
    }

    private var mapZoomControls: some View {
        MimichToolbarButtonGroup {
            mapButton("minus", title: "Zoom Out", element: .mapZoomOut) { zoom(by: 1.65) }
                .traceMimichFrame("mapZoomOut", duringPush: true)
            mapButton("mappin.and.ellipse", title: "Photos in This Area", element: .mapArea) { open(bbox: visibleBounds) }
                .traceMimichFrame("mapArea", duringPush: true)
            mapButton("plus", title: "Zoom In", element: .mapZoomIn) { zoom(by: 0.61) }
                .traceMimichFrame("mapZoomIn", duringPush: true)
        }
        .mimichPageToolGlass()
    }

    private var mapFiltersControl: some View {
        ExploreMapFiltersButton(filters: filters)
            .mimichPageToolGlass(interactive: true)
            .traceMimichFrame("mapFilters", duringPush: true)
    }

    private var placesList: some View {
        MimichBrowseRow(title: "Places", symbol: "globe.europe.africa", open: { navigation.select(.explore(.places)) }, showsCoverGrid: true) {
            ForEach(state.places.filter { !session.services.hiddenAssetIDs.contains($0.id) }) { place in
                placeCard(id: place.id, city: place.city)
            }
        }
    }

    private func placeCard(id: String, city: String) -> some View {
        let card = SidebarItem.placeCard(.city(id: id, name: city))
        return Button {
            navigation.openCard(card)
        } label: {
            VStack(spacing: 6) {
                MimichCatalogCover(route: card) {
                    RemoteThumbnail(pipeline: session.pipeline, assetID: id, size: .preview,
                                    placeholderSystemImage: MimichSymbol.location, sizedSurface: .mapPlace)
                }
                .accessibilityHidden(true)
                Text(verbatim: city)
                    .font(.callout.weight(.medium))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mimichMediaTarget()
        .traceMimichElement(.libraryCard)
        .focused($focusedPlace, equals: card)
        .browseItem("city." + city)
    }

    private func mapButton(_ symbol: String, title: LocalizedStringKey, element: MimichUIElement,
                           action: @escaping () -> Void) -> some View {
        Button {
            MimichUITrace.action(element)
            action()
        } label: {
            MimichToolbarIcon(title: title, symbol: symbol)
        }
        .traceMimichElement(element)
    }

    private var visibleBounds: String {
        let region = state.region
        let center = region.center
        let span = region.span
        let west = max(-180, center.longitude - span.longitudeDelta / 2)
        let east = min(180, center.longitude + span.longitudeDelta / 2)
        let south = max(-90, center.latitude - span.latitudeDelta / 2)
        let north = min(90, center.latitude + span.latitudeDelta / 2)
        return "\(west),\(south),\(east),\(north)"
    }

    private func zoom(by scale: Double) {
        state.cameraMovedByUser = true
        state.zoomLevel = max(0, (state.zoomLevel ?? 0) - log2(scale))
        state.cameraRevision += 1
    }

    private func open(bbox: String) {
        navigation.openTimeline(GridRoute(source: .explore(.map(filters.query(bbox: bbox))), title: String(localized: "Map Photos")))
    }

    private func removeHiddenMarkers(_ hidden: Set<String>) {
        state.markers.removeAll { hidden.contains($0.id) }
        state.places = ExploreMapPlace.group(state.markers).sorted(by: placeSort.precedes)
    }

    private func loadMarkers() async {
        let key = filterKey
        error = nil
        guard state.markerKey != key else { return }
        do {
            try await Task.sleep(for: .milliseconds(120))
            if state.localMarkerKey != key, !filters.archived, filters.afterDay == nil, filters.beforeDay == nil,
               let index = session.services.libraryIndex {
                let local = await index.localLocations(favorites: filters.favorites)
                guard !Task.isCancelled, filterKey == key else { return }
                let hidden = session.services.hiddenAssetIDs
                let markers = local.compactMap { row -> ExploreMarker? in
                    guard !hidden.contains(row.id) else { return nil }
                    return ExploreMarker(id: row.id, lat: row.latitude, lon: row.longitude, city: row.city)
                }
                let places = await Task.detached { ExploreMapPlace.group(markers) }.value
                guard !Task.isCancelled, filterKey == key, hidden == session.services.hiddenAssetIDs else { return }
                state.markers = markers
                state.markerKey = nil
                state.localMarkerKey = key
                state.places = places.sorted(by: placeSort.precedes)
                fitInitialMarkers()
                recluster()
            }
            let loaded = try await session.client.exploreMarkers(favorites: filters.favorites, archived: filters.archived,
                partners: filters.partners, after: filters.afterDay, before: filters.beforeDay)
            guard !Task.isCancelled, filterKey == key else { return }
            let hidden = session.services.hiddenAssetIDs
            let sort = placeSort
            let (markers, places) = await Task.detached {
                let visible = hidden.isEmpty ? loaded : loaded.filter { !hidden.contains($0.id) }
                return (visible, ExploreMapPlace.group(visible).sorted(by: sort.precedes))
            }.value
            guard !Task.isCancelled, filterKey == key else { return }
            state.markers = markers
            // Apply changes made while grouping was in flight without refetching the map.
            if hidden != session.services.hiddenAssetIDs {
                removeHiddenMarkers(session.services.hiddenAssetIDs)
            } else {
                state.places = sort == placeSort ? places : places.sorted(by: placeSort.precedes)
            }
            state.markerKey = key
            state.localMarkerKey = nil
            fitInitialMarkers()
            traceMapCanvas("markersPublished")
            recluster()
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, filterKey == key else { return }
            if state.localMarkerKey == key, session.services.catalogRefreshFailed(error) { return }
            self.error = error.localizedDescription
        }
    }

    private func fitInitialMarkers() {
        guard !state.didFitMarkers, let bounds = ExploreMapCluster.initialBounds(state.markers) else { return }
        state.didFitMarkers = true
        if !state.cameraMovedByUser {
            state.region = MKCoordinateRegion(bounds)
            state.zoomLevel = nil
            state.cameraRevision += 1
        }
    }

    private func loadHistogram() async {
        let key = histogramKey
        guard state.histogramKey != key else { return }
        let query = ExploreMapQuery(bbox: "-180,-90,180,90", favorites: filters.favorites, archived: filters.archived,
                                   partners: filters.partners, after: nil, before: nil).timeline
        if let buckets = try? await session.client.timeBuckets(query), !Task.isCancelled, histogramKey == key {
            state.histogram = MapTimeline(buckets)
            state.histogramKey = key
        }
    }

    private func recluster() {
        clusterTask?.cancel()
        let markers = state.markers
        let latitude = state.region.center.latitude, longitude = state.region.center.longitude
        let latSpan = state.region.span.latitudeDelta, lonSpan = state.region.span.longitudeDelta
        clusterTask = Task {
            let result = await Self.prepareClusters(markers, latitude: latitude, longitude: longitude, latSpan: latSpan, lonSpan: lonSpan)
            guard !Task.isCancelled else { return }
            if state.clusters != result {
                state.clusters = result
                traceMapCanvas("clustersPublished")
            }
            if photon.preferences.enabled && photon.preferences.automatic {
                for cluster in result.prefix(3) {
                    guard !Task.isCancelled else { return }
                    await resolve(cluster, userInitiated: false)
                    try? await Task.sleep(for: .milliseconds(370))
                }
            }
        }
    }

    @concurrent static func prepareClusters(_ markers: [ExploreMarker], latitude: Double, longitude: Double,
                                                    latSpan: Double, lonSpan: Double) async -> [ExploreMapCluster] {
        guard !Task.isCancelled else { return [] }
        return ExploreMapCluster.make(markers, latitude: latitude, longitude: longitude, latSpan: latSpan, lonSpan: lonSpan)
    }

    private func resolve(_ cluster: ExploreMapCluster, userInitiated: Bool) async {
        guard photon.preferences.enabled, userInitiated || state.labels[cluster.id] == nil,
              !cluster.assets.contains(where: session.services.hiddenAssetIDs.contains),
              let point = PlaceCoordinate(latitude: cluster.lat, longitude: cluster.lon) else { return }
        let token = photon.revision
        PhotonLog.event("lookup source=map automatic=\(!userInitiated)")
        do {
            let location = try await photon.lookup(point, allowPublic: userInitiated,
                                                   cacheAllowed: !filters.archived && !filters.partners)
            guard !Task.isCancelled, token == photon.revision,
                  !cluster.assets.contains(where: session.services.hiddenAssetIDs.contains) else { return }
            if let location {
                state.labels[cluster.id] = location.title
                PhotonLog.event("resolved source=map language=\(PhotonLog.language(location.language))")
            } else {
                PhotonLog.event("noMatch source=map")
            }
        } catch {
            guard !Task.isCancelled, token == photon.revision else { return }
            PhotonLog.event("failed source=map reason=\(PhotonLog.reason(error))")
            if userInitiated { placeError = error.localizedDescription }
        }
    }
}

/// The Immich web app's map date ranges (MapSettingsModal.svelte), plus a custom range.
enum ExploreMapDateRange: String, CaseIterable, Identifiable {
    case all, past24Hours, past7Days, past30Days, pastYear, past3Years, custom
    var id: Self { self }
    var title: LocalizedStringResource {
        switch self {
        case .all: "All Time"
        case .past24Hours: "Past 24 Hours"
        case .past7Days: "Past 7 Days"
        case .past30Days: "Past 30 Days"
        case .pastYear: "Past Year"
        case .past3Years: "Past 3 Years"
        case .custom: "Custom Range"
        }
    }

    func start(before now: Date) -> Date? {
        let calendar = Calendar.current
        return switch self {
        case .all, .custom: nil
        case .past24Hours: calendar.date(byAdding: .hour, value: -24, to: now)
        case .past7Days: calendar.date(byAdding: .day, value: -7, to: now)
        case .past30Days: calendar.date(byAdding: .day, value: -30, to: now)
        case .pastYear: calendar.date(byAdding: .year, value: -1, to: now)
        case .past3Years: calendar.date(byAdding: .year, value: -3, to: now)
        }
    }
}

@MainActor @Observable
final class ExploreMapFilters {
    var favorites = false
    var archived = false
    var partners = true
    private(set) var dateRange = ExploreMapDateRange.all
    /// When a "past" range starts, fixed when it is chosen so the map's queries stay the same.
    private(set) var rangeStart: Date?
    var after = Calendar.current.date(byAdding: .year, value: -1, to: Date()) ?? Date()
    var before = Date()

    func select(_ range: ExploreMapDateRange) {
        dateRange = range
        rangeStart = range.start(before: Date())
    }

    var afterDay: Date? { dateRange == .custom ? Calendar.current.startOfDay(for: after) : rangeStart }
    var beforeDay: Date? { dateRange == .custom ? Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: before)) : nil }

    func query(bbox: String) -> ExploreMapQuery {
        ExploreMapQuery(bbox: bbox, favorites: favorites, archived: archived, partners: partners, after: afterDay, before: beforeDay)
    }

    private var dateTitle: LocalizedStringResource? {
        switch dateRange {
        case .all: nil
        case .custom: "\(after.formatted(date: .abbreviated, time: .omitted)) – \(before.formatted(date: .abbreviated, time: .omitted))"
        default: dateRange.title
        }
    }

    var scope: ViewOptionsScope {
        ViewOptionsScope(filters: [
            favorites ? "Favorites Only" : nil,
            archived ? "Include Archived" : nil,
            partners ? nil : "Exclude Partners",
            dateTitle,
        ]) {
            self.favorites = false
            self.archived = false
            self.partners = true
            self.select(.all)
        }
    }

    static func forWindow(_ session: LibrarySession) -> ExploreMapFilters {
        ExploreMapWindowState.forWindow(session).filters
    }
}

private struct ExploreMapFiltersButton: View {
    let filters: ExploreMapFilters
    @State private var showing = false
    var body: some View {
        let size = MimichChromeMetrics.primaryPillHeight
        let scope = filters.scope
        Button { showing.toggle() } label: {
            ViewOptionsIcon(scope: scope, width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(MimichControlStyle())
        .viewOptionsHelp(scope, title: "Map Filters")
        .traceMimichElement(.mapFilters)
        .popover(isPresented: $showing, arrowEdge: .top) { ExploreMapFiltersForm(filters: filters) }
        .onChange(of: showing) { _, presented in MimichUITrace.state(.mapFilters, "presented", presented) }
    }
}

private struct ExploreMapFiltersForm: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var filters: ExploreMapFilters
    @WindowValue(\.heatmap) private var heatmap
    @WindowValue(\.placeSort) private var placeSort

    var body: some View {
        if #available(macOS 26, *) {
            panel.buttonSizing(.flexible)
        } else {
            panel
        }
    }

    private var panel: some View {
        ViewOptionsPanel(title: "Map Filters", scope: filters.scope) {
            ViewOptionsGroup("Show", symbol: "map") {
                Picker("Show", selection: $heatmap) {
                    Text("Thumbnails").tag(false)
                    Text("Heatmap").tag(true)
                }
            }
            Divider()
            Toggle("Favorites Only", isOn: $filters.favorites).mimichRowHover()
            Toggle("Include Archived", isOn: $filters.archived).mimichRowHover()
            Toggle("Include Partners", isOn: $filters.partners).mimichRowHover()
            Divider()
            ViewOptionsGroup("Date Range", symbol: "calendar") {
                Picker("Date Range", selection: Binding(get: { filters.dateRange }, set: { filters.select($0) })) {
                    ForEach(ExploreMapDateRange.allCases) { range in Text(range.title).tag(range) }
                }
                .pickerStyle(.menu)
            }
            if filters.dateRange == .custom {
                DatePicker("From", selection: $filters.after, in: ...filters.before, displayedComponents: .date)
                    .mimichPickerHover()
                DatePicker("Through", selection: $filters.before, in: filters.after..., displayedComponents: .date)
                    .mimichPickerHover()
            }
            Divider()
            ViewOptionsGroup("Sort Places By", symbol: "arrow.up.arrow.down") {
                Picker("Sort Places By", selection: $placeSort) {
                    ForEach(MapPlaceSort.allCases) { sort in Text(sort.title).tag(sort) }
                }
                .pickerStyle(.menu)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: filters.dateRange)
    }
}
