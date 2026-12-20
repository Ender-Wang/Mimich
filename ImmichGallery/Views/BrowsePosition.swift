import SwiftUI

/// One unrestricted position plus the current refinement. Typing a query must
/// neither grow a history of prefixes nor destroy the original position.
struct BrowseScope: Hashable {
    var query = ""
    var filter = ""
    var order = ""

    var restricted: Bool { !query.isEmpty || !filter.isEmpty }
}

@MainActor
final class BrowsePosition {
    struct Mark {
        var id: String?
        var neighbors: [String] = []
        var index: Int?
        var offset: CGFloat = 0
        var size: CGSize = .zero
        var thumbnailSize: Double?
        var page = 1
        var focus: String?

        func target(in ids: [String]) -> String? {
            if let id, ids.contains(id) { return id }
            return neighbors.first(where: ids.contains)
        }
    }

    private var home = Mark()
    private var filtered = Mark()
    private var scope = BrowseScope()
    private var rows: [String: BrowsePosition] = [:]
    private var rowHeight: CGFloat?

    func placeholderHeight(loading: Bool) -> CGFloat? { loading ? rowHeight : nil }
    func measure(height: CGFloat) { rowHeight = height }

    func row(_ key: String) -> BrowsePosition {
        if let existing = rows[key] { return existing }
        let position = BrowsePosition()
        rows[key] = position
        return position
    }

    func discardFiltered() { filtered = Mark() }

    func mark(for next: BrowseScope) -> Mark {
        if next.order != scope.order { home = Mark() }
        if next != scope { discardFiltered() }
        scope = next
        return next.restricted ? filtered : home
    }

    func update(_ current: BrowseScope, _ change: (inout Mark) -> Void) {
        guard current == scope else { return }
        if current.restricted { change(&filtered) }
        else { change(&home) }
    }
}

extension EnvironmentValues {
    @Entry var browseRowPosition: BrowsePosition?
}

extension View {
    func browseItem(_ id: String) -> some View {
        modifier(BrowseItem(id: id)).id(id)
    }

    func browseSection(_ id: String, in memory: BrowsePosition) -> some View {
        environment(\.browseRowPosition, memory.row(id)).browseItem(id)
    }

    /// Reuse only the last measured height while the row reloads. This lets the
    /// parent restore immediately even when its rows finish in a different order.
    func reserveBrowseHeight(loading: Bool) -> some View {
        modifier(BrowsePlaceholder(loading: loading))
    }

    /// Apply to a scroll view with a scrollTargetLayout and stable String IDs.
    func rememberPosition(_ memory: BrowsePosition, ids: [String], scope: BrowseScope = .init(),
                          axis: Axis = .vertical, thumbnailSize: Double? = nil, leadingMargin: CGFloat = 0) -> some View {
        modifier(BrowseRestoration(memory: memory, ids: ids, scope: scope, axis: axis, thumbnailSize: thumbnailSize,
                                   leadingMargin: leadingMargin))
            .id(scope)
    }
}

private struct BrowsePlaceholder: ViewModifier {
    @Environment(\.browseRowPosition) private var row
    let loading: Bool

    func body(content: Content) -> some View {
        content
            .frame(minHeight: row?.placeholderHeight(loading: loading), alignment: .top)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if !loading { row?.measure(height: height) }
            }
    }
}

private struct VisibleBrowseItems: PreferenceKey {
    static let defaultValue: [String] = []
    static func reduce(value: inout [String], nextValue: () -> [String]) { value += nextValue() }
}

private struct BrowseItem: ViewModifier {
    let id: String
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
            .preference(key: VisibleBrowseItems.self, value: visible ? [id] : [])
    }
}

private struct BrowseRestoration: ViewModifier {
    let memory: BrowsePosition
    let ids: [String]
    let scope: BrowseScope
    let axis: Axis
    let thumbnailSize: Double?
    let leadingMargin: CGFloat
    @State private var position = ScrollPosition()
    @State private var restored = false

    private var anchor: UnitPoint { axis == .vertical ? .top : .leading }

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onPreferenceChange(VisibleBrowseItems.self) { visible in
                guard restored, let id = visible.first, let index = ids.firstIndex(of: id) else { return }
                memory.update(scope) { mark in
                    mark.id = id
                    mark.index = index
                    mark.neighbors = Array(visible.dropFirst().prefix(4))
                    if mark.neighbors.isEmpty {
                        // A large review card can occupy the entire viewport.
                        mark.neighbors = Array(ids.dropFirst(index + 1).prefix(1))
                        if index > 0 { mark.neighbors.append(ids[index - 1]) }
                    }
                }
            }
            .transformPreference(VisibleBrowseItems.self) { $0.removeAll() }
            .onScrollGeometryChange(for: ScrollGeometry?.self) { geometry in
                // A rail can measure its cards several times before SwiftUI applies its margins.
                // Only restore against the final scroll origin and a populated row.
                guard !ids.isEmpty, geometry.contentInsets.leading >= leadingMargin,
                      geometry.contentSize.width > 0, geometry.contentSize.height > 0 else { return nil }
                return geometry
            } action: { old, geometry in
                guard let geometry else { return }
                let size = geometry.contentSize
                if restored {
                    if old?.contentOffset != geometry.contentOffset {
                        record(geometry)
                        if position.point != nil { position = ScrollPosition() }
                    }
                    return
                }
                restored = true
                let mark = memory.mark(for: scope)
                guard mark.offset > 0, let id = mark.target(in: ids) else { return }
                // Lazy grids estimate the height of unseen rows. Their width
                // and thumbnail setting determine the column layout.
                let sameLayout = mark.thumbnailSize == thumbnailSize &&
                    (thumbnailSize == nil ? size == mark.size : size.width == mark.size.width)
                if sameLayout, id == mark.id, ids.firstIndex(of: id) == mark.index {
                    if axis == .vertical { position.scrollTo(y: mark.offset) }
                    else { position.scrollTo(x: mark.offset) }
                } else {
                    position.scrollTo(id: id, anchor: anchor)
                }
            }
            .onScrollPhaseChange { _, phase, context in
                if phase == .interacting || phase == .tracking { restored = true }
                if phase == .idle { record(context.geometry) }
            }
    }

    private func record(_ geometry: ScrollGeometry) {
        guard restored, !ids.isEmpty else { return }
        // ScrollPosition measures distance from the padded origin. Geometry
        // reports a negative offset at rest under the toolbar or a row margin.
        let offset = axis == .vertical
            ? geometry.contentOffset.y + geometry.contentInsets.top
            : geometry.contentOffset.x + geometry.contentInsets.leading
        memory.update(scope) { mark in
            mark.offset = max(0, offset)
            mark.size = geometry.contentSize
            mark.thumbnailSize = thumbnailSize
        }
    }
}
