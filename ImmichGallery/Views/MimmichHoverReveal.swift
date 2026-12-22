import SwiftUI

private extension EnvironmentValues {
    @Entry var mediaHovered = false
}

extension View {
    /// Track the original hit area, including a card's caption. Only its artwork moves.
    func mimmichMediaTarget(enabled: Bool = true) -> some View {
        modifier(MediaHoverTarget(enabled: enabled))
    }

    /// Apply inside the existing crop, before badges, selection and transition anchors.
    func mimmichMediaZoom(selected: Bool = false) -> some View {
        modifier(MediaZoom(selected: selected))
    }

    func mimmichHoverCover<S: Shape>(in shape: S, selected: Bool = false) -> some View {
        modifier(HoverCover(shape: shape, selected: selected))
    }

    func suppressHoverWhileScrolling() -> some View {
        modifier(ScrollingHoverSuppression())
    }
}

private struct ScrollingHoverSuppression: ViewModifier {
    @State private var scrolling = false

    func body(content: Content) -> some View {
        content
            .transformEnvironment(\.mimmichHoverSuppressed) { $0 = $0 || scrolling }
            .onScrollPhaseChange { _, phase in scrolling = phase.isScrolling }
    }
}

private struct MediaHoverTarget: ViewModifier {
    @Environment(\.isEnabled) private var interactive
    @Environment(\.mimmichHoverSuppressed) private var suppressed
    @State private var inside = false
    let enabled: Bool

    func body(content: Content) -> some View {
        content
            .environment(\.mediaHovered, inside && enabled && interactive && !suppressed)
            .onHover { inside = $0 }
            .onDisappear { inside = false }
    }
}

private struct MediaZoom: ViewModifier {
    @Environment(\.mediaHovered) private var hovered
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let selected: Bool

    func body(content: Content) -> some View {
        let active = hovered && !selected
        content
            .animation(.mimmichHover(active)) { artwork in
                artwork.scaleEffect(active && !reduceMotion ? 1.035 : 1)
            }
            .overlay {
                Color.white.opacity(active ? (reduceMotion ? 0.12 : 0.045) : 0)
                    .animation(.mimmichHover(active), value: active)
                    .allowsHitTesting(false)
            }
    }
}

private struct HoverCover<S: Shape>: ViewModifier {
    @Environment(\.mediaHovered) private var hovered
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let shape: S
    let selected: Bool

    func body(content: Content) -> some View {
        let raised = hovered && !selected && !reduceMotion
        content
            .mimmichMediaZoom(selected: selected)
            .clipShape(shape)
            .background {
                ZStack {
                    if raised {
                        shape.fill(.black.opacity(0.22))
                            .shadow(color: .black, radius: 4, y: 2)
                            .transition(.opacity)
                    }
                }
                .animation(.mimmichHover(raised), value: raised)
                .allowsHitTesting(false)
            }
    }
}

/// The host tracks hover over its full hit area. Only the revealed control animates.
struct MimmichHoverReveal<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mediaHovered) private var hovered
    let alwaysVisible: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        let isVisible = alwaysVisible || hovered
        ZStack {
            if isVisible {
                content()
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .animation(.mimmichHover(isVisible), value: isVisible)
        .allowsHitTesting(isVisible)
        .accessibilityHidden(!isVisible)
    }
}
