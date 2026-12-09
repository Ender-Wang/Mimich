import SwiftUI

struct SearchView: View {
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation
    @Environment(\.mimmichNavigationScroll) private var navigationScroll
    @Environment(\.mimmichBackdropRoute) private var route
    @Environment(\.mimmichNativePrimaryToolbar) private var usesNativeToolbar
    @Environment(SearchFieldModel.self) private var searchField
    let text: String
    var chooseText: (String) -> Void = { _ in }
    @Binding var query: SearchQuery
    @State private var draft = SearchQuery()
    @Binding var showFilters: Bool
    @State private var ratingsEnabled = false
    @State private var history = SearchHistory()
    @State private var explore: [SearchExploreGroup] = []
    @State private var filterCategory: SearchFilterCategory?
    @State private var preview: MimmichBrowsePreview?
    @State private var displayedResults: AssetGridModel?
    @State private var loadingQuery = false

    private var nativeDocked: Bool {
        usesNativeToolbar && !searchField.expanded && preview == nil && navigationScroll?.docked(for: route) == true
    }

    private var supportsPathSearch: Bool {
        guard let version = session.version else { return false }
        return version.major > 3 || (version.major == 3 && version.minor >= 4)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let displayedResults {
                AssetGridHost(model: displayedResults, title: Text("Search"), header: searchControls)
                    .id(displayedResults.source)
            } else {
                SearchLandingView(
                    pipeline: session.pipeline, query: query,
                    recent: history.entries, places: Array(explore.flatMap(\.items).filter { $0.data.visibility != "locked" }.prefix(12)),
                    controls: searchControlRow(), select: selectQuery, clearHistory: history.clear,
                    peopleRow: session.features.facialRecognition ? AnyView(peopleRow) : nil,
                    recentAssets: AnyView(recentAssets),
                    openPlaces: { navigation.select(.explore(.map)) },
                    canDockControls: !searchField.expanded && preview == nil)
            }
        }
        .modifier(MimmichBrowsePresentation(preview: $preview))
        .navigationTitle("Search")
        .navigationSubtitle(query.text)
        .toolbar(id: "dockedSearchOptions") {
            if nativeDocked {
                mimmichPrincipalItem(id: "windowSearchFilters") { searchScopeControls }
            }
        }
        .onChange(of: showFilters) { _, showing in if showing { draft = query } }
        .onChange(of: filterCategory != nil || showFilters) { _, showing in navigationScroll?.hold(showing, for: route) }
        .onChange(of: searchField.expanded) { _, expanded in if expanded { navigationScroll?.reveal() } }
        .onDisappear { navigationScroll?.hold(false, for: route) }
        .sheet(isPresented: $showFilters) {
            SearchFiltersView(query: $draft, ratingsEnabled: ratingsEnabled) {
                query = draft; showFilters = false
            }
        }
        .task {
            query.text = text
            query.clampMode(smartEnabled: session.features.smartSearch, ocrEnabled: session.features.ocr, pathEnabled: supportsPathSearch)
            if showFilters { draft = query }
            history.load(session: session)
            history.remember(query)
            async let preferences = try? session.client.searchPreferences()
            async let suggestions = try? session.client.searchExplore()
            ratingsEnabled = await preferences?.ratings?.enabled ?? false
            // Explore is places in v3.3.5; only expose fields we can search accurately.
            explore = await suggestions?.filter { $0.fieldName == "exifInfo.city" } ?? []
        }
        .task(id: query) {
            if query.text.isEmpty, query.chips.isEmpty {
                displayedResults = nil
                loadingQuery = false
                return
            }
            loadingQuery = true
            if let result = await session.prepareSearch(query), !Task.isCancelled {
                displayedResults = result
                loadingQuery = false
            }
        }
        .onChange(of: text) { _, value in query.text = value }
        .onChange(of: query) { _, value in history.remember(value) }
    }

    private func selectQuery(_ value: SearchQuery) {
        query = value
        query.clampMode(smartEnabled: session.features.smartSearch, ocrEnabled: session.features.ocr, pathEnabled: supportsPathSearch)
        chooseText(query.text)
    }

    private var searchScopeControls: some View {
        HStack(spacing: 8) {
            ForEach(SearchFilterCategory.allCases) { filter in
                if filter != .people || session.features.facialRecognition {
                    filterButton(filter)
                }
            }
        }
    }

    private var searchModeControl: some View {
        Menu {
            Picker("Search Mode", selection: $query.mode) {
                ForEach(SearchMode.allCases.filter {
                    ($0 != .context || session.features.smartSearch) && ($0 != .ocr || session.features.ocr)
                    && ($0 != .fullPath || supportsPathSearch)
                }) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "ellipsis").frame(width: 32, height: 32)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .adaptiveGlass(in: Circle(), interactive: true)
        .accessibilityLabel("Search Mode")
        .help(String(localized: query.mode.title))
    }

    private func searchControlRow(showsResultOptions: Bool = false) -> some View {
        ZStack {
            if !nativeDocked {
                searchScopeControls.dockMimmichSecondaryBar(!usesNativeToolbar && !searchField.expanded && preview == nil)
            }
            HStack {
                searchModeControl
                Spacer()
                if showsResultOptions { resultOptions }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .frame(minHeight: MimmichChromeMetrics.secondaryRowHeight)
    }

    private func filterButton(_ filter: SearchFilterCategory) -> some View {
        Button {
            if filterCategory == filter { applyFilter(filter) }
            else {
                if let active = filterCategory { applyFilter(active) }
                draft = query
                filterCategory = filter
            }
        } label: {
            Image(systemName: filter.symbol)
                .font(.system(size: 16, weight: .medium))
                .frame(width: 32, height: 32)
                .background {
                    if filter.isActive(query) { Circle().fill(.primary.opacity(0.14)) }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .adaptiveGlass(in: Circle(), interactive: true)
        .accessibilityLabel(Text(filter.title))
        .accessibilityAddTraits(filter.isActive(query) ? .isSelected : [])
        .help(Text(filter.title))
        .popover(isPresented: Binding(get: { filterCategory == filter }, set: { showing in
            if !showing { applyFilter(filter) }
        }), arrowEdge: .top) {
            SearchFiltersView(query: $draft, ratingsEnabled: ratingsEnabled, category: filter) {
                applyFilter(filter)
            }
        }
    }

    private func applyFilter(_ filter: SearchFilterCategory) {
        guard filterCategory == filter else { return }
        if draft.validDates { query = draft }
        filterCategory = nil
    }

    private var peopleRow: some View {
        MimmichPeopleBrowseRow { person in
            var next = query
            next.personIDs.insert(person.id)
            next.personNames[person.id] = person.name
            selectQuery(next)
        }
    }

    private var recentAssets: some View {
        VStack(alignment: .leading, spacing: 18) {
            MimmichAssetBrowseRow(source: .recentlyTaken, title: "Recently Taken", symbol: "clock", open: {
                navigation.open(GridRoute(source: .recentlyTaken, title: String(localized: "Recently Taken")))
            }, showPreview: { preview = $0 })
            if GridArrangement.supportsDateAdded(session.version) {
                MimmichAssetBrowseRow(source: .recentlyAdded, title: "Recently Added", symbol: "arrow.down.to.line", open: {
                    navigation.open(GridRoute(source: .recentlyAdded, title: String(localized: "Recently Added")))
                }, showPreview: { preview = $0 })
            }
        }
    }

    private var resultOptions: some View {
        HStack(spacing: 12) {
            if loadingQuery { ProgressView().controlSize(.mini).accessibilityLabel("Searching") }
            Menu {
                Picker("Sort Results", selection: $query.sort) {
                    ForEach(SearchSort.allCases) { sort in
                        Text(String(localized: sort.title)).tag(sort)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label(String(localized: query.sort.title), systemImage: "arrow.up.arrow.down")
            }
            .fixedSize()
            .accessibilityLabel("Sort Results")
            .help("Default order uses relevance for smart search and newest first for other searches. Date sorting uses up to the 500 most relevant smart search results.")
            Menu {
                ForEach(Array(history.entries.enumerated()), id: \.offset) { _, entry in
                    Button(([entry.text] + entry.chips).filter { !$0.isEmpty }.joined(separator: ", ")) { selectQuery(entry) }
                }
                Divider()
                Button("Clear History", role: .destructive) { history.clear() }
            } label: {
                Label("Recent Searches", systemImage: "clock").labelStyle(.iconOnly)
            }
            .disabled(history.entries.isEmpty)
            .help("Recent Searches")
        }
    }

    private var searchControls: some View {
        VStack(spacing: 0) {
            searchControlRow(showsResultOptions: true)
            if !query.chips.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(query.filterChips, id: \.id) { chip in
                            HStack(spacing: 4) {
                                Button(chip.title) { draft = query; showFilters = true }
                                Button { query.remove(chip.id) } label: { Image(systemName: "xmark.circle.fill") }
                                    .accessibilityLabel("Remove \(chip.title) filter")
                            }
                            .buttonStyle(.plain).padding(6).background(.quaternary, in: Capsule())
                        }
                        Button("Clear Filters") {
                            for filter in SearchFilterCategory.allCases { filter.clear(&query) }
                        }
                    }
                    .containerRelativeFrame(.horizontal) { length, _ in max(length, 420) }
                    .padding(.bottom, 8)
                }
            }
            if query.mode == .context && session.features.smartSearch && !query.text.isEmpty && query.sort != .automatic {
                Text("Showing up to the 500 most relevant smart search results, sorted by date.")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.bottom, 8)
            }
            Divider()
        }
    }
}
