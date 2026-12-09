import Foundation

struct MimmichPrimaryPlacement: Equatable {
    private static let maximumSearchWidth: CGFloat = 236
    // Clearance for the native traffic lights, history item, and account item.
    private static let nativeLeading: CGFloat = 171
    private static let nativeTrailing: CGFloat = 64

    let leading: CGFloat
    let width: CGFloat
    let searchWidth: CGFloat

    init(available: CGFloat, collapsed: CGFloat, searching: Bool) {
        let side: CGFloat = 80
        let base = min(collapsed, max(0, available))
        searchWidth = searching ? min(Self.maximumSearchWidth, max(0, available - side * 2 - base)) : 0
        width = base + searchWidth
        let centered = (available - base) / 2
        let trailingLimit = available - side - width
        leading = searching ? max(0, min(centered, trailingLimit)) : max(0, centered)
    }

    static func nativeSlotWidth(windowWidth: CGFloat, collapsed: CGFloat) -> CGFloat {
        max(collapsed, min(collapsed + 2 * maximumSearchWidth, windowWidth - nativeLeading - nativeTrailing))
    }

    init(nativeWindowWidth windowWidth: CGFloat, collapsed: CGFloat, searching: Bool) {
        let slot = Self.nativeSlotWidth(windowWidth: windowWidth, collapsed: collapsed)
        let slotX = max(Self.nativeLeading, (windowWidth - slot) / 2)
        leading = max(0, (windowWidth - collapsed) / 2 - slotX)
        searchWidth = searching ? min(Self.maximumSearchWidth, max(0, slot - leading - collapsed)) : 0
        width = collapsed + searchWidth
    }
}
