import SwiftUI

struct SearchView: View {
    @Environment(\.pageSwipePreview) private var pagePreview
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation
    @Environment(\.mimichNavigationScroll) private var navigationScroll
    @Environment(\.mimichBackdropRoute) private var route
    @Environment(\.mimichNativePrimaryToolbar) private var usesNativeToolbar
    @Environment(\.mimichWindowToolbarInset) private var windowToolbarInset
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(SearchFieldModel.self) private var searchField
    @Binding var query: SearchQuery
    @State private var draft = SearchQuery()
    @Binding var showFilters: Bool
    @State private var history = SearchHistory()
    @State private var explore: [SearchExploreGroup] = []
    @State private var preview: MimichBrowsePreview?
    @State private var displayedResults: AssetGridModel?
    @State private var loadingQuery = false
    @State private var showingOptions = false
    @State private var showingSort = false
    @State private var showingHistory = false

    private var filterPopover: SearchFilterPopoverState { searchField.filterPopover }

    private var supportsPathSearch: Bool {
        guard let version = session.version else { return false }
        return version.major > 3 || (version.major == 3 && version.minor >= 4)
    }

    var body: some View {
        let slide = pagePreview?.target == .back(.search) && searchField.hasResultsRequest ? pagePreview : nil
        let peeking = pagePreview?.pageTarget == .search
        ZStack {
            if searchField.hasResultsRequest {
                Group {
                    if let displayedResults {
                        AssetGridHost(model: displayedResults, title: String(localized: "Search"), header: EmptyView(), hasSearchHeader: true)
                            .id(displayedResults.source)
                    } else {
                        ProgressView().accessibilityLabel("Searching").mimichSlidingPageContent()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .offset(x: slide?.outgoing ?? 0)
                .transition(.move(edge: .trailing))
            }
            if !searchField.hasResultsRequest || slide != nil {
                SearchLandingView(
                    memory: session.browsing.search,
                    query: query,
                    recent: history.entries, places: Array(explore.flatMap(\.items).filter { $0.data.visibility != "locked" }.prefix(12)),
                    select: selectQuery, clearHistory: history.clear,
                    peopleRow: session.features.facialRecognition ? AnyView(peopleRow) : nil,
                    recentAssets: AnyView(recentAssets),
                    openPlaces: { navigation.select(.explore(.map)) },
                    canDockControls: !searchField.expanded && preview == nil,
                    placeTitle: { item in
                        session.services.placeSync?.city(item.value, id: item.data.id, country: item.data.exifInfo?.country) ?? item.value
                    })
                .offset(x: slide?.incoming ?? 0)
                .accessibilityHidden(slide != nil)
                .transition(.move(edge: .leading))
            }
        }
        // The preview becomes the landing page in place, preserving its scroll position.
        .animation(reduceMotion || pagePreview != nil ? nil : MimichChromeMetrics.pagePushAnimation,
                   value: searchField.hasResultsRequest)
        .gridHeader(searchControls)
        .safeAreaPadding(.top, windowToolbarInset ?? 0)
        .ignoresSafeArea(.container, edges: windowToolbarInset == nil ? [] : .top)
        .modifier(MimichBrowsePresentation(preview: $preview))
        .mimichPageToolbar {
            searchModeControl.modifier(GridInfoTool(model: displayedResults))
        }
        .onChange(of: showFilters) { _, showing in if showing { draft = query } }
        .onChange(of: filterPopover.category != nil || showFilters || showingOptions || showingSort || showingHistory) { _, showing in
            navigationScroll?.hold(showing, for: route)
            MimichUITrace.state(.searchPicker, "presented", showing)
        }
        .onChange(of: loadingQuery) { _, loading in MimichUITrace.state(.searchResults, "loading", loading) }
        .onDisappear {
            if let category = filterPopover.category { filterPopover.dismiss(category, applyingTo: $query) }
            navigationScroll?.hold(false, for: route)
        }
        .sheet(isPresented: $showFilters) {
            SearchFiltersView(query: $draft, ratingsEnabled: filterPopover.ratingsEnabled) {
                query = draft; showFilters = false
            }
        }
        .onChange(of: peeking, initial: true) { _, previewing in
            history.load(session: session)
            guard !previewing else { return }
            query.clampMode(smartEnabled: session.features.smartSearch, ocrEnabled: session.features.ocr, pathEnabled: supportsPathSearch)
            if showFilters { draft = query }
            history.remember(query)
        }
        .task {
            if let browser = session.services.catalog?.launch.browser {
                let cities = await browser.cities()
                explore = [SearchExploreGroup(fieldName: "exifInfo.city", items: cities.map {
                    .init(value: $0.exifInfo?.city ?? "", data: $0)
                })]
                return
            }
            async let preferences = try? session.client.searchPreferences()
            async let suggestions = try? session.client.searchExplore()
            filterPopover.ratingsEnabled = await preferences?.ratings?.enabled ?? false
            // Explore is places in v3.3.5; only expose fields we can search accurately.
            explore = await suggestions?.filter { $0.fieldName == "exifInfo.city" } ?? []
        }
        .task(id: peeking ? nil : query) { [request = query] in
            if peeking {
                displayedResults = session.cachedSearch(request)
                return
            }
            guard searchField.hasResultsRequest else {
                displayedResults = nil
                loadingQuery = false
                return
            }
            loadingQuery = true
            if let result = await session.prepareSearch(request), !Task.isCancelled, query == request {
                displayedResults = result
                loadingQuery = false
            }
        }
        .onChange(of: query) { _, value in history.remember(value) }
    }

    private func selectQuery(_ value: SearchQuery) {
        var selected = value
        selected.clampMode(smartEnabled: session.features.smartSearch, ocrEnabled: session.features.ocr, pathEnabled: supportsPathSearch)
        session.restartSearch(selected)
        searchField.restore(selected)
    }

    private var searchModeControl: some View {
        Button { showingOptions.toggle() } label: {
            Image(systemName: MimichSymbol.viewOptions).mimichIcon(.toolbar)
                .frame(width: MimichChromeMetrics.primaryPillHeight, height: MimichChromeMetrics.primaryPillHeight)
                .contentShape(Circle())
        }
        .buttonStyle(MimichControlStyle())
        .mimichPageToolGlass(interactive: true)
        .accessibilityLabel("Search Mode")
        .accessibilityValue(Text(query.mode.title))
        .traceMimichElement(.searchMode)
        .traceMimichFrame("searchMode", duringPush: true)
        .help(String(localized: query.mode.title))
        .popover(isPresented: $showingOptions, arrowEdge: .top) {
            ViewOptionsPanel {
                ViewOptionsGroup("Search Mode", symbol: "magnifyingglass") {
                    Picker("Search Mode", selection: $query.mode) {
                        ForEach(SearchMode.allCases.filter {
                            ($0 != .context || session.features.smartSearch) && ($0 != .ocr || session.features.ocr)
                            && ($0 != .fullPath || supportsPathSearch)
                        }) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.radioGroup)
                }
            }
        }
    }

    private var searchControlRow: some View {
        let canDock = !searchField.expanded && preview == nil
        let docksInTitlebar = canDock && usesNativeToolbar && navigationScroll?.docked(for: route) == true
        return ZStack {
            SearchFilterControls(query: $query, popover: filterPopover, canPresentPopover: !docksInTitlebar)
                .alignMimichSecondaryBar()
                .dockMimichSecondaryBar(canDock)
                .traceMimichFrame("searchFilters", duringPush: true)
            HStack {
                if !usesNativeToolbar { searchModeControl }
                Spacer()
                if searchField.hasResultsRequest {
                    resultOptions.transition(.scale(scale: 0.9, anchor: .trailing).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : MimichChromeMetrics.backAnimation, value: searchField.hasResultsRequest)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .frame(minHeight: MimichChromeMetrics.secondaryRowHeight)
    }

    private var peopleRow: some View {
        MimichPeopleBrowseRow { person in
            var next = query
            next.personIDs.insert(person.id)
            next.personNames[person.id] = person.name
            selectQuery(next)
        }
    }

    private var recentAssets: some View {
        VStack(alignment: .leading, spacing: 18) {
            MimichAssetBrowseRow(source: .recentlyTaken, title: "Recently Taken", symbol: MimichSymbol.recentlyTaken, open: {
                navigation.openTimeline(GridRoute(source: .recentlyTaken, title: String(localized: "Recently Taken")))
            }, showPreview: { preview = $0 })
            .environment(\.browseRowPosition, session.browsing.search.row("taken"))
            if session.services.catalog != nil || GridArrangement.supportsDateAdded(session.version) {
                MimichAssetBrowseRow(source: .recentlyAdded, title: "Recently Added", symbol: MimichSymbol.recentlyAdded, open: {
                    navigation.openTimeline(GridRoute(source: .recentlyAdded, title: String(localized: "Recently Added")))
                }, showPreview: { preview = $0 })
                .environment(\.browseRowPosition, session.browsing.search.row("added"))
            }
        }
    }

    private var resultOptions: some View {
        HStack(spacing: 8) {
            if loadingQuery, displayedResults != nil { ProgressView().controlSize(.mini).accessibilityLabel("Searching") }
            Button { showingSort.toggle() } label: {
                Label(String(localized: query.sort.title), systemImage: "arrow.up.arrow.down")
                    .labelStyle(MimichIconLabelStyle())
                    .padding(.horizontal, MimichChromeMetrics.pillLabelInset)
                    .frame(height: MimichChromeMetrics.primaryControlHeight)
                    .contentShape(Capsule())
            }
            .buttonStyle(MimichControlStyle())
            .adaptiveGlass(in: Capsule(), interactive: true)
            .fixedSize()
            .accessibilityLabel("Sort Results")
            .popover(isPresented: $showingSort, arrowEdge: .top) {
                ViewOptionsPanel(title: "Sort Results") {
                    Picker("Sort Results", selection: $query.sort) {
                        ForEach(SearchSort.allCases) { sort in Text(sort.title).tag(sort) }
                    }
                    .pickerStyle(.radioGroup).labelsHidden()
                    .mimichPickerHover()
                }
            }
            .help("Default order uses relevance for smart search and newest first for other searches. Date sorting uses up to the 500 most relevant smart search results.")
            Button { showingHistory.toggle() } label: {
                Label("Recent Searches", systemImage: "clock.arrow.circlepath")
                    .labelStyle(.iconOnly).mimichIcon(.toolbar)
                    .frame(width: MimichChromeMetrics.primaryControlHeight, height: MimichChromeMetrics.primaryControlHeight)
                    .contentShape(Circle())
            }
            .buttonStyle(MimichControlStyle())
            .adaptiveGlass(in: Circle(), interactive: true)
            .disabled(history.entries.isEmpty)
            .help("Recent Searches")
            .popover(isPresented: $showingHistory, arrowEdge: .top) {
                ViewOptionsPanel(title: "Recent Searches") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(history.entries.enumerated()), id: \.offset) { _, entry in
                                Button {
                                    showingHistory = false
                                    selectQuery(entry)
                                } label: {
                                    Label(([entry.text] + entry.chips).filter { !$0.isEmpty }.joined(separator: ", "),
                                          systemImage: "clock.arrow.circlepath")
                                        .labelStyle(MimichIconLabelStyle())
                                        .lineLimit(2)
                                        .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(MimichControlStyle(row: true, padding: .sides))
                            }
                        }
                        .padding(.horizontal, HoverPadding.sides.horizontal)
                    }
                    // Keep room for the hover tint inside the scroll clip without narrowing the labels.
                    .padding(.horizontal, -HoverPadding.sides.horizontal)
                    .frame(height: min(280, CGFloat(history.entries.count) * 32))
                    .scrollBounceBehavior(.basedOnSize)
                    .suppressHoverWhileScrolling()
                    Divider()
                    Button("Clear History", role: .destructive) { showingHistory = false; history.clear() }
                }
                .frame(width: 300)
            }
        }
        .modifier(GridInfoTool(model: usesNativeToolbar ? nil : displayedResults,
                               width: MimichChromeMetrics.primaryControlHeight,
                               height: MimichChromeMetrics.primaryControlHeight, spacing: 8))
    }

    @ViewBuilder private var searchControls: some View {
        if displayedResults?.viewerID == nil {
            visibleControls
        }
    }

    private var visibleControls: some View {
        VStack(spacing: 0) {
            searchControlRow
            if !query.chips.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(query.filterChips, id: \.id) { chip in
                            HStack(spacing: 4) {
                                Button(chip.title) { draft = query; showFilters = true }
                                Button { query.remove(chip.id) } label: { Image(systemName: "xmark.circle.fill") }
                                    .accessibilityLabel("Remove \(chip.title) filter")
                            }
                            .buttonStyle(MimichControlStyle(padding: .compact)).padding(6).background(.quaternary, in: Capsule())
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
        }
    }
}
