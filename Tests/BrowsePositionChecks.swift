import AppKit
import SwiftUI

/// Exercise the actual SwiftUI scroll hosts, including the toolbar insets used in the app.
@main @MainActor
struct BrowsePositionChecks {
    private struct Node: Identifiable {
        let id: String
        var children: [Node]?
    }

    private struct Outline: View {
        let memory: BrowsePosition
        let ids: [String]
        @State private var expanded: Set<String> = ["root"]

        var body: some View {
            BrowseOutline(roots: [Node(id: "root", children: ids.map { Node(id: $0) })],
                          children: \.children, expanded: $expanded, memory: memory, query: "") { node in
                Text(node.id).frame(height: 42)
            }
        }
    }

    private struct Library: View {
        let memory: BrowsePosition
        let ids = (0..<9).map(String.init)
        @State private var loaded = 0

        var body: some View {
            ScrollView {
                VStack(spacing: 18) {
                    ForEach(ids, id: \.self) { section in
                        let loading = Int(section)! >= loaded
                        VStack {
                            Text(section)
                            ScrollView(.horizontal) {
                                LazyHStack {
                                    ForEach(loading ? [] : ids, id: \.self) { id in
                                        Text(id).frame(width: 140, height: 170).browseItem(id)
                                    }
                                }
                                .scrollTargetLayout()
                            }
                            .contentMargins(.horizontal, 20, for: .scrollContent)
                            .rememberPosition(memory.row(section), ids: loading ? [] : ids, axis: .horizontal, leadingMargin: 20)
                        }
                        .reserveBrowseHeight(loading: loading)
                        .browseSection(section, in: memory)
                    }
                }
                .scrollTargetLayout()
            }
            .rememberPosition(memory, ids: ids)
            .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 35) }
            .safeAreaPadding(.top, 61)
            .task {
                for count in 1...ids.count {
                    try? await Task.sleep(for: .milliseconds(20))
                    guard !Task.isCancelled else { return }
                    loaded = count
                }
            }
        }
    }

    private static func settle(_ seconds: Double = 0.1) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }

    private static func scrollHost(_ view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews {
            if let scroll = scrollHost(child) { return scroll }
        }
        return nil
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let rect = NSRect(x: -8000, y: 0, width: 620, height: 400)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }

        func mount(_ view: some View) -> NSScrollView {
            window.contentView = nil
            let host = NSHostingView(rootView: view)
            host.sizingOptions = []
            host.frame.size = rect.size
            window.contentView = host
            window.setContentSize(rect.size)
            window.orderBack(nil)
            settle(0.35)
            return scrollHost(host)!
        }

        func move(_ scroll: NSScrollView, x: CGFloat = 0, y: CGFloat = 0) {
            scroll.contentView.scroll(to: NSPoint(x: x, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            settle()
        }

        let albums = BrowsePosition()
        let ids = (0..<150).map(String.init)
        func grid(_ scope: BrowseScope = .init(), items: [String] = ids) -> NSScrollView {
            mount(ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170))]) {
                    ForEach(items, id: \.self) { id in
                        // The taller first row changes SwiftUI's estimate after scrolling.
                        Text(id).frame(height: id == "0" ? 150 : 130).browseItem(id)
                    }
                }
                .scrollTargetLayout()
                .padding(.top, 20)
            }
            .rememberPosition(albums, ids: items, scope: scope, thumbnailSize: 170)
            .safeAreaPadding(.top, 61))
        }

        move(grid(), y: 847)
        let home = albums.mark(for: .init())
        precondition(home.id != nil && home.offset == 908)
        for _ in 0..<3 { precondition(grid().contentView.bounds.minY == 847, "Toolbar inset drift") }
        let mine = BrowseScope(filter: "Mine")
        let filtered = grid(mine)
        precondition(filtered.contentView.bounds.minY == -61)
        move(filtered, y: 420)
        precondition(grid(mine).contentView.bounds.minY == 420)
        precondition(grid().contentView.bounds.minY == 847)
        let remaining = grid(items: ids.filter { $0 != home.id })
        precondition(albums.mark(for: .init()).id == home.neighbors.first)
        move(remaining, y: -61)
        precondition(grid().contentView.bounds.minY == -61)

        let library = BrowsePosition()
        let original = mount(Library(memory: library))
        move(scrollHost(original.documentView!)!, x: 251)
        move(original, y: 1120)
        let restored = mount(Library(memory: library))
        precondition(restored.contentView.bounds.minY == 1120)
        move(restored, y: -96)
        precondition(scrollHost(restored.documentView!)!.contentView.bounds.minX == 251)

        let folders = BrowsePosition()
        move(mount(Outline(memory: folders, ids: ids)), y: 847)
        let row = folders.mark(for: .init()).id
        precondition(row != nil)
        let outline = mount(Outline(memory: folders, ids: ids))
        precondition(folders.mark(for: .init()).id == row && outline.contentView.bounds.minY > 0)
        move(outline)
        precondition(folders.mark(for: .init()).id == nil)
        print("Browse position checks passed.")
    }
}
