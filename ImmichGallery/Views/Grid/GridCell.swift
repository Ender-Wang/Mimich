import SwiftUI

/// Resolve the View Options count before reserving space beside the cells.
struct GridColumns: Equatable {
    let count: Int
    let width: CGFloat
    let spacing: CGFloat
    let reservedWidth: CGFloat

    init(width: CGFloat, size: Double, spacing: CGFloat, reserving reservedWidth: CGFloat = 0) {
        count = max(1, Int((width + spacing) / (CGFloat(size) + spacing)))
        self.width = max(0, width - reservedWidth)
        self.spacing = spacing
        self.reservedWidth = reservedWidth
    }

    var tileSide: CGFloat { max(0, (width - spacing * CGFloat(count - 1)) / CGFloat(count)) }

    var items: [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 0), spacing: spacing, alignment: .top), count: count)
    }
}

/// Exactly one view per grid cell, whatever its content. A cell whose content may be zero or several views (a
/// `Group` with `if #available` inside an `if`) makes a lazy grid build every cell before the one
/// `ScrollViewProxy.scrollTo` looks for, to count its views: zooming, which keeps the first visible photo in place,
/// took seconds deep in a large library. A layout container is statically one view; a custom `View` wrapping one
/// isn't, so this returns the `ZStack` itself.
func gridCell<Content: View>(@ViewBuilder _ content: () -> Content) -> ZStack<Content> {
    ZStack(content: content)
}

/// A photo keeps its scroll target when it moves, but its visible position must reflect the new index.
struct GridCellKey: Identifiable, Equatable {
    let section: String
    let index: Int
    let asset: String?

    enum ID: Hashable {
        case asset(String)
        case placeholder(String, Int)
        case row(JustifiedGallery.Row.ID)
    }

    var id: ID {
        if let asset { return .asset(asset) }
        return .placeholder(section, index)
    }
}

extension JustifiedGallery.Row {
    var scrollID: GridCellKey.ID { .row(id) }
}

/// Keep the reference photo in viewport coordinates while SwiftUI replaces the lazy grid.
@Observable final class GridReflow {
    enum Pass { case initial, requested, corrected }

    let origins: [String: CGRect]
    let viewport: CGRect
    private(set) var pass = Pass.initial

    init(origins: [String: CGRect], viewport: CGRect) {
        self.origins = origins
        self.viewport = viewport
    }

    /// A deep grid can initially build a different month. Request the missing
    /// row once, then allow one correction using its measured height.
    func correction(for key: GridCellKey, frame: CGRect?, scale: CGFloat, estimatedHeight: @autoclosure () -> CGFloat) -> UnitPoint? {
        guard pass != .corrected, let id = key.asset, let origin = origins[id] else { return nil }
        guard let frame else {
            guard pass == .initial else { return nil }
            pass = .requested
            return alignment(for: key, rowHeight: estimatedHeight())
        }
        guard abs(frame.minY - origin.minY) * scale > 1 else { return nil }
        pass = .corrected
        return alignment(for: key, rowHeight: frame.height)
    }

    func alignment(for key: GridCellKey, rowHeight: CGFloat) -> UnitPoint {
        guard let id = key.asset, let frame = origins[id] else { return .topLeading }
        // ScrollPosition aligns the same fraction of the row and the viewport.
        // A partially scrolled row can legitimately have a negative fraction.
        let travel = viewport.height - rowHeight
        guard abs(travel) > 1 else { return .topLeading }
        return UnitPoint(x: 0, y: (frame.minY - viewport.minY) / travel)
    }

    /// A row's HStack would cover a photo crossing it. Draw the moving tiles as
    /// siblings so the longest horizontal paths can pass above their neighbors.
    @MainActor func layer<Tile: View>(frames: [String: CGRect], @ViewBuilder tile: @escaping (String) -> Tile) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(frames.keys.sorted(), id: \.self) { id in
                if let frame = frames[id] {
                    let travel = self.origins[id].map { abs(frame.midX - $0.midX) } ?? 0
                    let edge = frame.midY < self.viewport.midY ? -frame.maxY : self.viewport.maxY - frame.minY
                    tile(id)
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                        .zIndex(travel)
                        .transition(.offset(y: edge))
                }
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension ScrollViewProxy {
    /// Animating through offscreen months makes the lazy grid load them along the way.
    /// Their new headers and row breaks invalidate the animation's estimated endpoint.
    func jumpToGridAsset(_ id: String, target: GridCellKey.ID, visible: [GridCellKey], animated: Bool) {
        let nearby = visible.contains { $0.asset == id }
        withAnimation(animated && nearby ? .smooth(duration: 0.28) : nil) {
            scrollTo(target, anchor: .top)
        }
    }
}

/// During a bucket load SwiftUI's scroll target list can contain both placeholders and their replacements.
/// Collect visibility from the cells in the current layout instead.
struct VisibleGridCells: PreferenceKey {
    static let defaultValue: [GridCellKey] = []

    static func reduce(value: inout [GridCellKey], nextValue: () -> [GridCellKey]) {
        value.append(contentsOf: nextValue())
    }
}

/// SwiftUI may lay out a lazy grid more than once before it displays a frame.
/// Deliver the latest sample on the next main loop turn, skipping superseded layouts.
struct GridLayoutSample<Value: Equatable>: NSViewRepresentable {
    let value: Value
    let update: @MainActor (Value) -> Void

    @MainActor final class Coordinator {
        var pending: GridLayoutSample?
        var delivered: Value?

        func flush() {
            guard let sample = pending else { return }
            pending = nil
            guard delivered != sample.value else { return }
            delivered = sample.value
            sample.update(sample.value)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let relay = context.coordinator
        if relay.pending == nil {
            guard relay.delivered != value else { return }
            DispatchQueue.main.async { [weak relay] in relay?.flush() }
        }
        relay.pending = self
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.pending = nil
    }
}

extension View {
    /// A single layout pass may replace whole rows of placeholders with photos. Publish only
    /// the current set after layout, without binding intermediate preferences back to the grid.
    func onVisibleGridCells(_ update: @escaping @MainActor ([GridCellKey]) -> Void) -> some View {
        backgroundPreferenceValue(VisibleGridCells.self) { keys in
            GridLayoutSample(value: keys, update: update)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
    }
}

struct GridCellVisibility: ViewModifier {
    let key: GridCellKey
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .onScrollVisibilityChange(threshold: 0.3) { visible = $0 }
            .preference(key: VisibleGridCells.self, value: visible ? [key] : [])
    }
}
