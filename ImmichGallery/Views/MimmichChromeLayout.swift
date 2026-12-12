import AppKit
import SwiftUI

enum MimmichChromeMetrics {
    static let titlebarHeight: CGFloat = 52
    static let primaryRowHeight: CGFloat = 54
    static let secondaryRowHeight: CGFloat = 42
    // Distance between the native principal item at y = 26 and the secondary row at y = 75.
    static let dockTravel: CGFloat = 49
    static let dockAnimation = Animation.smooth(duration: 0.24)
    static let primaryPillHeight: CGFloat = 38
    static let compactPillHeight: CGFloat = 34
    static let pillVerticalInset: CGFloat = 3
    static let pillClusterInset: CGFloat = 4
    static let pillLabelInset: CGFloat = 10
    static let windowSideInset: CGFloat = 16
    // AppKit already gives a trailing item in the unified toolbar a 4 pt inset.
    static let toolbarTrailingPadding: CGFloat = windowSideInset - 4
    static let dateRowInset: CGFloat = 8
    static let albumSearchTitle: LocalizedStringResource = "Search Albums"

    static var pageToolsClearance: CGFloat {
        // The expanded Album Search and the two album actions need the most space.
        let title = String(localized: albumSearchTitle) as NSString
        let fieldWidth = title.size(withAttributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]).width
        return max(470, 380 + ceil(fieldWidth))
    }

    static let primaryControlHeight = primaryPillHeight - 2 * pillVerticalInset
    static let compactControlHeight = compactPillHeight - 2 * pillVerticalInset
    static let secondaryPillTopInset = (secondaryRowHeight - compactPillHeight) / 2
}

struct MimmichWindowSurface<Page: View, Controls: View>: View {
    var sharesNativeTitlebar = false
    @ViewBuilder let page: (CGFloat) -> Page
    @ViewBuilder let controls: () -> Controls
    @State private var nativeInset = MimmichChromeMetrics.titlebarHeight

    private var controlsTop: CGFloat {
        if sharesNativeTitlebar, nativeInset <= MimmichChromeMetrics.titlebarHeight { return 0 }
        return max(MimmichChromeMetrics.titlebarHeight, nativeInset)
    }

    var body: some View {
        ZStack(alignment: .top) {
            page(controlsTop).frame(maxWidth: .infinity, maxHeight: .infinity)
            controls().padding(.top, controlsTop).zIndex(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea(.container, edges: .top)
        .background {
            // Read the system safe area outside the shell so a native tab strip still has room.
            Color.clear.onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top }
                action: { nativeInset = $0 }
        }
    }
}

extension EnvironmentValues {
    @Entry var mimmichTimelineChromeTop: CGFloat?
    @Entry var mimmichSharesWindowControls = false
    @Entry var mimmichNativePrimaryToolbar = false
    @Entry var mimmichWindowWidth: CGFloat = 780
    @Entry var mimmichPageViewerPresented = false
    @Entry var mimmichOwnsPageToolbar = false
    @Entry var mimmichPageTransferOffset: CGFloat = 0
    @Entry var mimmichPageControlsOpacity = 1.0
    @Entry var mimmichPagePushInProgress = false
}

/// Keep both routes mounted until the push finishes. The window toolbar sits outside these layers.
struct MimmichPagePush<Route: Hashable, Page: View>: View {
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.mimmichPushLayoutTrace) private var layoutTrace
    let destination: Route
    let backward: Bool
    let width: CGFloat
    let reduceMotion: Bool
    let performanceWindow: () -> NSWindow?
    let performanceDestination: (Route) -> String?
    let memoryReport: (() -> MemoryOwnershipReport?)?
    @ViewBuilder let page: (Route) -> Page

    private struct Push {
        let source: Route
        let target: Route
        let travel: CGFloat
    }

    private struct Motion {
        let id = UUID()
        let endpoint: CGFloat
    }

    @State private var current: Route
    @State private var push: Push?
    @State private var progress: CGFloat = 0
    @State private var motion: Motion?
    @State private var pending: (route: Route, backward: Bool)?
    @State private var performanceRun: UUID?

    init(destination: Route, backward: Bool, width: CGFloat, reduceMotion: Bool, performanceWindow: @escaping () -> NSWindow? = { nil },
         performanceDestination: @escaping (Route) -> String? = { _ in nil }, memoryReport: (() -> MemoryOwnershipReport?)? = nil,
         @ViewBuilder page: @escaping (Route) -> Page) {
        self.destination = destination
        self.backward = backward
        self.width = width
        self.reduceMotion = reduceMotion
        self.performanceWindow = performanceWindow
        self.performanceDestination = performanceDestination
        self.memoryReport = memoryReport
        self.page = page
        _current = State(initialValue: destination)
    }

    var body: some View {
        ZStack {
            ForEach(push.map { [$0.source, $0.target] } ?? [current], id: \.self) { route in
                let incoming = route == push?.target
                let interactive = push == nil && route == destination
                page(route)
                    .environment(\.mimmichPagePerformanceRun, incoming ? performanceRun : nil)
                    .environment(\.mimmichPagePushInProgress, push != nil)
                    // Keep the native slots registered until the page that owns them is replaced.
                    .environment(\.mimmichOwnsPageToolbar, route == current)
                    .environment(\.mimmichPageTransferOffset, (push?.travel ?? 0) * ((incoming ? 1 : 0) - progress))
                    .environment(\.mimmichPageControlsOpacity, incoming ? progress : 1 - progress)
                    .allowsHitTesting(interactive)
                    .accessibilityHidden(!interactive)
                    .onAppear {
                        if incoming { MimmichPerformanceTrace.destinationMounted(performanceRun) }
                    }
                    .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
                        if size.width >= width - 1, size.height > 0, route == push?.target, motion == nil {
                            MimmichPerformanceTrace.destinationLaidOut(performanceRun)
                            animate(to: 1)
                        }
                    }
            }
        }
        .onChange(of: destination) { _, route in select(route, backward: backward) }
        .onChange(of: width) { if push != nil { settle(on: destination) } }
        .onChange(of: reduceMotion) { if reduceMotion { settle(on: destination) } }
        .task(id: motion?.id) {
            guard let motion else { return }
            // A missing SwiftUI completion must not trap later tab requests behind this push.
            do { try await Task.sleep(for: .milliseconds(650)) }
            catch { return }
            complete(motion, trigger: "deadline")
        }
        .onDisappear {
            MimmichPerformanceTrace.end(performanceRun, outcome: "hidden")
            performanceRun = nil
            layoutTrace?.settle(route: performanceDestination(current) ?? "page", outcome: "hidden")
        }
    }

    private func select(_ route: Route, backward: Bool) {
        pending = nil
        if reduceMotion {
            if push == nil, route != current { tracePush(to: route) }
            settle(on: route, outcome: "reducedMotion")
        } else if let push {
            if route == push.source {
                if motion == nil { settle(on: route) }
                else if progress != 0 { animate(to: 0) }
            } else if route == push.target {
                if motion != nil, progress != 1 { animate(to: 1) }
            } else {
                pending = (route, backward)
                layoutTrace?.queued(route: performanceDestination(route) ?? "page")
            }
        } else if route != current {
            let logicalTravel = backward ? -width : width
            let travel = layoutDirection == .leftToRight ? logicalTravel : -logicalTravel
            tracePush(to: route)
            push = Push(source: current, target: route, travel: travel)
        }
    }

    private func tracePush(to route: Route) {
        layoutTrace?.begin(from: performanceDestination(current) ?? "page", to: performanceDestination(route) ?? "page",
                           width: width, window: performanceWindow())
        performanceRun = MimmichPerformanceTrace.begin(.pagePush, in: performanceWindow(),
                                                       destination: performanceDestination(route), source: performanceDestination(current),
                                                       timelineReport: memoryReport)
    }

    private func animate(to endpoint: CGFloat) {
        guard let push else { return }
        let motion = Motion(endpoint: endpoint)
        self.motion = motion
        MimmichPerformanceTrace.motionStarted(performanceRun)
        layoutTrace?.motion(travel: push.travel, endpoint: endpoint)
        MimmichLayoutLog.event("pagePush started travel=\(Int(push.travel)) endpoint=\(Int(endpoint))")
        withAnimation(.easeInOut(duration: 0.36), completionCriteria: .logicallyComplete) {
            progress = endpoint
        } completion: {
            complete(motion, trigger: "animation")
        }
    }

    private func complete(_ motion: Motion, trigger: String) {
        guard self.motion?.id == motion.id, let push else { return }
        let next = pending
        let forward = motion.endpoint == 1
        settle(on: forward ? push.target : push.source, outcome: forward ? "settled" : "reversed")
        MimmichLayoutLog.event("pagePush settled endpoint=\(Int(motion.endpoint)) completion=\(trigger)")
        if let next { select(next.route, backward: next.backward) }
    }

    private func settle(on route: Route, outcome: String = "interrupted") {
        MimmichPerformanceTrace.end(performanceRun, outcome: outcome)
        layoutTrace?.settle(route: performanceDestination(route) ?? "page", outcome: outcome)
        performanceRun = nil
        current = route
        push = nil
        progress = 0
        motion = nil
        pending = nil
    }
}

extension View {
    func mimmichSlidingPageContent(_ enabled: Bool = true) -> some View {
        modifier(MimmichSlidingPageContent(enabled: enabled))
    }

    func mimmichPageControlsHandoff() -> some View { modifier(MimmichPageControlsHandoff()) }

    func mimmichPinnedPageControl() -> some View { modifier(MimmichPinnedPageControl()) }
}

private struct MimmichSlidingPageContent: ViewModifier {
    @Environment(\.mimmichPageTransferOffset) private var offset
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.offset(x: offset)
        } else {
            content
        }
    }
}

private struct MimmichPageControlsHandoff: ViewModifier {
    @Environment(\.mimmichPageControlsOpacity) private var opacity

    func body(content: Content) -> some View {
        content.opacity(opacity)
    }
}

private struct MimmichPinnedPageControl: ViewModifier {
    @Environment(\.mimmichPageTransferOffset) private var offset

    func body(content: Content) -> some View {
        // The date chip belongs to its scroll section for pinning, but to the window for tab switches.
        content.offset(x: -offset)
            .traceMimmichFrame("timelineDate.pinned", duringPush: true)
            .mimmichPageControlsHandoff()
    }
}

@ToolbarContentBuilder
func mimmichWindowToolbarItem<Content: View>(id: String, placement: ToolbarItemPlacement,
                                             @ViewBuilder content: () -> Content) -> some CustomizableToolbarContent {
    let view = content()
    if #available(macOS 26, *) {
        ToolbarItem(id: id, placement: placement) { view }
            .sharedBackgroundVisibility(.hidden)
            .customizationBehavior(.disabled)
    } else {
        ToolbarItem(id: id, placement: placement) { view }
            .customizationBehavior(.disabled)
    }
}

struct MimmichNavigationInset<Bar: View>: ViewModifier {
    var overlayTop: CGFloat? = nil
    var slidesContent = false
    @ViewBuilder let bar: () -> Bar

    @ViewBuilder
    func body(content: Content) -> some View {
        if let overlayTop {
            content.overlay(alignment: .top) {
                controls.padding(.top, overlayTop)
            }
        } else {
            VStack(spacing: 0) {
                controls.zIndex(1)
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .mimmichSlidingPageContent(slidesContent)
            }
        }
    }

    private var controls: some View {
        bar().traceMimmichFrame("pageControls").mimmichPageControlsHandoff()
    }
}
