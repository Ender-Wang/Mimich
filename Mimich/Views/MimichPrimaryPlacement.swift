import Foundation

struct MimichPrimaryPlacement: Equatable {
    // The native item also hosts the centered page controls when they are promoted.
    private static let maximumSlotExpansion: CGFloat = 472
    // Clearance for the traffic lights and account item. The leading tools include Back.
    private static let nativeLeading: CGFloat = 92
    private static let nativeTrailing: CGFloat = 64
    private static let minimumTabWidth: CGFloat = 40

    let leading: CGFloat
    let width: CGFloat
    let searchWidth: CGFloat

    init(available: CGFloat, collapsed: CGFloat, requestedSearchWidth: CGFloat) {
        let side: CGFloat = 80
        let base = min(collapsed, max(0, available))
        leading = max(0, (available - base) / 2)
        let trailingSpace = max(0, available - side - leading - base)
        searchWidth = min(requestedSearchWidth, trailingSpace)
        width = base + searchWidth
    }

    static func spaceBeforeTabs(windowWidth: CGFloat, collapsed: CGFloat) -> CGFloat {
        (windowWidth - collapsed) / 2 - nativeLeading
    }

    static func leadingLimit(windowWidth: CGFloat, count: CGFloat, gaps: CGFloat,
                             minimumSearchWidth: CGFloat, trailingExtra: CGFloat) -> CGFloat {
        let minimum = minimumTabWidth * (count - 1) + gaps + minimumSearchWidth
        return windowWidth - nativeLeading - nativeTrailing - trailingExtra - minimum
    }

    static func nativeSlotWidth(windowWidth: CGFloat, collapsed: CGFloat, leadingExtra: CGFloat = 0,
                                trailingExtra: CGFloat = 0) -> CGFloat {
        max(collapsed, min(collapsed + maximumSlotExpansion, windowWidth - nativeLeading - leadingExtra - nativeTrailing - trailingExtra))
    }

    static func nativeTabWidthLimit(windowWidth: CGFloat, count: CGFloat, gaps: CGFloat, minimumSearchWidth: CGFloat,
                                    leadingExtra: CGFloat, trailingExtra: CGFloat) -> CGFloat {
        let slot = nativeSlotWidth(windowWidth: windowWidth, collapsed: minimumTabWidth * count + gaps,
                                   leadingExtra: leadingExtra, trailingExtra: trailingExtra)
        // Search replaces the last tab and grows to the right. Keep room for it even
        // when centering the strip leaves some of the slot unused on the left.
        let trailing = windowWidth / 2 - nativeTrailing - trailingExtra
        let fittingSlot = (slot - minimumSearchWidth - gaps) / (count - 1)
        let fittingRight = (trailing - minimumSearchWidth - gaps / 2) / (count / 2 - 1)
        return max(minimumTabWidth, min(fittingSlot, fittingRight))
    }

    private static func nativeSlotCenter(windowWidth: CGFloat, slotWidth: CGFloat, leadingExtra: CGFloat, trailingExtra: CGFloat) -> CGFloat {
        let origin = min(max(nativeLeading + leadingExtra, (windowWidth - slotWidth) / 2), windowWidth - nativeTrailing - trailingExtra - slotWidth)
        return windowWidth / 2 - origin
    }

    private init(leading: CGFloat, width: CGFloat) {
        self.leading = leading
        self.width = width
        searchWidth = 0
    }

    func collapsed() -> Self { Self(leading: leading, width: width - searchWidth) }

    init(nativeWindowWidth windowWidth: CGFloat, collapsed: CGFloat, requestedSearchWidth: CGFloat,
         leadingExtra: CGFloat = 0, trailingExtra: CGFloat = 0, minimumSearchExpansion: CGFloat = 0) {
        let slot = Self.nativeSlotWidth(windowWidth: windowWidth, collapsed: collapsed, leadingExtra: leadingExtra, trailingExtra: trailingExtra)
        let center = Self.nativeSlotCenter(windowWidth: windowWidth, slotWidth: slot, leadingExtra: leadingExtra, trailingExtra: trailingExtra)
        let centered = max(0, center - collapsed / 2)
        leading = min(centered, max(0, slot - collapsed - minimumSearchExpansion))
        searchWidth = min(requestedSearchWidth, max(0, slot - leading - collapsed))
        width = collapsed + searchWidth
    }
}
