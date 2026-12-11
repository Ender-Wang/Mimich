import SwiftUI

@MainActor @Observable
final class MimmichNavigationScroll {
    // Per-event travel belongs to the gesture. Toolbar views only observe its settled docking value.
    @ObservationIgnored private var state = NavigationScrollState()
    private var docked = false
    private(set) var route: SidebarItem?
    private var held = false

    func docked(for route: SidebarItem?) -> Bool { route == self.route && docked }

    func changeRoute(_ route: SidebarItem) {
        self.route = route
        held = false
        reveal()
    }

    func hold(_ value: Bool, for route: SidebarItem?) {
        if route == self.route { held = value }
    }

    func scroll(from previous: CGFloat, to current: CGFloat, phase: ScrollPhase, route: SidebarItem?) {
        guard route == self.route, !held, phase == .interacting || phase == .decelerating else { return }
        state.scroll(from: previous, to: current, userDriven: true)
        if updateDocking() {
            MimmichLayoutLog.event("navigation docked=\(docked) scrollY=\(Int(current))")
            MimmichUITrace.state(.timelineGrouping, "docked", docked)
        }
    }

    func gestureEnded(for route: SidebarItem?) {
        if route == self.route { state.endGesture() }
    }

    func reveal() {
        state.reveal()
        updateDocking()
    }

    @discardableResult private func updateDocking() -> Bool {
        guard docked != state.docked else { return false }
        docked = state.docked
        return true
    }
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
    @Environment(LibrarySession.self) private var session: LibrarySession?
    @Environment(\.mimmichNavigationScroll) private var scroll
    @Environment(\.mimmichBackdropRoute) private var route
    @State private var phase = ScrollPhase.idle
    @State private var performanceRun: UUID?
    let enabled: Bool

    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { _, new in
                phase = new
                if new == .idle {
                    endPerformanceScroll()
                } else if performanceRun == nil {
                    let source: String? = route == .library ? "photos" : (route == .videos ? "videos" : nil)
                    let report: (() -> MemoryOwnershipReport?)? = source == nil ? nil : { [weak timelineSession = session] in
                        timelineSession?.timelineMemoryReport()
                    }
                    performanceRun = MimmichPerformanceTrace.begin(.scroll, in: session?.macWindow, source: source, timelineReport: report)
                }
                switch new {
                case .idle: MimmichUITrace.changed("scroll.phase.idle")
                case .tracking: MimmichUITrace.changed("scroll.phase.tracking")
                case .interacting: MimmichUITrace.changed("scroll.phase.interacting")
                case .decelerating: MimmichUITrace.changed("scroll.phase.decelerating")
                case .animating: MimmichUITrace.changed("scroll.phase.animating")
                @unknown default: break
                }
                if new == .idle || new == .animating { scroll?.gestureEnded(for: route) }
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { old, new in
                let work = route == .library ? MimmichPerformanceTrace.startPhotosWork(in: session?.macWindow) : nil
                defer { MimmichPerformanceTrace.photosWorkFinished(work, .geometry) }
                if route == .library, MimmichPerformanceTrace.fixesPhotosChrome { return }
                if enabled { scroll?.scroll(from: old, to: new, phase: phase, route: route) }
            }
            .onDisappear { endPerformanceScroll(outcome: "hidden") }
    }

    private func endPerformanceScroll(outcome: String = "settled") {
        MimmichPerformanceTrace.end(performanceRun, outcome: outcome)
        performanceRun = nil
    }
}

private struct MimmichSecondaryDock: ViewModifier {
    @Environment(\.mimmichNavigationScroll) private var scroll
    @Environment(\.mimmichBackdropRoute) private var route
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let enabled: Bool

    func body(content: Content) -> some View {
        let docked = enabled && scroll?.docked(for: route) == true
        let offset = (MimmichChromeMetrics.primaryRowHeight + MimmichChromeMetrics.secondaryRowHeight) / 2
        content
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
