import SwiftUI

/// The active destination and detail paths for one library window.
@MainActor @Observable final class PageNavigation {
    /// Each destination keeps its stack when another destination is active.
    private var paths: [SidebarItem: NavigationPath] = [:]
    private var cards: [SidebarItem: [SidebarItem]] = [:]
    let search = SearchFieldModel()
    private var tabDestinations: [MimichTab: SidebarItem] = [:]
    private(set) var selection: SidebarItem? {
        willSet {
            if let selection { tabDestinations[MimichTab(item: selection)] = selection }
        }
    }
    private(set) var isGoingBack = false
    var item: SidebarItem { selection ?? .library }
    var displayedItem: SidebarItem { displayedItem(for: item) }
    /// Place cards render inside their parent and cannot open as standalone pages.
    var activeDestination: SidebarItem {
        guard let detail = cards[item]?.last else { return item }
        if case .placeCard = detail { return item }
        return detail
    }

    private func displayedItem(for item: SidebarItem) -> SidebarItem {
        if let stack = cards[item], stack.first?.isWindowPageDetail == true, let page = stack.last { return page }
        return item
    }
    /// Crosslink: what a link is still doing in this window (fetching a person, loading a grid as far as a photo).
    /// The user moving (choosing a page, pushing, going back) makes it stale; the link's own pages do not.
    @ObservationIgnored let links = CrosslinkNavigation()

    init(selection: SidebarItem? = .library) {
        self.selection = selection
    }

    func path(for item: SidebarItem) -> NavigationPath { paths[item] ?? NavigationPath() }

    // Keep each stack's binding stable when both pages redraw during a transition.
    fileprivate subscript(path item: SidebarItem) -> NavigationPath {
        get { path(for: item) }
        set { setPath(newValue, for: item) }
    }

    func card(for item: SidebarItem, inside parent: SidebarItem? = nil, preview: PageSwipePreview? = nil) -> SidebarItem? {
        // A page returning to a catalog must preview the catalog itself, even if a direct link
        // bypassed an older card or the outgoing timeline still occupies this tab's stack.
        if case .back(.page(_, let target)) = preview?.target, target == item { return nil }
        guard let stack = cards[item] else { return nil }
        guard let parent else { return stack.first }
        guard let index = stack.firstIndex(of: parent) else { return nil }
        return stack.dropFirst(index + 1).first
    }

    private var tabHome: SidebarItem { MimichTab(item: item).destination }

    /// Resolve Back without popping anything. A cancelled preview must leave the stack and pending links intact.
    enum BackStep: Equatable {
        case path(SidebarItem, depth: Int)
        case card(root: SidebarItem, detail: SidebarItem)
        case page(from: SidebarItem, to: SidebarItem)
        case search
    }

    var backStep: BackStep? {
        let depth = path(for: item).count
        if depth > 0 { return .path(item, depth: depth) }
        if let stack = cards[item], let detail = stack.last {
            if stack.first?.isWindowPageDetail == true {
                return .page(from: detail, to: stack.dropLast().last ?? item)
            }
            return .card(root: item, detail: detail)
        }
        if item == .search && search.hasResultsRequest { return .search }
        return item == tabHome ? nil : .page(from: item, to: tabHome)
    }

    var canGoBack: Bool { backStep != nil }

    /// Details own Back exclusively. Only a root can expose its neighboring tabs.
    func swipeTargets(in direction: LayoutDirection) -> PageSwipeTargets {
        Self.swipeTargets(tab: MimichTab(item: item), backStep: backStep, direction: direction) {
            displayedItem(for: destination(for: $0))
        }
    }

    static func swipeTargets(tab: MimichTab, backStep: BackStep?, direction: LayoutDirection,
                             destination: (MimichTab) -> SidebarItem) -> PageSwipeTargets {
        if let backStep { return PageSwipeTargets(right: .back(backStep), left: nil) }
        let tabs = MimichTab.allCases
        let index = tab.order
        func neighbor(_ offset: Int) -> PageSwipeTarget? {
            guard tabs.indices.contains(index + offset) else { return nil }
            let tab = tabs[index + offset]
            return .tab(tab, page: destination(tab))
        }
        let next = direction == .leftToRight ? 1 : -1
        return PageSwipeTargets(right: neighbor(-next), left: neighbor(next))
    }

    /// The stack's own changes: the user pushing or going back on the page shown.
    func setPath(_ path: NavigationPath, for item: SidebarItem) {
        guard item == self.item, path != self.path(for: item) else { return }
        links.invalidate()
        paths[item] = path
    }

    func open<Value: Hashable>(_ value: Value) {
        links.invalidate()
        push(value)
    }

    func openCard(_ destination: SidebarItem, inside parent: SidebarItem? = nil) {
        let stack = cards[item] ?? []
        guard paths[item]?.isEmpty != false, !stack.contains(destination) else { return }
        if let parent, stack.last != parent { return }
        links.invalidate()
        isGoingBack = false
        cards[item] = parent == nil ? [destination] : stack + [destination]
    }

    func openTimeline(_ route: GridRoute) {
        openPage(.scopedTimeline(MimichTab(item: item), route))
    }

    func openPage(_ page: SidebarItem) {
        openCard(page, inside: displayedItem == item ? nil : displayedItem)
    }

    func openLinkedPage(_ page: SidebarItem, ticket: CrosslinkNavigation.Ticket) {
        guard links.isCurrent(ticket) else { return }
        cards[item] = [page]
    }

    func removeCard(_ destination: SidebarItem, from root: SidebarItem) {
        guard cards[root]?.first == destination else { return }
        cards[root] = nil
        paths[root] = nil
        if item == root { links.invalidate() }
    }

    private func destination(for tab: MimichTab) -> SidebarItem {
        tab == MimichTab(item: item) ? item : tabDestinations[tab] ?? tab.destination
    }

    func selectTab(_ tab: MimichTab) { select(destination(for: tab)) }

    func select(_ selection: SidebarItem?) {
        guard self.selection != selection else { return }
        links.invalidate()
        isGoingBack = false
        self.selection = selection
    }

    func selectRoot(_ item: SidebarItem) {
        let returning = self.item == item && displayedItem != item
        links.invalidate()
        linkShow(item)
        isGoingBack = returning
    }

    /// Crosslink: a link shows a page from its start, staying current.
    func linkShow(_ item: SidebarItem) {
        isGoingBack = false
        selection = item
        paths[item] = nil
        cards[item] = nil
    }

    func goBack() {
        guard let backStep else { return }
        links.invalidate()
        switch backStep {
        case .path: paths[item]?.removeLast()
        case .card: cards[item]?.removeLast()
        case .page(_, let parent):
            if cards[item]?.isEmpty == false { cards[item]?.removeLast() }
            else { linkShow(parent) }
        case .search: search.dismissResults()
        }
        isGoingBack = true
    }

    /// Crosslink: a link pushes onto the page it shows, at once, if it is still current.
    func linkOpen<Value: Hashable>(_ value: Value, ticket: CrosslinkNavigation.Ticket) {
        guard links.isCurrent(ticket) else { return }
        push(value)
    }

    private func push<Value: Hashable>(_ value: Value) {
        var path = path(for: item)
        path.append(value)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { paths[item] = path }
    }
}

/// A grid opened from a page: a city, a tag, a folder, a partner, a spot on the map.
struct GridRoute: Hashable {
    let source: GridSource
    let title: String
}

enum PageSwipeTarget: Equatable {
    case back(PageNavigation.BackStep)
    case tab(MimichTab, page: SidebarItem)
}

struct PageSwipeTargets: Equatable {
    let right: PageSwipeTarget?
    let left: PageSwipeTarget?
}

struct PageSwipePreview: Equatable {
    let target: PageSwipeTarget
    /// Signed starting offset of the incoming page.
    let travel: CGFloat
    var progress: CGFloat
    var outgoing: CGFloat { -travel * progress }
    var incoming: CGFloat { outgoing + travel }

    /// Keep the highlight on the same fractional step as the pages, even through selection handoff.
    func tabPosition(from active: MimichTab) -> CGFloat {
        guard case .tab(let target, _) = target else { return CGFloat(active.order) }
        return CGFloat(active.order) + CGFloat(target.order - active.order) * progress
    }

    var pageTarget: SidebarItem? {
        switch target {
        case .back(.page(_, let page)), .tab(_, let page): page
        default: nil
        }
    }
}

extension EnvironmentValues {
    @Entry var pageSwipePreview: PageSwipePreview?
}

extension View {
    /// The detail column's navigation, without the slide.
    func pageNavigation(_ navigation: PageNavigation, item: SidebarItem) -> some View {
        modifier(PageStack(navigation: navigation, item: item))
    }
}

private struct PageStack: ViewModifier {
    @Environment(\.pageSwipePreview) private var preview
    @Bindable var navigation: PageNavigation
    let item: SidebarItem

    func body(content: Content) -> some View {
        let path = navigation.path(for: item)
        let sliding = preview?.target == .back(.path(item, depth: path.count)) ? preview : nil
        ZStack {
            if let sliding {
                stack(content, path: .constant(parent(of: path)))
                    .offset(x: sliding.incoming)
                    .accessibilityHidden(true)
            }
            stack(content, path: $navigation[path: item])
                .offset(x: sliding?.outgoing ?? 0)
        }
        .transaction(value: navigation.path(for: item).count) { transaction in
            transaction.disablesAnimations = true
            transaction.animation = nil
        }
        .environment(navigation)
    }

    private func parent(of path: NavigationPath) -> NavigationPath {
        var parent = path
        parent.removeLast()
        return parent
    }

    private func stack(_ content: Content, path: Binding<NavigationPath>) -> some View {
        NavigationStack(path: path) {
            content.navigationDestination(for: GridRoute.self) { route in
                AssetGridContainer(source: route.source, title: route.title)
            }
        }
    }
}
