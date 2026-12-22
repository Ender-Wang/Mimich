import SwiftUI

extension View {
    /// Native macOS lists estimate row heights. Restore the row by ID instead
    /// of replaying an offset computed for a different set of measured rows.
    func rememberListPosition(_ position: BrowsePosition, ids: [String], scope: BrowseScope = .init()) -> some View {
        modifier(ListRestoration(memory: position, ids: ids, scope: scope)).id(scope)
    }

    func browseListRow(_ id: String) -> some View {
        modifier(BrowseListRow(id: id)).id(id)
    }
}

private struct VisibleRows: PreferenceKey {
    static let defaultValue: [String] = []
    static func reduce(value: inout [String], nextValue: () -> [String]) { value += nextValue() }
}

private struct BrowseListRow: ViewModifier {
    let id: String
    @State private var visible = false
    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: Bool.self) { proxy in
                // List materializes only a small window of rows. Keep the first
                // one that has not passed the top edge and a few successors.
                proxy.frame(in: .scrollView).maxY > 0
            } action: { visible = $0 }
            .preference(key: VisibleRows.self, value: visible ? [id] : [])
    }
}

/// Explicit disclosure bindings keep the original tree intact during a flat search.
struct BrowseOutline<Node: Identifiable, Row: View>: View where Node.ID == String {
    let roots: [Node]
    let children: KeyPath<Node, [Node]?>
    @Binding var expanded: Set<String>
    let memory: BrowsePosition
    let query: String
    @ViewBuilder let row: (Node) -> Row

    var body: some View {
        List {
            branches(roots)
        }
        .rememberListPosition(memory, ids: visibleIDs(roots), scope: BrowseScope(query: query))
    }

    private func visibleIDs(_ nodes: [Node]) -> [String] {
        nodes.flatMap { node in
            guard query.isEmpty, expanded.contains(node.id), let next = node[keyPath: children] else { return [node.id] }
            return [node.id] + visibleIDs(next)
        }
    }

    private func branches(_ nodes: [Node]) -> some View {
        ForEach(nodes) { node in
            if query.isEmpty, let next = node[keyPath: children] {
                DisclosureGroup(isExpanded: Binding(get: { expanded.contains(node.id) }, set: { open in
                    if open { expanded.insert(node.id) } else { expanded.remove(node.id) }
                })) {
                    AnyView(branches(next))
                } label: { row(node).browseListRow(node.id) }
            } else {
                row(node).browseListRow(node.id)
            }
        }
    }
}

private struct ListRestoration: ViewModifier {
    let memory: BrowsePosition
    let ids: [String]
    let scope: BrowseScope
    @State private var restored = false

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .suppressHoverWhileScrolling()
                .onPreferenceChange(VisibleRows.self) { visible in
                    guard restored, let first = visible.first else { return }
                    memory.update(scope) {
                        $0.id = first == ids.first ? nil : first
                        $0.neighbors = $0.id == nil ? [] : Array(visible.dropFirst().prefix(4))
                    }
                }
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting || phase == .tracking { restored = true }
                }
                .task(id: ids.isEmpty) {
                    guard !ids.isEmpty, !restored else { return }
                    let mark = memory.mark(for: scope)
                    await Task.yield()
                    guard !Task.isCancelled, !restored else { return }
                    if let id = mark.target(in: ids) { proxy.scrollTo(id, anchor: .top) }
                    restored = true
                }
        }
    }
}
