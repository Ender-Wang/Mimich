import SwiftUI

/// The host tracks hover over its full hit area. Only the revealed control animates.
struct MimmichHoverReveal<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isVisible: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack {
            if isVisible {
                content()
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: isVisible)
        .allowsHitTesting(isVisible)
        .accessibilityHidden(!isVisible)
    }
}
