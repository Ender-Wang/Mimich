import SwiftUI

/// Crosslink on the detail column's `PageNavigation`, the real one and its real link dispatch, with a fake window
/// (selection, person fetch, reveal, alerts). The user choosing a page, pushing or going back, and the window
/// closing, make a link stale: its late answers do nothing, not even an alert. The link's own page and pushes keep it
/// current, without any wait. Stand-ins for the app types the navigation names are at the end.
@main struct CrosslinkPageNavigationChecks {
    @MainActor static func main() async {
        ownPagesKeepLinkCurrent()
        backStaysInActiveTab()
        swipeTabsOnlyAtRoot()
        backDismissesSearchResults()
        restoringSearchHistory()
        explicitRootSelectionClearsDetail()
        userMovesMakeLinkStale()
        await personOpensInOneGo()
        await personLinkGoesStale()
        await slowLinkLosesToNewerLink()
        await assetRevealsWhileCurrent()
        if failures > 0 { print("\(failures) crosslink page navigation checks failed"); exit(1) }
        print("Crosslink page navigation checks passed")
    }

    nonisolated(unsafe) static var failures = 0
    static func check(_ condition: Bool, _ message: String) {
        if !condition { failures += 1; print("FAILED: \(message)") }
    }

    @MainActor static func settle() async { for _ in 0..<50 { await Task.yield() } }

    /// A place link chooses Places and pushes the place's grid at once; the stacks echoing their paths back keep it.
    @MainActor static func ownPagesKeepLinkCurrent() {
        let window = FakeWindow()
        window.navigation.open(GridRoute(source: .library, title: "earlier")) // the user's page before the link
        window.show(.place(.init(city: "Rome", country: "Italy")))
        let ticket: CrosslinkNavigation.Ticket = window.lastTicket
        check(window.selection == .explore(.places), "place: Places chosen \(String(describing: window.selection))")
        check(window.navigation.card(for: .explore(.places)) != nil, "place: grid pushed at once, no wait")
        check(window.navigation.path(for: .library).count == 1, "place: other destinations keep their paths")
        check(window.navigation.links.isCurrent(ticket), "place: own page and push keep the link current")
        // The incoming stack echoes its path; an outgoing stack cannot erase its saved path.
        window.navigation.setPath(window.navigation.path(for: .explore(.places)), for: .explore(.places))
        window.navigation.setPath(NavigationPath(), for: .library)
        check(window.navigation.links.isCurrent(ticket), "place: stacks echoing paths keep the link current")
        check(window.navigation.path(for: .library).count == 1, "place: outgoing stack cannot reset the saved path")

        // The same page shown again: back to its start, then the push.
        window.show(.place(.init(city: "Paris", country: "France")))
        check(window.navigation.card(for: .explore(.places)) == .scopedTimeline(.map,
            CrosslinkDestination.place(.init(city: "Paris", country: "France")).route), "same page: one grid, the new one")
        check(window.navigation.links.isCurrent(window.lastTicket), "same page: link current")
        check(!window.navigation.links.isCurrent(ticket), "same page: the earlier link stale")

        window.show(.page(.albums))
        check(window.selection == .albums && window.navigation.links.isCurrent(window.lastTicket), "page link")

        // A stale link never pushes.
        let stale: CrosslinkNavigation.Ticket = window.lastTicket
        window.userSelects(.people)
        window.navigation.linkOpen(GridRoute(source: .library, title: "late"), ticket: stale)
        check(window.navigation.path(for: .people).isEmpty, "stale link: no push")
    }

    @MainActor static func backStaysInActiveTab() {
        let navigation = PageNavigation(selection: .albums)
        let album = SidebarItem.album("cover")
        navigation.openCard(album)
        navigation.open(GridRoute(source: .favorites, title: "Album items"))
        check(navigation.backStep == .path(.albums, depth: 1), "Preview the top path before the card")

        navigation.select(.library)
        check(!navigation.canGoBack, "switching tabs does not create Back history")
        navigation.goBack()
        check(navigation.item == .library, "Back at home leaves the current tab selected")

        navigation.select(.albums)
        check(navigation.path(for: .albums).count == 1, "the other tab retains its detail")
        navigation.goBack()
        check(navigation.path(for: .albums).isEmpty && navigation.card(for: .albums) == album, "Back pops the pushed path first")
        let ticket = navigation.links.begin()
        check(navigation.backStep == .card(root: .albums, detail: album), "Use the retained Albums catalog")
        check(navigation.links.isCurrent(ticket) && navigation.card(for: .albums) == album, "Peeking preserves the link and album")
        navigation.goBack()
        check(!navigation.links.isCurrent(ticket), "Committing Back invalidates the pending link")
        check(navigation.item == .albums && !navigation.canGoBack, "Back closes the album card and stops at Albums")

        navigation.openCard(album)
        navigation.select(.album("direct"))
        check(navigation.backStep == .page(from: .album("direct"), to: .albums), "A direct album previews its tab home")
        let preview = PageSwipePreview(target: .back(.page(from: .album("direct"), to: .albums)), travel: -400, progress: 0.25)
        check(preview.tabPosition(from: .albums) == 2, "Back leaves the tab highlight in place")
        check(navigation.card(for: .albums, preview: preview) == nil && navigation.card(for: .albums) == album,
              "A direct album previews the grid without forgetting a retained card on cancellation")
        navigation.goBack()
        check(navigation.item == .albums && !navigation.canGoBack, "Back from a direct album opens the Albums catalog")

        navigation.select(.explore(.places))
        let place = SidebarItem.scopedTimeline(.map, GridRoute(source: .library, title: "Country"))
        let city = SidebarItem.scopedTimeline(.map, GridRoute(source: .library, title: "City"))
        navigation.openCard(place)
        navigation.openCard(city, inside: place)
        check(navigation.backStep == .page(from: city, to: place), "A nested preview moves only one level")
        navigation.goBack()
        check(navigation.displayedItem == place, "Back from a nested timeline returns to its parent")
        navigation.goBack()
        check(navigation.displayedItem == .explore(.places), "Back from the parent timeline returns to Places")
        navigation.goBack()
        check(navigation.item == .explore(.map) && !navigation.canGoBack, "Back from Places stops at Map")
    }

    @MainActor static func swipeTabsOnlyAtRoot() {
        let navigation = PageNavigation()
        func targets() -> PageSwipeTargets { navigation.swipeTargets(in: .leftToRight) }
        check(targets() == PageSwipeTargets(right: nil, left: .tab(.videos, page: .videos)), "Photos stops at the first tab")
        navigation.selectTab(.albums)
        let album = SidebarItem.album("Japan")
        navigation.openCard(album)
        check(targets() == PageSwipeTargets(right: .back(.card(root: .albums, detail: album)), left: nil),
              "An album only offers Back")
        navigation.selectTab(.videos)
        let ticket = navigation.links.begin()
        let preview = PageSwipePreview(target: .tab(.albums, page: .albums), travel: 400, progress: 0.25)
        check(targets().left == preview.target && preview.outgoing == -100 && preview.incoming == 300,
              "The next tab enters from the right")
        check(preview.tabPosition(from: .videos) == 1.25, "The tab highlight follows a quarter-page drag")
        var returning = PageSwipePreview(target: .tab(.videos, page: .videos), travel: -400, progress: 0.75)
        check(returning.tabPosition(from: .albums) == 1.25, "The reverse swipe reaches the same position")
        returning.progress = 1
        check(returning.tabPosition(from: .albums) == returning.tabPosition(from: .videos), "Committing the tab keeps the highlight still")
        check(navigation.card(for: .albums, preview: preview) == album && navigation.item == .videos && navigation.links.isCurrent(ticket),
              "Peeking preserves the saved album, current tab and pending link")
        navigation.selectTab(.albums)
        check(navigation.canGoBack && !navigation.links.isCurrent(ticket), "The saved detail is active on commitment")
        navigation.goBack()
        check(targets() == PageSwipeTargets(right: .tab(.videos, page: .videos), left: .tab(.map, page: .explore(.map))),
              "After Back, swiping left goes to Map even if an album was just open")
        check(navigation.swipeTargets(in: .rightToLeft).left == targets().right, "Tab swipes follow visual order")
        navigation.select(.explore(.places))
        let city = SidebarItem.scopedTimeline(.map, GridRoute(source: .library, title: "City"))
        navigation.openCard(city)
        navigation.selectTab(.library)
        check(targets().right == .tab(.map, page: city), "Preview the retained timeline in Map")
        navigation.selectTab(.map)
        check(navigation.displayedItem == city && targets().left == nil, "Selecting the preview restores that exact timeline")
        navigation.selectTab(.search)
        check(targets() == PageSwipeTargets(right: .tab(.library, page: .discovery), left: nil), "Search stops at the last tab")
        navigation.search.submit("Berlin")
        check(targets() == PageSwipeTargets(right: .back(.search), left: nil), "Search results return to the landing page first")
    }

    @MainActor static func backDismissesSearchResults() {
        let navigation = PageNavigation(selection: .search)
        let search = navigation.search
        search.focus()
        search.text = "Munich"
        check(!navigation.canGoBack, "a draft alone leaves Search at its root")
        search.submit(search.text)
        check(navigation.backStep == .search && search.query.text == "Munich", "Preview Search without clearing the query")
        check(navigation.canGoBack, "Back is available before the first result arrives")
        search.collapse()
        check(navigation.canGoBack && search.query.text == "Munich", "collapsing preserves the submitted search")
        navigation.goBack()
        check(!navigation.canGoBack && search.text.isEmpty && !search.hasResultsRequest, "Back dismisses a text search")

        search.query.mode = .fileName
        search.query.sort = .oldest
        search.query.favorites = true
        search.submit("Munich")
        search.submit("")
        check(navigation.canGoBack && search.query.favorites, "clearing text leaves filter-only results")
        navigation.select(.library)
        check(!navigation.canGoBack, "a search in another tab does not expose Back")
        navigation.select(.search)
        navigation.openTimeline(GridRoute(source: .favorites, title: "Favorites"))
        navigation.goBack()
        check(navigation.displayedItem == .search && search.hasResultsRequest, "Back closes the detail before the search")
        search.focus()
        search.text = "draft"
        navigation.goBack()
        check(navigation.item == .search && !navigation.canGoBack, "Back stops on the Search landing page")
        check(search.text.isEmpty && !search.expanded && !search.pendingFocus && !search.hasResultsRequest, "Back clears draft and filters")
        check(search.query.mode == .fileName && search.query.sort == .oldest, "Back preserves search preferences")
    }

    @MainActor static func restoringSearchHistory() {
        let navigation = PageNavigation(selection: .search)
        let search = navigation.search
        var saved = SearchQuery()
        saved.text = "Munich"
        saved.mode = .fileName
        saved.sort = .oldest
        saved.favorites = true
        for startExpanded in [false, true] {
            if startExpanded { search.focus() }
            search.restore(saved)
            check(search.expanded && search.text == "Munich", "history reveals the saved text from either field state")
            check(search.query == saved && navigation.canGoBack, "history restores the full query in one step")
            check(!search.pendingFocus && search.submissions == 0, "history does not request editing or resubmit")
            navigation.goBack()
            check(!search.expanded && search.text.isEmpty && !navigation.canGoBack, "Back resets the restored search")
        }

        search.submit("Munich")
        check(search.expanded, "a window opened with a query shows its text")
        search.collapse()
        search.restore(search.query)
        check(search.expanded, "selecting the same query after Escape reopens the field")
        var place = SearchQuery()
        place.city = "Munich"
        search.restore(place)
        check(!search.expanded && search.text.isEmpty && search.query.city == "Munich" && navigation.canGoBack,
              "filter-only history uses its chip and clears stale text")
    }

    @MainActor static func explicitRootSelectionClearsDetail() {
        let navigation = PageNavigation(selection: .people)
        let detail = SidebarItem.personTimeline("p")
        navigation.openPage(detail)
        navigation.select(.people)
        check(navigation.displayedItem == detail, "selecting the active tab keeps its detail")
        navigation.selectRoot(.people)
        check(navigation.displayedItem == .people && navigation.isGoingBack, "explicit root selection returns from detail")
        check(navigation.card(for: .people) == nil, "explicit root selection clears the detail")
    }

    @MainActor static func userMovesMakeLinkStale() {
        let window = FakeWindow()
        window.show(.place(.init(city: "Rome", country: nil)))
        var path = window.navigation.path(for: .explore(.places))
        path.append(GridRoute(source: .favorites, title: "pushed"))
        window.navigation.setPath(path, for: .explore(.places))
        check(!window.navigation.links.isCurrent(window.lastTicket), "user push: link stale")

        window.show(.place(.init(city: "Rome", country: nil)))
        window.navigation.goBack()
        check(!window.navigation.links.isCurrent(window.lastTicket), "user back: link stale")

        window.show(.page(.people))
        window.userSelects(.albums)
        check(!window.navigation.links.isCurrent(window.lastTicket), "user chooses a page: link stale")
        check(window.navigation.path(for: .people).isEmpty, "user chooses a page: pages start again")

        window.show(.page(.albums))
        window.navigation.open(GridRoute(source: .library, title: "album"))
        check(!window.navigation.links.isCurrent(window.lastTicket), "user opens from a page: link stale")

        window.show(.page(.albums))
        window.userSelects(nil)
        check(!window.navigation.links.isCurrent(window.lastTicket), "selection cleared: link stale")
    }

    /// The person's page and the person are set together once fetched, and the link stays current for the asset.
    @MainActor static func personOpensInOneGo() async {
        let window = FakeWindow()
        let gate = Gate()
        window.personGate = gate
        window.userSelects(.favorites)
        window.show(.asset("a", .person("p")))
        await settle()
        check(window.selection == .favorites, "person: nothing changes before the person comes")
        gate.release()
        await settle()
        check(window.selection == .people, "person: People chosen \(String(describing: window.selection))")
        check(window.navigation.card(for: .people) == .personTimeline("p"), "person: pushed with the page, no wait")
        check(window.reveals == ["a in person p, current"], "person: asset revealed while current \(window.reveals)")
        check(window.navigation.links.isCurrent(window.lastTicket), "person: still current after its own push")
    }

    @MainActor static func personLinkGoesStale() async {
        typealias Move = (FakeWindow) -> Void
        let moves: [(String, Move)] = [
            ("user chooses a page", { $0.userSelects(.albums) }),
            ("user pushes", { window in
                var path = window.navigation.path(for: window.navigation.item)
                path.append(GridRoute(source: .library, title: "x"))
                window.navigation.setPath(path, for: window.navigation.item)
            }),
            ("user opens from a page", { $0.navigation.open(GridRoute(source: .library, title: "x")) }),
            ("window closes or account changes", { $0.navigation.links.invalidate() }), // MainView's onDisappear
            ("another link arrives, even an invalid one", { $0.navigation.links.invalidate() }), // .crosslinkArrived
        ]
        for (name, move) in moves {
            for failing in [false, true] {
                let window = FakeWindow()
                let gate = Gate()
                window.personGate = gate
                window.personFails = failing
                window.userSelects(.library)
                window.show(.asset("a", .person("p")))
                await settle()
                move(window)
                let selection = window.selection
                gate.release()
                await settle()
                let label = "\(name)\(failing ? ", fetch failed" : "")"
                check(window.selection == selection, "\(label): selection kept \(String(describing: window.selection))")
                check(window.navigation.card(for: .people) == nil, "\(label): no person pushed")
                check(window.reveals.isEmpty && window.alerts.isEmpty, "\(label): no reveal or alert \(window.reveals) \(window.alerts)")
            }
        }
        // While current, a failed fetch says so.
        let window = FakeWindow()
        window.personFails = true
        window.show(.person("p"))
        await settle()
        check(window.alerts.count == 1 && window.selection == .library, "current person failed: one alert, no move")
    }

    /// Link A's person comes after link B was shown: B stays.
    @MainActor static func slowLinkLosesToNewerLink() async {
        let window = FakeWindow()
        let gate = Gate()
        window.personGate = gate
        window.show(.person("slow"))
        await settle()
        window.personGate = nil
        window.show(.album("b"))
        gate.release()
        await settle()
        check(window.selection == .album("b"), "newer link stays \(String(describing: window.selection))")
        check(window.navigation.card(for: .people) == nil && window.alerts.isEmpty, "older link: no push, no alert")
        check(window.navigation.links.isCurrent(window.lastTicket), "newer link current")
    }

    @MainActor static func assetRevealsWhileCurrent() async {
        let window = FakeWindow()
        window.show(.asset("a", .album("b")))
        window.show(.asset("c", .search(.init(city: "Rome", country: nil))))
        window.show(.asset("d", nil))
        check(window.reveals == ["a in album b, current", "c in search, current", "d in library, current"],
              "assets: revealed with a current ticket \(window.reveals)")
        check(window.selection == .library, "asset without context: Library")
    }
}

@MainActor final class Gate {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var open = false
    func wait() async {
        if open { return }
        await withCheckedContinuation { waiting.append($0) }
    }
    func release() {
        open = true
        for continuation in waiting { continuation.resume() }
        waiting.removeAll()
    }
}

struct FakePerson: Hashable { let id: String }

/// A library window using the same destination owner as MainView.
@MainActor final class FakeWindow {
    let navigation = PageNavigation()
    var selection: SidebarItem? { navigation.selection }
    var personGate: Gate?
    var personFails = false
    var reveals: [String] = []
    var alerts: [String] = []
    private(set) var lastTicket: CrosslinkNavigation.Ticket!

    func userSelects(_ item: SidebarItem?) {
        navigation.select(item)
    }

    func show(_ item: Crosslink.Item) {
        lastTicket = navigation.showCrosslink(item, in: CrosslinkWindow<FakePerson>(
            person: { [unowned self] id in
                await personGate?.wait()
                if personFails { throw URLError(.badServerResponse) }
                return FakePerson(id: id)
            },
            personDestination: { .personTimeline($0.id) },
            reveal: { [unowned self] id, source, ticket in
                reveals.append("\(id) in \(source.label), \(navigation.links.isCurrent(ticket) ? "current" : "stale")")
            },
            cannotShow: { [unowned self] error in alerts.append("\(error)") }))
    }
}

// Stand-ins for the app's types that the navigation names.

enum ExplorePage: Hashable { case map, places }

enum MimmichTab: Int, CaseIterable {
    case photos, videos, albums, map, library, search
    var order: Int { rawValue }

    init(item: SidebarItem) {
        switch item {
        case .library: self = .photos
        case .videos: self = .videos
        case .search: self = .search
        case .album, .albums: self = .albums
        case .explore: self = .map
        case .scopedTimeline(let tab, _): self = tab
        default: self = .library
        }
    }

    var destination: SidebarItem {
        switch self {
        case .photos: .library
        case .videos: .videos
        case .search: .search
        case .albums: .albums
        case .map: .explore(.map)
        case .library: .discovery
        }
    }
}

enum SidebarItem: Hashable {
    case library, videos, discovery, favorites, people, albums, archive, search
    case album(String)
    case explore(ExplorePage)
    case scopedTimeline(MimmichTab, GridRoute)
    case personTimeline(String)

    var isWindowPageDetail: Bool {
        switch self {
        case .scopedTimeline, .personTimeline: true
        default: false
        }
    }
}

enum AssetType: String { case video = "VIDEO" }
struct AssetResponse: Decodable {}
enum ImmichClient {
    struct SearchPage { var page: Int?; var cursor: String? }
}
@Observable final class LibrarySession {
    struct Features { let smartSearch = true }
    let features = Features()
}
final class SearchFilterPopoverState { var category: String? }
enum MimmichUITrace {
    enum Element { case searchCollapse }
    static func action(_ element: Element) {}
}

enum GridSource: Hashable {
    case library, favorites, archive
    case album(String), person(String)
    case filteredSearch(SearchQuery)

    var label: String {
        switch self {
        case .library: "library"
        case .favorites: "favorites"
        case .archive: "archive"
        case .album(let id): "album \(id)"
        case .person(let id): "person \(id)"
        case .filteredSearch: "search"
        }
    }
}

struct AssetGridContainer: View {
    let source: GridSource
    let title: String
    var body: some View { Text(verbatim: title) }
}
