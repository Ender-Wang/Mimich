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

    static let world = MKCoordinateRegion(center: .init(latitude: 0, longitude: 0),
                                          span: .init(latitudeDelta: 180, longitudeDelta: 360))
    var region = world
    var position: MapCameraPosition = .region(world)
    var didFitMarkers = false
    var markers: [ExploreMarker] = []
    var clusters: [ExploreMapCluster] = []
    var histogram: [TimeBucket] = []
    var places: [ExploreMarker] = []
    var markerKey: String?
    var histogramKey: String?
    let filters = ExploreMapFilters()
    var labels: [String: String] = [:]
}

struct ExploreMapView: View {
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation
    @Environment(\.mimmichPrimaryChromeHeight) private var primaryChromeHeight
    @AppStorage("mimmich.map.heatmap") private var heatmap = true
    @AppStorage(PhotonPlaceLookup.endpointKey) private var photonEndpoint = ""
    @AppStorage(PhotonPlaceLookup.automaticKey) private var photonAutomatic = false
    @AppStorage(PhotonPlaceLookup.languageKey) private var photonLanguage = ""
    @State private var error: String?
    @State private var placeError: String?
    @State private var clusterTask: Task<Void, Never>?

    private var state: ExploreMapWindowState { ExploreMapWindowState.forWindow(session) }
    private var filters: ExploreMapFilters { state.filters }
    private var histogramKey: String { "\(filters.favorites)-\(filters.archived)-\(filters.partners)-\(session.macGridRevision)" }
    private var filterKey: String { "\(histogramKey)-\(String(describing: filters.afterDay))-\(String(describing: filters.beforeDay))" }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    map.frame(height: max(380, geometry.size.height - 86))
                    placesRow.padding(.horizontal, 20).padding(.bottom, 18)
                }
            }
        }
        .task(id: filterKey) { await loadMarkers() }
        .task(id: histogramKey) { await loadHistogram() }
        .onDisappear { clusterTask?.cancel() }
        .onChange(of: session.services.hiddenAssetIDs) { _, hidden in
            state.markers.removeAll { hidden.contains($0.id) }
            state.clusters.removeAll { $0.assets.contains(where: hidden.contains) }
            recluster()
        }
        .onChange(of: photonEndpoint) { state.labels.removeAll() }
        .onChange(of: photonLanguage) { state.labels.removeAll() }
        .alert("Couldn’t Look Up Place", isPresented: Binding(get: { placeError != nil }, set: { if !$0 { placeError = nil } })) {
            Button("OK") { placeError = nil }
        } message: { Text(placeError ?? "") }
    }

    private var map: some View {
        @Bindable var state = state
        return Map(position: $state.position) {
            if heatmap {
                ForEach(state.clusters.filter { $0.assets.count > 1 }) { cluster in
                    MapCircle(center: .init(latitude: cluster.lat, longitude: cluster.lon), radius: heatRadius)
                        .foregroundStyle(.orange.opacity(min(0.25, 0.05 + Double(cluster.assets.count) * 0.005)))
                }
            }
            ForEach(state.clusters) { cluster in
                let label = state.labels[cluster.id] ?? String(localized: "\(cluster.assets.count) assets")
                Annotation("", coordinate: .init(latitude: cluster.lat, longitude: cluster.lon)) {
                    ExploreMapAnnotation(cluster: cluster, pipeline: session.pipeline) { open(bbox: cluster.bbox) }
                        .help(label)
                        .contextMenu {
                            Button("Look Up Place Name…") { Task { await resolve(cluster, userInitiated: true) } }
                        }
                        .environment(session)
                }
            }
        }
        .mapStyle(.hybrid(elevation: .flat))
        .onMapCameraChange(frequency: .onEnd) {
            state.region = $0.region
            recluster()
        }
        .overlay(alignment: .top) {
            mapControls
                .padding(.horizontal, 16)
                .frame(minHeight: MimmichChromeMetrics.secondaryRowHeight)
                .traceMimmichFrame("mapControls")
                .padding(.top, primaryChromeHeight)
        }
        .overlay(alignment: .bottom) {
            ExploreMapTimeline(buckets: state.histogram, after: filters.afterDay, before: filters.beforeDay) { first, last in
                if let first, let last {
                    filters.after = first
                    filters.before = last
                    filters.select(.custom)
                } else {
                    filters.select(.all)
                }
            }
            .padding(.bottom, 12)
        }
        .overlay {
            if let error {
                ContentUnavailableView("Map Unavailable", systemImage: "map", description: Text(error))
                    .allowsHitTesting(false)
            }
        }
    }

    private var mapControls: some View {
        HStack {
            HStack(spacing: 4) {
                mapButton("minus", title: "Zoom Out") { zoom(by: 1.65) }
                mapButton("mappin.and.ellipse", title: "Photos in This Area") { open(bbox: visibleBounds) }
                mapButton("plus", title: "Zoom In") { zoom(by: 0.61) }
            }
            .padding(3)
            .adaptiveGlass(in: Capsule())
            Spacer()
            ExploreMapFiltersButton(filters: filters)
                .padding(.horizontal, 5).frame(minHeight: 32)
                .adaptiveGlass(in: Circle(), interactive: true)
        }
    }

    private var placesRow: some View {
        MimmichBrowseRow(title: "Places", symbol: "globe.europe.africa", open: { navigation.select(.explore(.places)) }) {
            ForEach(state.places.filter { !session.services.hiddenAssetIDs.contains($0.id) }) { place in
                if let city = place.city {
                    Button {
                        navigation.open(GridRoute(source: .explore(.city(city)), title: city))
                    } label: {
                        MimmichBrowseCard(assetID: place.id, title: city, icon: "mappin")
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func mapButton(_ symbol: String, title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 30, height: 30).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .help(Text(title))
    }

    private var heatRadius: Double { min(160_000, max(150, state.region.span.latitudeDelta * 8_000)) }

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
        let region = state.region
        state.position = .region(.init(center: region.center,
                                       span: .init(latitudeDelta: min(180, max(0.001, region.span.latitudeDelta * scale)),
                                                   longitudeDelta: min(360, max(0.001, region.span.longitudeDelta * scale)))))
    }

    private func open(bbox: String) {
        navigation.open(GridRoute(source: .explore(.map(ExploreMapQuery(bbox: bbox, favorites: filters.favorites,
            archived: filters.archived, partners: filters.partners, after: filters.afterDay, before: filters.beforeDay))),
            title: String(localized: "Map Photos")))
    }

    private func loadMarkers() async {
        let key = filterKey
        guard state.markerKey != key else { return }
        do {
            try await Task.sleep(for: .milliseconds(120))
            let loaded = try await session.client.exploreMarkers(favorites: filters.favorites, archived: filters.archived,
                partners: filters.partners, after: filters.afterDay, before: filters.beforeDay)
            guard !Task.isCancelled, filterKey == key else { return }
            let hidden = session.services.hiddenAssetIDs
            let places = await Task.detached {
                Self.placeHighlights(loaded, hiding: hidden)
            }.value
            guard !Task.isCancelled, filterKey == key else { return }
            state.markers = loaded.filter { !session.services.hiddenAssetIDs.contains($0.id) }
            state.places = places.filter { !session.services.hiddenAssetIDs.contains($0.id) }
            state.markerKey = key
            error = nil
            if !state.didFitMarkers, let bounds = ExploreMapCluster.initialBounds(state.markers) {
                state.didFitMarkers = true
                if !state.position.positionedByUser {
                    state.region = MKCoordinateRegion(bounds)
                    state.position = .rect(bounds)
                }
            }
            recluster()
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    nonisolated private static func placeHighlights(_ markers: [ExploreMarker], hiding hidden: Set<String>) -> [ExploreMarker] {
        var places: [String: (representative: ExploreMarker, count: Int)] = [:]
        for marker in markers {
            if let city = marker.city, !city.isEmpty, !hidden.contains(marker.id) {
                places[city, default: (marker, 0)].count += 1
            }
        }
        let ranked = places.sorted { a, b in
            if a.value.count != b.value.count { return a.value.count > b.value.count }
            return a.key.localizedStandardCompare(b.key) == .orderedAscending
        }
        return ranked.prefix(20).map(\.value.representative)
    }

    private func loadHistogram() async {
        let key = histogramKey
        guard state.histogramKey != key else { return }
        let query = ExploreMapQuery(bbox: "-180,-90,180,90", favorites: filters.favorites, archived: filters.archived,
                                   partners: filters.partners, after: nil, before: nil).timeline
        if let buckets = try? await session.client.timeBuckets(query), !Task.isCancelled, histogramKey == key {
            state.histogram = buckets
            state.histogramKey = key
        }
    }

    private func recluster() {
        clusterTask?.cancel()
        let markers = state.markers
        let latitude = state.region.center.latitude, longitude = state.region.center.longitude
        let latSpan = state.region.span.latitudeDelta, lonSpan = state.region.span.longitudeDelta
        clusterTask = Task {
            let result = await Task.detached {
                ExploreMapCluster.make(markers, latitude: latitude, longitude: longitude, latSpan: latSpan, lonSpan: lonSpan)
            }.value
            guard !Task.isCancelled else { return }
            if state.clusters != result { state.clusters = result }
            if photonAutomatic, !photonEndpoint.isEmpty {
                for cluster in result.prefix(3) {
                    guard !Task.isCancelled else { return }
                    await resolve(cluster, userInitiated: false)
                    try? await Task.sleep(for: .milliseconds(370))
                }
            }
        }
    }

    private func resolve(_ cluster: ExploreMapCluster, userInitiated: Bool) async {
        if !userInitiated, state.labels[cluster.id] != nil { return }
        do {
            let endpoint = photonEndpoint, language = photonLanguage
            let label = try await session.services.photon.lookup(latitude: cluster.lat, longitude: cluster.lon,
                                                      endpoint: endpoint, language: language, allowPublic: userInitiated)
            if !Task.isCancelled, endpoint == photonEndpoint, language == photonLanguage,
               !cluster.assets.contains(where: session.services.hiddenAssetIDs.contains), let label {
                state.labels[cluster.id] = label
            }
        } catch {
            if userInitiated, !Task.isCancelled { placeError = error.localizedDescription }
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
}

private struct ExploreMapFiltersButton: View {
    let filters: ExploreMapFilters
    @State private var showing = false
    var body: some View {
        Button { showing.toggle() } label: {
            Image(systemName: "slider.horizontal.3").frame(width: 28, height: 28)
        }
            .buttonStyle(.plain)
            .accessibilityLabel("Map Filters")
            .help("Map Filters")
            .popover(isPresented: $showing) { ExploreMapFiltersForm(filters: filters) }
    }
}

private struct ExploreMapFiltersForm: View {
    @Bindable var filters: ExploreMapFilters
    @AppStorage("mimmich.map.heatmap") private var heatmap = true
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Show Heatmap", isOn: $heatmap)
            Toggle("Favorites Only", isOn: $filters.favorites)
            Toggle("Include Archived", isOn: $filters.archived)
            Toggle("Include Partners", isOn: $filters.partners)
            Picker("Date Range", selection: Binding(get: { filters.dateRange }, set: { filters.select($0) })) {
                ForEach(ExploreMapDateRange.allCases) { range in Text(range.title).tag(range) }
            }
            if filters.dateRange == .custom {
                DatePicker("From", selection: $filters.after, in: ...filters.before, displayedComponents: .date)
                DatePicker("Through", selection: $filters.before, in: filters.after..., displayedComponents: .date)
            }
        }
        .padding().frame(width: 300)
        .animation(.smooth(duration: 0.25), value: filters.dateRange)
    }
}
