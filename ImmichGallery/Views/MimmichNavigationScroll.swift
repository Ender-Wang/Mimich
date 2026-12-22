import SwiftUI

@MainActor @Observable
final class MimmichNavigationScroll {
    // The native toolbar and the scrolling pages share window coordinates.
    var leadingToolsFrame = CGRect.zero
    var primaryTabsLeading: CGFloat = 0

    // Per-event travel belongs to the gesture. Toolbar views only observe its settled docking value.
    @ObservationIgnored private var state = NavigationScrollState()
    @ObservationIgnored private(set) var dockRevision = 0
    private var docked = false
    private var toolbarDocked = false
    private(set) var route: SidebarItem?
    private var held = false

    func docked(for route: SidebarItem?) -> Bool { route == self.route && docked }

    func toolbarDocked(for route: SidebarItem?) -> Bool { route == self.route && toolbarDocked }

    func finishDocking(_ revision: Int, for route: SidebarItem?) {
        guard docked(for: route), revision == dockRevision else { return }
        toolbarDocked = true
    }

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
        updateDocking()
    }

    func resetGesture(for route: SidebarItem?) {
        if route == self.route { state.resetGesture() }
    }

    func reveal() {
        state.reveal()
        updateDocking()
    }

    private func updateDocking() {
        guard docked != state.docked else { return }
        dockRevision += 1
        toolbarDocked = false
        docked = state.docked
    }
}

extension EnvironmentValues {
    @Entry var mimmichNavigationScroll: MimmichNavigationScroll?
    @Entry var mimmichSearchFieldExpanded = false
}

struct MimmichScrollMetrics: Equatable {
    let distance: CGFloat
    let topInset: CGFloat
    let width: CGFloat

    var offset: CGFloat { distance - topInset }
}

private struct VerticalScrollDistance: PreferenceKey {
    static let defaultValue: CGFloat? = nil

    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = value ?? nextValue()
    }
}

extension View {
    /// Measure from the scroll content's padded top, including during elastic scrolling.
    func reportMimmichScrollDistance() -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: VerticalScrollDistance.self, value: proxy.bounds(of: .scrollView(axis: .vertical))?.minY)
            }
        }
    }

    func trackMimmichNavigationScroll(_ enabled: Bool = true,
                                      onScroll: ((MimmichScrollMetrics) -> Void)? = nil) -> some View {
        modifier(MimmichNavigationScrollTracking(enabled: enabled, onScroll: onScroll))
    }

    func dockMimmichSecondaryBar(_ enabled: Bool = true) -> some View {
        modifier(MimmichSecondaryDock(enabled: enabled))
    }
}

private struct MimmichNavigationScrollTracking: ViewModifier {
    private struct Viewport: Equatable {
        let width: CGFloat
        let topInset: CGFloat
    }

    @Environment(LibrarySession.self) private var session: LibrarySession?
    @Environment(\.mimmichNavigationScroll) private var scroll
    @Environment(\.mimmichBackdropRoute) private var route
    @State private var phase = ScrollPhase.idle
    @State private var performanceRun: UUID?
    @State private var viewport: Viewport?
    @State private var lastDistance: CGFloat?
    let enabled: Bool
    let onScroll: ((MimmichScrollMetrics) -> Void)?

    func body(content: Content) -> some View {
        content
            .transformEnvironment(\.mimmichHoverSuppressed) { $0 = $0 || phase.isScrolling }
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
                if new == .interacting || new == .idle || new == .animating { scroll?.resetGesture(for: route) }
            }
            .onScrollGeometryChange(for: Viewport.self) {
                Viewport(width: $0.containerSize.width, topInset: $0.contentInsets.top)
            } action: { _, value in viewport = value }
            // Lazy layout can revise the offset several times per frame. Docking and restoration
            // must agree on the final distance, even when the grid changes height mid-scroll.
            .backgroundPreferenceValue(VerticalScrollDistance.self) { distance in
                if let distance, let viewport {
                    let metrics = MimmichScrollMetrics(distance: distance, topInset: viewport.topInset, width: viewport.width)
                    GridLayoutSample(value: metrics) { metrics in
                        onScroll?(metrics)
                        let previous = lastDistance
                        lastDistance = metrics.distance
                        guard let previous, previous != metrics.distance, enabled else { return }
                        let work = route == .library ? MimmichPerformanceTrace.startPhotosWork(in: session?.macWindow) : nil
                        defer { MimmichPerformanceTrace.photosWorkFinished(work, .geometry) }
                        if route == .library, MimmichPerformanceTrace.fixesPhotosChrome { return }
                        scroll?.scroll(from: previous, to: metrics.distance, phase: phase, route: route)
                    }
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                }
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
    @Environment(\.mimmichNativePrimaryToolbar) private var usesNativeToolbar
    @State private var offset: CGFloat = 0
    let enabled: Bool

    func body(content: Content) -> some View {
        let docked = enabled && scroll?.docked(for: route) == true
        let docksInTitlebar = docked && usesNativeToolbar
        content
            .offset(y: offset)
            // The page keeps drawing this row. The native toolbar takes over input after it arrives.
            .allowsHitTesting(!docksInTitlebar)
            .accessibilityHidden(docksInTitlebar)
            .onChange(of: docked, initial: true) { _, docked in
                let target = docked ? -MimmichChromeMetrics.dockTravel : 0
                let revision = scroll?.dockRevision
                let finish = {
                    if docked, usesNativeToolbar, let revision { scroll?.finishDocking(revision, for: route) }
                }
                if reduceMotion || offset == target {
                    offset = target
                    finish()
                } else {
                    withAnimation(MimmichChromeMetrics.dockAnimation, completionCriteria: .logicallyComplete) {
                        offset = target
                    } completion: {
                        finish()
                    }
                }
            }
    }
}

struct MimmichPageSlideClip: Shape {
    func path(in rect: CGRect) -> Path {
        // The secondary bar docks above the page. Clip sliding pages on the other three edges.
        Path(CGRect(x: rect.minX, y: rect.minY - 82, width: rect.width, height: rect.height + 82))
    }
}
