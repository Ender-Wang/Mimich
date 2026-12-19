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
