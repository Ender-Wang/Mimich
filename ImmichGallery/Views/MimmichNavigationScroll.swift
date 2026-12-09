import SwiftUI

@MainActor @Observable
final class MimmichNavigationScroll {
    private var state = NavigationScrollState()
    private(set) var primaryHeight: CGFloat = 61
    private(set) var route: SidebarItem?
    private var held = false

    func docked(for route: SidebarItem?) -> Bool { route == self.route && state.docked }

    func changeRoute(_ route: SidebarItem) {
        self.route = route
        held = false
        reveal()
    }

    func resize(_ height: CGFloat) { primaryHeight = height }

    func hold(_ value: Bool, for route: SidebarItem?) {
        if route == self.route { held = value }
    }

    func scroll(from previous: CGFloat, to current: CGFloat, phase: ScrollPhase, route: SidebarItem?) {
        guard route == self.route, !held, phase == .interacting || phase == .decelerating else { return }
        state.scroll(from: previous, to: current, userDriven: true)
    }

    func gestureEnded(for route: SidebarItem?) {
        if route == self.route { state.endGesture() }
    }

    func reveal() { state.reveal() }
}

extension EnvironmentValues {
    @Entry var mimmichNavigationScroll: MimmichNavigationScroll?
    @Entry var mimmichSearchFieldExpanded = false
}

extension View {
    func trackMimmichNavigationScroll(_ enabled: Bool = true) -> some View {
        modifier(MimmichNavigationScrollTracking(enabled: enabled))
    }

    func dockMimmichSecondaryBar(_ enabled: Bool = true) -> some View {
        modifier(MimmichSecondaryDock(enabled: enabled))
    }
}

private struct MimmichNavigationScrollTracking: ViewModifier {
    @Environment(\.mimmichNavigationScroll) private var scroll
    @Environment(\.mimmichBackdropRoute) private var route
    @State private var phase = ScrollPhase.idle
    let enabled: Bool

    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { _, new in
                phase = new
                if new == .idle || new == .animating { scroll?.gestureEnded(for: route) }
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { old, new in
                if enabled { scroll?.scroll(from: old, to: new, phase: phase, route: route) }
            }
    }
}

private struct MimmichSecondaryDock: ViewModifier {
    @Environment(\.mimmichNavigationScroll) private var scroll
    @Environment(\.mimmichBackdropRoute) private var route
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var height: CGFloat = 38
    let enabled: Bool

    func body(content: Content) -> some View {
        let docked = enabled && scroll?.docked(for: route) == true
        let offset = ((scroll?.primaryHeight ?? 61) + height) / 2
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .offset(y: docked ? -offset : 0)
            .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: docked)
    }
}

struct MimmichPageSlideClip: Shape {
    func path(in rect: CGRect) -> Path {
        // The secondary bar docks above the page. Clip sliding pages on the other three edges.
        Path(CGRect(x: rect.minX, y: rect.minY - 82, width: rect.width, height: rect.height + 82))
    }
}
