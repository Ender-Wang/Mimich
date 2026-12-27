import SwiftUI

enum SidebarItem: Hashable {
    case library, discovery, favorites, videos, people, albums, archive, trash
    case album(String)
    case search
    case sharedLinks, sharedLinkAssets(String) // Sharing
    case partners // Sharing
    case partner(String) // Sharing
    case duplicates, largeFiles, geolocation // Assets
    case explore(ExplorePage) // Explore
    case scopedTimeline(MimichTab, GridRoute)
    case personTimeline(Person)
    case folderTimeline(ExploreFolderNode)
    case workflows
    case placeCard(PlaceCard)

    fileprivate var requiresVerifiedAccount: Bool {
        switch self {
        case .duplicates, .largeFiles, .geolocation, .workflows, .explore(.locked),
             .archive, .trash, .sharedLinkAssets, .sharedLinks, .partners, .partner: true
        default: false
        }
    }

    fileprivate var primaryTimelineSource: GridSource? {
        switch self {
        case .library: .library
        case .videos: .videos
        default: nil
        }
    }

    var usesScopedTimelineChrome: Bool {
        switch self {
        case .scopedTimeline, .personTimeline, .folderTimeline, .favorites, .archive, .trash, .partner,
             .geolocation, .largeFiles, .explore(.locked): true
        default: false
        }
    }

    var isWindowPageDetail: Bool {
        switch self {
        case .scopedTimeline, .personTimeline, .folderTimeline, .partner, .sharedLinkAssets, .workflows: true
        default: false
        }
    }
}

struct MainView: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(MimichTabStyle.key) private var tabStyle = MimichTabStyle.iconAndText
    @State private var toolbarCompact = false
    @State private var windowWidth: CGFloat = 780
    @State private var secondaryBarOffset: CGFloat = 0
    @State private var navigation: PageNavigation
    private var search: SearchFieldModel { navigation.search }
    @State private var showSearchFilters = false
    // A detail page replaces its catalog. Keep each query through the return trip.
    @State private var catalogSearches: [SidebarItem: CatalogSearch] = [:]
    @State private var movingBack = false
    @State private var backdropSelections: [MimichBackdropSelection] = []
    @State private var viewerRoutes: Set<SidebarItem> = []
    @State private var navigationScroll = MimichNavigationScroll()
    @State private var pushLayoutTrace = MimichPushLayoutTrace.make()
    @Environment(\.openWindow) private var openWindow
    private var selection: SidebarItem? { navigation.selection }
    private var displayedPage: SidebarItem { navigation.displayedItem }

    init(initialPage: SidebarItem = .library) {
        _navigation = State(initialValue: PageNavigation(selection: initialPage))
    }

    var body: some View {
        windowSurface
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(usesPageControls ? .hidden : .automatic, for: .windowToolbar)
        .environment(\.mimichNavigationScroll, navigationScroll)
        .environment(\.mimichPushLayoutTrace, pushLayoutTrace)
        .environment(\.mimichSearchFieldExpanded, selection == .search && search.expanded)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            windowWidth = width
            toolbarCompact = width < 980
            if !usesPageControls { secondaryBarOffset = 0 }
        }
        .environment(search)
        .environment(\.toolbarCompact, toolbarCompact)
        .environment(\.showsToolbarSearch, false)
        .environment(navigation)
        .modifier(UploadDropModifier(queue: session.services.catalog == nil ? session.upload : nil)) // Upload
        .modifier(AlbumPresentation()) // Albums
        .onChange(of: session.albumActions.navigationAlbumID) { _, id in
            if let id {
                navigation.select(.album(id))
                session.albumActions.navigationAlbumID = nil
            }
        }
        .task(id: MacIntegrationRouter.shared.libraryRequestID) {
            if session.services.catalog == nil { await openLibraryDestination() }
        }
        .focusedSceneValue(\.librarySession, session.services.catalog == nil ? session : nil)
        .focusedSceneValue(\.pageNavigation, navigation)
        .focusedSceneValue(\.searchActions, SearchActions(
            find: { revealSearchControls(); navigation.selectRoot(.search); search.focus() },
            filters: { revealSearchControls(); navigation.selectRoot(.search); showSearchFilters = true }))
        .onReceive(NotificationCenter.default.publisher(for: .viewerShowLibrary, object: session)) { _ in navigation.select(.library) }
        .onChange(of: session.widgetMemoryID, initial: true) { _, id in
            if id != nil { navigation.selectRoot(.explore(.memories)) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .crosslinkShow, object: session)) { note in // Crosslink
            if let item = note.userInfo?["item"] as? Crosslink.Item { showCrosslink(item) }
        }
        // Crosslink: another link came, or the window closed (also on signing out or switching accounts): what this
        // window was still doing for a link is stale. Choosing, pushing and popping pages end it in `PageNavigation`.
        .onReceive(NotificationCenter.default.publisher(for: .crosslinkArrived)) { _ in navigation.links.invalidate() }
        .onReceive(NotificationCenter.default.publisher(for: .peopleChanged, object: session.services)) { note in
            // A retained route carries the person's visibility at the time it opened.
            guard let id = note.userInfo?["hiddenPersonID"] as? String else { return }
            for root in [SidebarItem.discovery, .people] {
                if case .personTimeline(let person) = navigation.card(for: root), person.id == id {
                    navigation.removeCard(.personTimeline(person), from: root)
                }
            }
            session.discardGrid(.person(id))
        }
        .onDisappear { navigation.links.invalidate() }
        .onChange(of: search.submissions) {
            guard selection == .search || !search.query.text.isEmpty else { return }
            session.restartSearch(search.query)
            navigation.selectRoot(.search)
        }
        .onChange(of: selection, initial: true) { previous, newValue in
            if previous == .people, newValue != .people {
                session.browsing.leavePeople()
                if case .personTimeline(let person) = navigation.card(for: .people), person.isHidden {
                    navigation.removeCard(.personTimeline(person), from: .people)
                    session.discardGrid(.person(person.id))
                }
            }
            if let previous, catalogSearches[previous]?.term.isEmpty == true { catalogSearches[previous] = nil }
            if let newValue {
                let tab = MimichTab(item: newValue)
                MimichLayoutLog.event("route tab=\(tab)")
                MimichUITrace.state(tab.traceElement, "selected", true)
            }
            if newValue != .search { showSearchFilters = false }
        }
        .onChange(of: displayedPage, initial: true) { old, page in
            if old != page { session.endSelection() }
            navigationScroll.changeRoute(page)
        }
        .onChange(of: navigation.activeDestination, initial: true) { _, destination in
            session.services.catalog?.launch.browser.page = destination
        }
        .onChange(of: navigation.card(for: navigation.item)) { session.endSelection() }
        .onChange(of: search.expanded) { _, expanded in
            if expanded { revealSearchControls() }
            MimichLayoutLog.event("search fieldExpanded=\(expanded)")
            MimichUITrace.state(.searchField, "expanded", expanded)
        }
        .onChange(of: navigation.path(for: navigation.item).count) {
            navigationScroll.reveal()
            MimichUITrace.changed("navigation.path")
        }
        .onChange(of: session.sharing.receivedPartners.map(\.id)) { previous, ids in
            for id in previous where !ids.contains(id) { session.discardGrid(.partner(id)) }
            guard case .partner(let id) = displayedPage, !ids.contains(id) else { return }
            if navigation.item == displayedPage { navigation.select(.partners) }
            else { navigation.removeCard(displayedPage, from: navigation.item) }
        }
        .onChange(of: search.hasResultsRequest) {
            if displayedPage == .search { navigationScroll.reveal() }
        }
        .transaction { transaction in
            if reduceMotion { transaction.animation = nil; transaction.disablesAnimations = true }
        }
    }

    private var usesPageControls: Bool {
        isPrimaryDestination(displayedPage) && navigation.path(for: displayedPage).isEmpty
    }

    private func isPrimaryDestination(_ item: SidebarItem) -> Bool {
        if item.usesScopedTimelineChrome { return true }
        switch item {
        case .library, .videos, .albums, .album, .discovery, .search, .people, .explore,
             .partners, .sharedLinks, .sharedLinkAssets, .duplicates, .workflows: return true
        default: return false
        }
    }

    private var windowSurface: some View {
        MimichWindowSurface(sharesNativeTitlebar: usesPageControls) { controlsTop in
            MimichPagePush(destination: displayedPage, isBackward: pushesBackward, width: windowWidth,
                            reduceMotion: reduceMotion, previewRoute: { $0.pageTarget },
                            showsPageToolbar: usesPageControls, history: AnyView(historyControls),
                            principal: { title, progress in
                                AnyView(navigationBar(viewerTitle: title, viewerProgress: progress))
                            },
                            performanceWindow: { [weak session = self.session] in session?.macWindow },
                            performanceDestination: { String(describing: MimichTab(item: $0)) },
                            memoryReport: { [weak session = self.session] in session?.timelineMemoryReport() }) { item in
                let isRoot = navigation.path(for: item).isEmpty
                let timeline = isRoot && (item.primaryTimelineSource != nil || item.usesScopedTimelineChrome || item == .explore(.places))
                let map = isRoot && item == .explore(.map)
                let nativeControls = isRoot && isPrimaryDestination(item)
                let top = timeline ? 0 : controlsTop + (map ? 0 : tabStyle.rowHeight)
                let windowToolbarInset = nativeControls && !map && !timeline ? top : nil
                let pageOwnsInset: Bool = switch item {
                case .albums, .album, .search: true // These pages apply toolbar clearance to their own content.
                default: false
                }
                destination(item)
                    .safeAreaPadding(.top, pageOwnsInset ? 0 : windowToolbarInset ?? 0)
                    .pageNavigation(navigation, item: item)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .safeAreaPadding(.top, windowToolbarInset == nil ? top : 0)
                    .environment(\.mimichPrimaryChromeHeight, tabStyle.rowHeight)
                    .environment(\.mimichSecondaryBarOffset, secondaryBarOffset)
                    .environment(\.mimichTimelineChromeTop, timeline ? controlsTop : (map ? 0 : nil))
                    .environment(\.mimichWindowToolbarInset, windowToolbarInset)
                    .environment(\.mimichNativePrimaryToolbar, nativeControls)
                    .environment(\.mimichWindowWidth, windowWidth)
                    .environment(\.mimichBackdropRoute, item)
                    .traceMimichFrame("page")
            }
            .clipShape(MimichPageSlideClip())
            .modifier(PageSwipeNavigation(navigation: navigation, viewerPresented: viewerRoutes.contains(displayedPage), chooseTab: chooseTab))
            .modifier(AccountPasswordBanner())

        } controls: {
            if !usesPageControls { navigationBar() }
        }
        .background {
            MimichBackdrop(selection: backdropSelections.last { $0.route == displayedPage })
        }
        .onPreferenceChange(MimichBackdropSelections.self) { backdropSelections = $0 }
        .onPreferenceChange(MimichViewerRoutes.self) { viewerRoutes = $0 }
    }

    private func pushesBackward(from source: SidebarItem, to target: SidebarItem) -> Bool {
        if MimichTab(item: source) == MimichTab(item: target) { return navigation.isGoingBack }
        return movingBack
    }

    @ViewBuilder private func destination(_ item: SidebarItem) -> some View {
        let catalogSearch = Binding(get: { catalogSearches[item] ?? CatalogSearch() }, set: { catalogSearches[item] = $0 })
        let page = WindowDestinationView(item: item, search: search, showSearchFilters: $showSearchFilters,
                                         catalogSearch: catalogSearch)
        switch item {
        case .library, .videos, .albums, .search, .discovery, .people, .explore(.map), .explore(.places), .explore(.memories):
            page // These pages slide their content below their own fixed controls.
        default:
            if item.usesScopedTimelineChrome { page }
            else { page.mimichSlidingPageContent() }
        }
    }

    private func navigationBar(viewerTitle: AnyView? = nil, viewerProgress: CGFloat = 0) -> some View {
        @Bindable var search = navigation.search
        let alignsSecondary = usesPageControls
        let windowCenter = windowWidth / 2
        let viewerPresented = !alignsSecondary && viewerRoutes.contains(displayedPage)
        let onTabCenter: ((CGFloat) -> Void)? = alignsSecondary && !viewerPresented ? { center in
            secondaryBarOffset = center - windowCenter
        } : nil
        return MimichNavigationBar(navigation: navigation, search: search, choose: chooseTab,
                             viewerPresented: viewerPresented, viewerTitle: viewerTitle, viewerProgress: viewerProgress, onTabCenter: onTabCenter) {
            historyControls
        } promoted: {
            if let source = navigation.item.primaryTimelineSource {
                let model = session.gridModel(for: source)
                MimichTimelineGrouping(current: model.timelineMode, showsContent: false) { mode in
                    MimichUITrace.action(.timelineGrouping, "change")
                    model.changeTimelineMode(mode)
                }
            } else if navigation.item == .search {
                SearchFilterControls(query: $search.query, popover: search.filterPopover, showsContent: false)
            }
        }
        .environment(\.mimichNavigationScroll, navigationScroll)
    }

    private var historyControls: some View {
        MimichBackControl(isAvailable: navigation.canGoBack, action: navigation.goBack)
    }

    private func openLibraryDestination() async {
        let router = MacIntegrationRouter.shared
        guard !Task.isCancelled, router.app?.services === session.services, let destination = router.destination else { return }
        router.destination = nil
        switch destination {
        case .album(let id):
            session.closeViewer()
            navigation.selectRoot(.album(id))
        case .search(let query):
            session.closeViewer()
            navigation.selectRoot(.search)
            search.restore(SearchQuery())
            search.submit(query)
        case .widget(let link):
            await session.openFromWidget(link) { openWindow(id: "widget-photo", value: $0) }
        }
    }

    private func chooseTab(_ tab: MimichTab) {
        MimichUITrace.action(tab.traceElement)
        movingBack = tab.order < MimichTab(item: navigation.item).order
        navigation.selectTab(tab)
        if tab == .search {
            if !search.hasResultsRequest { search.focus() }
            else if !search.text.isEmpty { search.expanded = true }
        }
    }

    private func revealSearchControls() {
        @Bindable var search = navigation.search
        if let active = search.filterPopover.category {
            search.filterPopover.dismiss(active, applyingTo: $search.query)
        }
        navigationScroll.reveal()
    }

    // Crosslink: shows what a link from another app names. `PageNavigation` owns the link's tasks.
    private func showCrosslink(_ item: Crosslink.Item) {
        let session = session
        let client = session.client
        navigation.showCrosslink(item, in: CrosslinkWindow(
            person: { try await client.person($0) },
            personDestination: SidebarItem.personTimeline,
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
    @State private var preview: MimichBrowsePreview?
    let item: SidebarItem
    @Bindable var search: SearchFieldModel
    @Binding var showSearchFilters: Bool
    @Binding var catalogSearch: CatalogSearch

    var body: some View {
        if session.services.catalog != nil, item.requiresVerifiedAccount {
            ContentUnavailableView("Reconnect to continue", systemImage: "wifi.slash")
        } else {
            destination
        }
    }

    @ViewBuilder private var destination: some View {
        switch item {
        case .library:
            AssetGridContainer(source: .library, title: String(localized: "Photos"))
                .modifier(MimichBrowsePresentation(preview: $preview))
        case .discovery:
            MimichLibraryView()
        case .favorites:
            AssetGridContainer(source: .favorites, title: String(localized: "Favorites"))
        case .videos:
            AssetGridContainer(source: .videos, title: String(localized: "Videos"))
        case .archive:
            AssetGridContainer(source: .archive, title: String(localized: "Archive"))
        case .trash:
            AssetGridContainer(source: .trash, title: String(localized: "Recently Deleted"))
        case .people:
            PeopleView(search: $catalogSearch)
        case .albums:
            AlbumsView(search: $catalogSearch)
        case .album(let id):
            AlbumDetailView(id: id, onClose: { navigation.select(.albums) }) // Albums
        case .sharedLinks: SharedLinksView() // Sharing
        case .sharedLinkAssets(let id): SharedLinkAssetsView(linkID: id)
        case .partners: PartnersView() // Sharing
        case .partner(let id): PartnerTimeline(id: id)
        case .duplicates: AssetsDuplicatesView()
        case .largeFiles: AssetGridContainer(source: .largeFiles, title: String(localized: "Large Files"))
        case .geolocation: AssetGridContainer(source: .geolocation, title: String(localized: "Assign Location"))
        case .explore(let page): ExploreView(page: page, search: $catalogSearch) // Explore
        case .scopedTimeline(_, let route):
            AssetGridContainer(source: route.source, title: route.title)
        case .personTimeline(let person):
            PersonDetailView(person: person)
        case .folderTimeline(let node):
            ExploreFolderView(node: node)
        case .workflows:
            ExploreWorkflowsView(workflows: session.libraryWorkflows ?? [])
        case .placeCard:
            EmptyView() // Places renders these destinations inside its card reveal.
        case .search:
            SearchView(query: $search.query, showFilters: $showSearchFilters)
        }
    }
}
