import SwiftUI

enum SidebarItem: Hashable {
    case library, discovery, favorites, videos, people, albums, archive, trash
    case album(String)
    case search
    case sharedLinks // Sharing
    case partners // Sharing
    case partner(String) // Sharing
    case duplicates, largeFiles, geolocation // Assets
    case explore(ExplorePage) // Explore
}

struct MainView: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(MimmichTabStyle.key) private var tabStyle = MimmichTabStyle.iconAndText
    @State private var search = SearchFieldModel()
    @State private var toolbarCompact = false
    @State private var windowWidth: CGFloat = 780
    @State private var photosGroupingOffset: CGFloat = 0
    @State private var navigation: PageNavigation
    @State private var submittedSearch = ""
    @State private var searchQuery = SearchQuery()
    @State private var showSearchFilters = false
    @State private var tabDestinations: [MimmichTab: SidebarItem] = [:]
    @State private var movingBack = false
    @State private var backdropSelections: [MimmichBackdropSelection] = []
    @State private var viewerRoutes: Set<SidebarItem> = []
    @State private var navigationScroll = MimmichNavigationScroll()
    @Environment(\.openWindow) private var openWindow
    private var selection: SidebarItem? { navigation.selection }

    init(initialAlbumID: String? = nil, initialSearch: String? = nil) {
        let destination = initialAlbumID.map(SidebarItem.album) ?? (initialSearch == nil ? .library : .search)
        _navigation = State(initialValue: PageNavigation(selection: destination))
        let search = SearchFieldModel()
        search.text = initialSearch ?? ""
        _search = State(initialValue: search)
        _submittedSearch = State(initialValue: initialSearch ?? "")
    }

    var body: some View {
        windowSurface
        .toolbar(removing: .title)
        .toolbar(id: "mimmichWindow") {
            if usesPageControls {
                if !viewerRoutes.contains(navigation.item) {
                    ToolbarItem(id: "windowHistory", placement: .navigation) { historyControls }
                        .customizationBehavior(.disabled)
                    if usesPhotosToolbar {
                        mimmichWindowToolbarItem(id: "photosScope", placement: .navigation) {
                            MimmichPhotosScope(supportsDateAdded: GridArrangement.supportsDateAdded(session.version),
                                               height: MimmichChromeMetrics.primaryPillHeight,
                                               labelWidth: MimmichPrimaryPlacement.photosScopeWidth(windowWidth: windowWidth))
                        }
                    } else {
                        ToolbarItem(id: "windowAccount", placement: .primaryAction) {
                            AccountMenu(services: session.services, compact: true)
                                .traceMimmichFrame("windowAccount", immediately: true)
                        }
                        .customizationBehavior(.disabled)
                    }
                }
                mimmichWindowToolbarItem(id: "windowTabs", placement: .principal) { navigationBar(nativeWindowWidth: windowWidth) }
            }
        }
        .toolbarBackgroundVisibility(usesPageControls ? .hidden : .automatic, for: .windowToolbar)
        .environment(\.mimmichNavigationScroll, navigationScroll)
        .environment(\.mimmichSearchFieldExpanded, selection == .search && search.expanded)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            windowWidth = width
            toolbarCompact = width < 980
            if !usesPhotosToolbar { photosGroupingOffset = 0 }
        }
        .environment(search)
        .environment(\.toolbarCompact, toolbarCompact)
        .environment(\.showsToolbarSearch, false)
        .environment(navigation)
        .modifier(UploadDropModifier(queue: session.upload)) // Upload
        .modifier(AlbumPresentation()) // Albums
        .onChange(of: session.albumActions.navigationAlbumID) { _, id in
            if let id {
                navigation.select(.album(id))
                session.albumActions.navigationAlbumID = nil
            }
        }
        .focusedSceneValue(\.librarySession, session)
        .focusedSceneValue(\.pageNavigation, navigation)
        .focusedSceneValue(\.searchActions, SearchActions(
            find: { revealSearchControls(); navigation.select(.search); search.focus() },
            filters: { revealSearchControls(); navigation.select(.search); showSearchFilters = true }))
        .onReceive(NotificationCenter.default.publisher(for: .viewerShowLibrary, object: session)) { _ in navigation.select(.library) }
        .onReceive(NotificationCenter.default.publisher(for: .crosslinkShow, object: session)) { note in // Crosslink
            if let item = note.userInfo?["item"] as? Crosslink.Item { showCrosslink(item) }
        }
        // Crosslink: another link came, or the window closed (also on signing out or switching accounts): what this
        // window was still doing for a link is stale. Choosing, pushing and popping pages end it in `PageNavigation`.
        .onReceive(NotificationCenter.default.publisher(for: .crosslinkArrived)) { _ in navigation.links.invalidate() }
        .onDisappear { navigation.links.invalidate() }
        .onChange(of: search.submissions) {
            let query = search.text.trimmingCharacters(in: .whitespaces)
            if query.isEmpty {
                if selection == .search { submittedSearch = "" }
                return
            }
            submittedSearch = query
            navigation.select(.search)
        }
        .onChange(of: selection, initial: true) { _, newValue in
            if let newValue {
                let tab = MimmichTab(item: newValue)
                MimmichLayoutLog.event("route tab=\(tab)")
                MimmichUITrace.state(tab.traceElement, "selected", true)
                navigationScroll.changeRoute(newValue)
                tabDestinations[tab] = newValue
            }
            if newValue != .search { showSearchFilters = false }
        }
        .onChange(of: search.expanded) { _, expanded in
            if expanded { revealSearchControls() }
            MimmichLayoutLog.event("search fieldExpanded=\(expanded)")
            MimmichUITrace.state(.searchField, "expanded", expanded)
        }
        .onChange(of: navigation.path(for: navigation.item).count) {
            navigationScroll.reveal()
            MimmichUITrace.changed("navigation.path")
        }
        .onChange(of: session.sharing.receivedPartners.map(\.id)) { _, ids in
            if case .partner(let id) = selection, !ids.contains(id) { navigation.select(.partners) }
        }
        .onChange(of: search.text) { _, text in
            if text.isEmpty, selection == .search { submittedSearch = "" }
        }
        .transaction { transaction in
            if reduceMotion { transaction.animation = nil; transaction.disablesAnimations = true }
        }
    }

    private var usesPageControls: Bool {
        isPrimaryDestination(navigation.item) && navigation.path(for: navigation.item).isEmpty
    }

    private var usesPhotosToolbar: Bool { usesPageControls && navigation.item == .library }

    private func isPrimaryDestination(_ item: SidebarItem) -> Bool {
        switch item {
        case .library, .videos, .albums, .explore(.map), .discovery, .search: return true
        default: return false
        }
    }

    private var windowSurface: some View {
        MimmichWindowSurface(sharesNativeTitlebar: usesPageControls) { controlsTop in
            MimmichPagePush(destination: navigation.item, backward: movingBack, width: windowWidth,
                            reduceMotion: reduceMotion, performanceWindow: { [weak session = self.session] in session?.macWindow },
                            performanceDestination: { String(describing: MimmichTab(item: $0)) },
                            memoryReport: { [weak session = self.session] in session?.timelineMemoryReport() }) { item in
                let isRoot = navigation.path(for: item).isEmpty
                let timeline = isRoot && (item == .library || item == .videos)
                let map = isRoot && item == .explore(.map)
                let nativeControls = isRoot && isPrimaryDestination(item)
                destination(item)
                    .pageNavigation(navigation, item: item)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, timeline ? 0 : controlsTop + (map ? 0 : tabStyle.rowHeight))
                    .environment(\.mimmichPrimaryChromeHeight, tabStyle.rowHeight)
                    .environment(\.mimmichPhotosGroupingOffset, photosGroupingOffset)
                    .environment(\.mimmichTimelineChromeTop, timeline ? controlsTop : nil)
                    .environment(\.mimmichSharesWindowControls, nativeControls && controlsTop == 0)
                    .environment(\.mimmichNativePrimaryToolbar, nativeControls)
                    .environment(\.mimmichBackdropRoute, item)
                    .traceMimmichFrame("page")
            }
            .clipShape(MimmichPageSlideClip())
            .modifier(AccountPasswordBanner())

        } controls: {
            if !usesPageControls { navigationBar() }
        }
        .background {
            MimmichBackdrop(selection: backdropSelections.last { $0.route == navigation.item })
        }
        .onPreferenceChange(MimmichBackdropSelections.self) { backdropSelections = $0 }
        .onPreferenceChange(MimmichViewerRoutes.self) { viewerRoutes = $0 }
    }

    @ViewBuilder private func destination(_ item: SidebarItem) -> some View {
        let page = WindowDestinationView(item: item, search: search,
                                         submittedSearch: $submittedSearch, searchQuery: $searchQuery,
                                         showSearchFilters: $showSearchFilters)
        if isPrimaryDestination(item) { page }
        else { page.mimmichSlidingPageContent() }
    }

    private func navigationBar(nativeWindowWidth: CGFloat? = nil) -> some View {
        let photosToolbar = nativeWindowWidth != nil && usesPhotosToolbar
        let windowCenter = (nativeWindowWidth ?? windowWidth) / 2
        let viewerPresented = viewerRoutes.contains(navigation.item)
        return MimmichNavigationBar(navigation: navigation, search: search, choose: chooseTab, nativeWindowWidth: nativeWindowWidth,
                             photosToolbar: photosToolbar, viewerPresented: viewerPresented) {
            historyControls
        } promoted: {
            switch navigation.item {
            case .library, .videos:
                let model = session.gridModel(for: navigation.item == .library ? .library : .videos)
                MimmichTimelineGrouping(current: model.timelineMode, showsContent: false) { mode in
                    MimmichUITrace.action(.timelineGrouping, "change")
                    model.changeTimelineMode(mode)
                }
            case .search:
                SearchFilterControls(query: $searchQuery, popover: search.filterPopover, showsContent: false)
            default:
                EmptyView()
            }
        }
        .environment(\.mimmichNavigationScroll, navigationScroll)
        .onGeometryChange(for: CGFloat?.self) { proxy in
            guard photosToolbar, !viewerPresented else { return nil }
            let center = proxy.frame(in: .global).midX
            return center > 0 ? center - windowCenter : nil
        } action: { offset in
            if let offset { photosGroupingOffset = offset }
        }
    }

    private var historyControls: some View {
        MimmichHistoryControls(navigation: navigation,
                              back: { movingBack = true; navigation.goBack() },
                              forward: { movingBack = false; navigation.goForward() })
    }

    private func chooseTab(_ tab: MimmichTab) {
        MimmichUITrace.action(tab.traceElement)
        movingBack = tab.order < MimmichTab(item: navigation.item).order
        navigation.select(tabDestinations[tab] ?? tab.destination)
        if tab == .search { search.focus() }
    }

    private func revealSearchControls() {
        if let active = search.filterPopover.category {
            search.filterPopover.dismiss(active, applyingTo: $searchQuery)
        }
        navigationScroll.reveal()
    }

    // Crosslink: shows what a link from another app names. `PageNavigation` owns the link's tasks.
    private func showCrosslink(_ item: Crosslink.Item) {
        let session = session
        let client = session.client
        navigation.showCrosslink(item, in: CrosslinkWindow(
            person: { try await client.person($0) },
            reveal: { [openWindow, navigation] id, source, ticket in
                session.crosslinkReveal(id, in: source, ticket: ticket, navigation: navigation.links,
                                        alone: { openWindow(id: "widget-photo", value: id) }) // as a widget photo opens
            },
            cannotShow: { CrosslinkReceiver.cannotShow($0, session: session) }))
    }
}

private struct WindowDestinationView: View {
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation
    let item: SidebarItem
    let search: SearchFieldModel
    @Binding var submittedSearch: String
    @Binding var searchQuery: SearchQuery
    @Binding var showSearchFilters: Bool

    var body: some View {
        switch item {
        case .library:
            AssetGridContainer(source: .library, title: Text("Photos"))
        case .discovery:
            MimmichLibraryView()
        case .favorites:
            AssetGridContainer(source: .favorites, title: Text("Favorites"))
        case .videos:
            AssetGridContainer(source: .videos, title: Text("Videos"))
        case .archive:
            AssetGridContainer(source: .archive, title: Text("Archive"))
        case .trash:
            AssetGridContainer(source: .trash, title: Text("Recently Deleted"))
        case .people:
            PeopleView()
        case .albums:
            AlbumsView()
        case .album(let id):
            AlbumDetailView(id: id, onClose: { navigation.select(.albums) }) // Albums
        case .sharedLinks: SharedLinksView() // Sharing
        case .partners: PartnersView() // Sharing
        case .partner(let id): AssetGridContainer(source: .partner(id), title: Text(session.sharing.receivedPartners.first { $0.id == id }?.name ?? "Partner Library")) // Sharing
        case .duplicates: AssetsDuplicatesView()
        case .largeFiles: AssetGridContainer(source: .largeFiles, title: Text("Large Files"))
        case .geolocation: AssetGridContainer(source: .geolocation, title: Text("Assign Location"))
        case .explore(let page): ExploreView(page: page) // Explore
        case .search:
            SearchView(text: submittedSearch, chooseText: { search.text = $0; submittedSearch = $0 },
                       query: $searchQuery, showFilters: $showSearchFilters)
        }
    }
}
