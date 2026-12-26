import SwiftUI

/// Keep both routes mounted until the push finishes. The window toolbar sits outside these layers.
struct MimichPagePush<Route: Hashable, Page: View>: View {
    let previewRoute: (PageSwipePreview) -> Route?
    @Environment(\.pageSwipePreview) private var preview
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.mimichPushLayoutTrace) private var layoutTrace
    let destination: Route
    let isBackward: (Route, Route) -> Bool
    let width: CGFloat
    let reduceMotion: Bool
    // A launch window provides its own toolbar. Signed-in pages retain the host even when tools are hidden.
    let showsPageToolbar: Bool?
    let history: AnyView
    let principal: (AnyView?, CGFloat) -> AnyView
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
    @State private var secondaryOptions: [AnyHashable: MimichSecondaryOptions] = [:]

    init(destination: Route, isBackward: @escaping (Route, Route) -> Bool, width: CGFloat, reduceMotion: Bool,
         previewRoute: @escaping (PageSwipePreview) -> Route?, showsPageToolbar: Bool? = nil,
         history: AnyView = AnyView(EmptyView()), principal: @escaping (AnyView?, CGFloat) -> AnyView = { _, _ in AnyView(EmptyView()) },
         performanceWindow: @escaping () -> NSWindow? = { nil },
         performanceDestination: @escaping (Route) -> String? = { _ in nil }, memoryReport: (() -> MemoryOwnershipReport?)? = nil,
         @ViewBuilder page: @escaping (Route) -> Page) {
        self.destination = destination
        self.previewRoute = previewRoute
        self.isBackward = isBackward
        self.width = width
        self.reduceMotion = reduceMotion
        self.showsPageToolbar = showsPageToolbar
        self.history = history
        self.principal = principal
        self.performanceWindow = performanceWindow
        self.performanceDestination = performanceDestination
        self.memoryReport = memoryReport
        self.page = page
        _current = State(initialValue: destination)
    }

    private var swipePush: Push? {
        guard push == nil, let preview, let target = previewRoute(preview), target != current else { return nil }
        return Push(source: current, target: target, travel: preview.travel)
    }

    var body: some View {
        let slide = push ?? swipePush
        let fraction = swipePush == nil ? progress : preview?.progress ?? 0
        ZStack {
            ForEach(slide.map { [$0.source, $0.target] } ?? [current], id: \.self) { route in
                let incoming = route == slide?.target
                let interactive = slide == nil && route == destination
                page(route)
                    .environment(\.mimichPagePerformanceRun, incoming ? performanceRun : nil)
                    .environment(\.mimichPagePushInProgress, slide != nil)
                    .environment(\.mimichPageRoute, AnyHashable(route))
                    .environment(\.mimichSecondaryHandoff, slide.map {
                        MimichSecondaryHandoff(source: secondaryOptions[AnyHashable($0.source)],
                                               target: secondaryOptions[AnyHashable($0.target)],
                                               progress: fraction, incoming: incoming)
                    })
                    .environment(\.mimichPageTransferOffset, (slide?.travel ?? 0) * ((incoming ? 1 : 0) - fraction))
                    .environment(\.mimichPageControlsOpacity, incoming ? fraction : 1 - fraction)
                    .allowsHitTesting(interactive)
                    .accessibilityHidden(!interactive)
                    .background {
                        if incoming, motion == nil {
                            GeometryReader { proxy in
                                Color.clear.preference(key: MimichPageLayoutKey.self,
                                                       value: [AnyHashable(route): MimichPageLayout(size: proxy.size)])
                            }
                        }
                    }
                    .onAppear {
                        if incoming { MimichPerformanceTrace.destinationMounted(performanceRun) }
                    }
            }
        }
        .overlayPreferenceValue(MimichPageToolbarKey.self) { toolbar in
            let current = AnyHashable(current)
            let handoff: MimichToolbarHandoff = if let slide {
                MimichToolbarHandoff(current: toolbar.handoff(for: current).visibleRoute,
                                      target: toolbar.handoff(for: AnyHashable(slide.target)).visibleRoute,
                                      progress: fraction)
            } else {
                toolbar.handoff(for: current)
            }
            if let showsPageToolbar {
                MimichPageToolbarHost(showsTools: showsPageToolbar, windowWidth: width, controls: toolbar.tools,
                                      pageHandoff: handoff, viewer: toolbar.viewers[handoff.visibleRoute],
                                      history: history, principal: principal, pagePreview: preview)
            }
        }
        .onPreferenceChange(MimichPageLayoutKey.self) { layout in
            secondaryOptions = layout.compactMapValues(\.secondary)
            // The page and its capsule report layout together, before motion fixes the target width.
            if let push, motion == nil, let size = layout[AnyHashable(push.target)]?.size,
               size.width >= width - 1, size.height > 0 {
                MimichPerformanceTrace.destinationLaidOut(performanceRun)
                animate(to: 1)
            }
        }
        .transformPreference(PageTransitionInFlight.self) { if push != nil { $0 = true } }
        .onChange(of: destination) { _, route in
            if swipePush?.target == route { current = route }
            else { select(route, backward: isBackward(current, route)) }
        }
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
            MimichPerformanceTrace.end(performanceRun, outcome: "hidden")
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
        performanceRun = MimichPerformanceTrace.begin(.pagePush, in: performanceWindow(),
                                                       destination: performanceDestination(route), source: performanceDestination(current),
                                                       timelineReport: memoryReport)
    }

    private func animate(to endpoint: CGFloat) {
        guard let push else { return }
        let motion = Motion(endpoint: endpoint)
        self.motion = motion
        MimichPerformanceTrace.motionStarted(performanceRun)
        layoutTrace?.motion(travel: push.travel, endpoint: endpoint)
        MimichLayoutLog.event("pagePush started travel=\(Int(push.travel)) endpoint=\(Int(endpoint))")
        withAnimation(MimichChromeMetrics.pagePushAnimation, completionCriteria: .logicallyComplete) {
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
        MimichLayoutLog.event("pagePush settled endpoint=\(Int(motion.endpoint)) completion=\(trigger)")
        if let next { select(next.route, backward: next.backward) }
    }

    private func settle(on route: Route, outcome: String = "interrupted") {
        MimichPerformanceTrace.end(performanceRun, outcome: outcome)
        layoutTrace?.settle(route: performanceDestination(route) ?? "page", outcome: outcome)
        performanceRun = nil
        current = route
        push = nil
        progress = 0
        motion = nil
        pending = nil
    }
}
