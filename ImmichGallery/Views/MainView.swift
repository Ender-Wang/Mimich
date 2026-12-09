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
                    ToolbarItem(id: "windowAccount", placement: .primaryAction) {
                        AccountMenu(services: session.services, compact: true)
                    }
                    .customizationBehavior(.disabled)
                }
                if viewerRoutes.contains(navigation.item) || !navigationScroll.docked(for: navigation.item) {
                    mimmichPrincipalItem(id: "windowTabs") { navigationBar(nativeWindowWidth: windowWidth) }
                }
            }
        }
        .toolbarBackgroundVisibility(usesPageControls ? .hidden : .automatic, for: .windowToolbar)
        .environment(\.mimmichNavigationScroll, navigationScroll)
        .environment(\.mimmichSearchFieldExpanded, selection == .search && search.expanded)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            windowWidth = width
            toolbarCompact = width < 980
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
            find: { navigationScroll.reveal(); navigation.select(.search); search.focus() },
            filters: { navigationScroll.reveal(); navigation.select(.search); showSearchFilters = true }))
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
                MimmichLayoutLog.event("route tab=\(MimmichTab(item: newValue))")
                navigationScroll.changeRoute(newValue)
                tabDestinations[MimmichTab(item: newValue)] = newValue
            }
            if newValue != .search { showSearchFilters = false }
        }
        .onChange(of: search.expanded) { _, expanded in MimmichLayoutLog.event("search fieldExpanded=\(expanded)") }
        .onChange(of: navigation.path(for: navigation.item).count) { navigationScroll.reveal() }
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

    private var isMapRoot: Bool { navigation.item == .explore(.map) && navigation.path(for: navigation.item).isEmpty }

    private var isTimelineRoot: Bool {
        (navigation.item == .library || navigation.item == .videos) && navigation.path(for: navigation.item).isEmpty
    }

    private var usesPageControls: Bool {
        guard navigation.path(for: navigation.item).isEmpty else { return false }
        switch navigation.item {
        case .library, .videos, .albums, .explore(.map), .discovery, .search: return true
        default: return false
        }
    }

    private var windowSurface: some View {
        MimmichWindowSurface(sharesNativeTitlebar: usesPageControls) { controlsTop in
            ZStack {
                WindowDestinationView(item: navigation.item, search: search,
                                      submittedSearch: $submittedSearch, searchQuery: $searchQuery,
                                      showSearchFilters: $showSearchFilters)
                    .pageNavigation(navigation, item: navigation.item)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, isTimelineRoot ? 0 : controlsTop + (isMapRoot ? 0 : tabStyle.rowHeight))
                    .environment(\.mimmichPrimaryChromeHeight, tabStyle.rowHeight)
                    .environment(\.mimmichTimelineChromeTop, isTimelineRoot ? controlsTop : nil)
                    .environment(\.mimmichSharesWindowControls, usesPageControls && controlsTop == 0)
                    .environment(\.mimmichNativePrimaryToolbar, usesPageControls)
                    .environment(\.mimmichBackdropRoute, navigation.item)
                    .id(navigation.item)
                    .transition(pageTransition)
                    .traceMimmichFrame("page")
                    .modifier(AccountPasswordBanner())
            }
            .clipShape(MimmichPageSlideClip())
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.36), value: navigation.item)

        } controls: {
            if !usesPageControls { navigationBar() }
        }
        .background {
            MimmichBackdrop(selection: backdropSelections.last { $0.route == navigation.item })
        }
        .onPreferenceChange(MimmichBackdropSelections.self) { backdropSelections = $0 }
        .onPreferenceChange(MimmichViewerRoutes.self) { viewerRoutes = $0 }
    }

    private func navigationBar(nativeWindowWidth: CGFloat? = nil) -> some View {
        MimmichNavigationBar(navigation: navigation, search: search, choose: chooseTab, nativeWindowWidth: nativeWindowWidth,
                             viewerPresented: viewerRoutes.contains(navigation.item)) { historyControls }
            .environment(\.mimmichNavigationScroll, navigationScroll)
    }

    private var historyControls: some View {
        MimmichHistoryControls(navigation: navigation,
                              back: { movingBack = true; navigation.goBack() },
                              forward: { movingBack = false; navigation.goForward() })
    }

    private var pageTransition: AnyTransition {
        if reduceMotion { return .identity }
        return .asymmetric(insertion: .move(edge: movingBack ? .leading : .trailing),
                           removal: .move(edge: movingBack ? .trailing : .leading))
    }

    private func chooseTab(_ tab: MimmichTab) {
        movingBack = tab.order < MimmichTab(item: navigation.item).order
        navigation.select(tabDestinations[tab] ?? tab.destination)
        if tab == .search { search.focus() }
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
