import SwiftUI

/// The active destination and detail paths for one library window.
@MainActor @Observable final class PageNavigation {
    /// Each destination keeps its stack when another destination is active.
    private var paths: [SidebarItem: NavigationPath] = [:]
    private var cards: [SidebarItem: [SidebarItem]] = [:]
    private var forwardCards: [SidebarItem: [SidebarItem]] = [:]
    private var previous: [SidebarItem] = []
    private var following: [SidebarItem] = []
    private var forwardPaths: [SidebarItem: [NavigationPath]] = [:]
    private(set) var selection: SidebarItem?
    private(set) var isGoingBack = false
    var item: SidebarItem { selection ?? .library }
    var displayedItem: SidebarItem {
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
    func card(for item: SidebarItem, inside parent: SidebarItem? = nil) -> SidebarItem? {
        guard let stack = cards[item] else { return nil }
        guard let parent else { return stack.first }
        guard let index = stack.firstIndex(of: parent) else { return nil }
        return stack.dropFirst(index + 1).first
    }

    var canGoBack: Bool { !path(for: item).isEmpty || cards[item]?.last != nil || !previous.isEmpty }
    var canGoForward: Bool { !(forwardPaths[item]?.isEmpty ?? true) || forwardCards[item]?.last != nil || !following.isEmpty }

    /// The stack's own changes: the user pushing or going back on the page shown.
    func setPath(_ path: NavigationPath, for item: SidebarItem) {
        let old = self.path(for: item)
        guard item == self.item, path != old else { return }
        links.invalidate()
        if path.count < old.count {
            forwardPaths[item, default: []].append(old)
        } else {
            forwardPaths[item] = nil
            forwardCards[item] = nil
            following.removeAll()
        }
        paths[item] = path
    }

    func open<Value: Hashable>(_ value: Value) {
        links.invalidate()
        forwardPaths[item] = nil
        forwardCards[item] = nil
        following.removeAll()
        push(value)
    }

    func openCard(_ destination: SidebarItem, inside parent: SidebarItem? = nil) {
        let stack = cards[item] ?? []
        guard paths[item]?.isEmpty != false, !stack.contains(destination) else { return }
        if let parent, stack.last != parent { return }
        links.invalidate()
        isGoingBack = false
        forwardCards[item] = nil
        forwardPaths[item] = nil
        following.removeAll()
        cards[item] = parent == nil ? [destination] : stack + [destination]
    }

    func openTimeline(_ route: GridRoute) {
        openPage(.scopedTimeline(MimmichTab(item: item), route))
    }

    func openPage(_ page: SidebarItem) {
        openCard(page, inside: displayedItem == item ? nil : displayedItem)
    }

    func openLinkedPage(_ page: SidebarItem, ticket: CrosslinkNavigation.Ticket) {
        guard links.isCurrent(ticket) else { return }
        cards[item] = [page]
    }

    func removeCard(_ destination: SidebarItem, from root: SidebarItem) {
        if forwardCards[root]?.contains(destination) == true {
            forwardCards[root] = nil
            forwardPaths[root] = nil
        }
        guard cards[root]?.first == destination else { return }
        cards[root] = nil
        paths[root] = nil
        forwardPaths[root] = nil
        if item == root { links.invalidate() }
    }

    func select(_ selection: SidebarItem?) {
        guard self.selection != selection else { return }
        links.invalidate()
        isGoingBack = false
        changeSelection(to: selection)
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
        changeSelection(to: item)
        paths[item] = nil
        forwardPaths[item] = nil
        cards[item] = nil
        forwardCards[item] = nil
    }

    func goBack() {
        guard canGoBack else { return }
        links.invalidate()
        isGoingBack = true
        var path = path(for: item)
        if !path.isEmpty {
            forwardPaths[item, default: []].append(path)
            path.removeLast()
            paths[item] = path
        } else if let card = cards[item]?.popLast() {
            forwardCards[item, default: []].append(card)
        } else if let destination = previous.popLast() {
            following.append(item)
            selection = destination
        }
    }

    func goForward() {
        guard canGoForward else { return }
        links.invalidate()
        isGoingBack = false
        if let card = forwardCards[item]?.popLast() {
            cards[item, default: []].append(card)
        } else if let path = forwardPaths[item]?.popLast() {
            paths[item] = path
        } else if let destination = following.popLast() {
            previous.append(item)
            selection = destination
        }
    }

    private func changeSelection(to selection: SidebarItem?) {
        if item != (selection ?? .library) {
            previous.append(item)
            if previous.count > 64 { previous.removeFirst() }
            following.removeAll()
        }
        self.selection = selection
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

extension View {
    /// The detail column's navigation, without the slide.
    func pageNavigation(_ navigation: PageNavigation, item: SidebarItem) -> some View {
        let path = Binding(get: { navigation.path(for: item) }, set: { navigation.setPath($0, for: item) })
        return NavigationStack(path: path) {
            self.navigationDestination(for: GridRoute.self) { route in
                AssetGridContainer(source: route.source, title: Text(verbatim: route.title))
            }
        }
        .transaction(value: navigation.path(for: item).count) { transaction in
            transaction.disablesAnimations = true
            transaction.animation = nil
        }
        .environment(navigation)
    }
}
