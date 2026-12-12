import Foundation

struct MimmichPrimaryPlacement: Equatable {
    // The native item also hosts the centered page controls when they are promoted.
    private static let maximumSlotExpansion: CGFloat = 472
    // Clearance for the native traffic lights, history item, and account item.
    private static let nativeLeading: CGFloat = 171
    private static let nativeTrailing: CGFloat = 64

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

    static func photosScopeWidth(windowWidth: CGFloat) -> CGFloat {
        min(144, max(72, (windowWidth - 780) / 2 + 72))
    }

    static func nativeSlotWidth(windowWidth: CGFloat, collapsed: CGFloat, timelineToolbar: Bool = false,
                                trailingExtra: CGFloat = 0) -> CGFloat {
        if timelineToolbar {
            // Use the same space budget for View Options on both timelines and for Scope on Photos.
            let clearance = nativeLeading + photosScopeWidth(windowWidth: windowWidth) + nativeTrailing + 52
            return max(collapsed, min(472, windowWidth - clearance))
        }
        return max(collapsed, min(collapsed + maximumSlotExpansion, windowWidth - nativeLeading - nativeTrailing - trailingExtra))
    }

    static func nativeSlotCenter(windowWidth: CGFloat, slotWidth: CGFloat) -> CGFloat {
        windowWidth / 2 - max(nativeLeading, (windowWidth - slotWidth) / 2)
    }

    init(nativeWindowWidth windowWidth: CGFloat, collapsed: CGFloat, requestedSearchWidth: CGFloat, trailingExtra: CGFloat = 0) {
        let slot = Self.nativeSlotWidth(windowWidth: windowWidth, collapsed: collapsed, trailingExtra: trailingExtra)
        leading = max(0, Self.nativeSlotCenter(windowWidth: windowWidth, slotWidth: slot) - collapsed / 2)
        searchWidth = min(requestedSearchWidth, max(0, slot - leading - collapsed))
        width = collapsed + searchWidth
    }
}
