import AppKit
import SwiftUI

/// Keep symbol artwork independent of the surrounding caption and button hit area.
enum MimmichIconSize {
    case inline, compact, tab, toolbar

    var font: Font { .system(size: points, weight: .medium) }

    var points: CGFloat {
        switch self {
        case .inline: 13
        case .compact: 14
        case .tab: 15
        case .toolbar: 16
        }
    }
}

extension View {
    nonisolated func mimmichIcon(_ size: MimmichIconSize) -> some View {
        font(size.font)
            .imageScale(.medium)
            .frame(width: ceil(size.points * 1.25), height: size.points + 2)
    }
}

struct MimmichIconLabelStyle: LabelStyle {
    var size: MimmichIconSize = .inline

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.mimmichIcon(size)
            configuration.title
        }
    }
}

enum MimmichSymbol {
    static let viewOptions = "slider.horizontal.3"
    static let location = "mappin.and.ellipse"
    static let recentlyTaken = "camera.badge.clock"
    static let recentlyAdded = "photo.badge.plus"
    static let mediaType = "play.rectangle.on.rectangle"
    static var similarPhotos: String {
        if #available(macOS 15.1, *) { return "photo.badge.magnifyingglass" }
        return "magnifyingglass"
    }
}

enum MimmichChromeMetrics {
    static let titlebarHeight: CGFloat = 52
    static let primaryRowHeight: CGFloat = 54
    static let secondaryRowHeight: CGFloat = 42
    // Distance between the native principal item at y = 26 and the secondary row at y = 75.
    static let dockTravel: CGFloat = 49
    static let dockAnimation = Animation.smooth(duration: 0.24)
    static let pagePushAnimation = Animation.easeInOut(duration: 0.36)
    static let primaryPillHeight: CGFloat = 38
    static let toolbarButtonSpacing: CGFloat = 2
    static let compactPillHeight: CGFloat = 34
    static let pillVerticalInset: CGFloat = 3
    static let pillClusterInset: CGFloat = 4
    static let pillLabelInset: CGFloat = 10
    static let windowSideInset: CGFloat = 16
    static let catalogSideInset: CGFloat = 20
    static let catalogTopInset: CGFloat = 8

    static func titleSlot(after tools: CGRect, before tabs: CGFloat) -> CGRect {
        // An empty leading slot already includes the gap after Back.
        let x = tools.maxX + (tools.width > 0 ? pillClusterInset : 0)
        return CGRect(x: x, y: tools.minY, width: max(0, tabs - x - pillClusterInset), height: tools.height)
    }

    static let titlePadding: CGFloat = 12

    static func catalogTitleOpacity(available: CGFloat, titleWidth: CGFloat, toolsWidth: CGFloat,
                                    expandedSearchWidth: CGFloat?) -> CGFloat {
        guard available >= primaryPillHeight else { return 0 }
        guard let expandedSearchWidth, available - (expandedSearchWidth - toolsWidth) < titleWidth else { return 1 }
        // Fade before an expanding field squeezes the name into an ellipsis. The same
        // measured width retraces the fade on close, even if the user reverses direction.
        let growth = max(0, toolsWidth - primaryPillHeight)
        let room = available + growth - titleWidth
        let end = min(expandedSearchWidth - primaryPillHeight, max(16, room))
        return min(1, max(0, (end - growth) / min(primaryPillHeight, end)))
    }

    // AppKit already gives a trailing item in the unified toolbar a 4 pt inset.
    static let toolbarTrailingPadding: CGFloat = windowSideInset - 4
    static let dateRowInset: CGFloat = 8
    static let albumSearchTitle: LocalizedStringResource = "Search Albums"
    static let catalogSearchSpacing: CGFloat = 6
    static let catalogSearchInsets = catalogSearchSpacing + pillLabelInset
    static let backControlInset = primaryPillHeight + pillClusterInset
    static let backAnimation = Animation.smooth(duration: 0.24)
    static func albumControlWidth(windowWidth: CGFloat) -> CGFloat {
        // Keep space for the expanded Search field near the minimum window width.
        windowWidth < 850 ? 20 : 24
    }

    private static func toolbarGroupWidth(count: CGFloat, controlWidth: CGFloat) -> CGFloat {
        count * controlWidth + (count - 1) * toolbarButtonSpacing + 2 * pillVerticalInset
    }

    static func pageActionWidth(windowWidth: CGFloat) -> CGFloat {
        toolbarGroupWidth(count: 4, controlWidth: albumControlWidth(windowWidth: windowWidth))
    }

    static func viewerToolSpacing(windowWidth: CGFloat) -> CGFloat {
        // In a narrow window the four buttons fit edge to edge in the actions and account slots.
        let available = pageActionWidth(windowWidth: windowWidth) + primaryPillHeight + pillClusterInset
        return available < toolbarGroupWidth(count: 4, controlWidth: primaryControlHeight) ? 0 : toolbarButtonSpacing
    }

    static func searchTextWidth(_ prompt: LocalizedStringResource) -> CGFloat {
        let title = String(localized: prompt) as NSString
        let font = NSFont.preferredFont(forTextStyle: .body)
        // Allow for the field editor's two-point inset on each side of the text.
        return ceil(title.size(withAttributes: [.font: font]).width) + 4
    }

    static func pageLeadingWidth(windowWidth: CGFloat) -> CGFloat {
        let mapTools = toolbarGroupWidth(count: 3, controlWidth: primaryControlHeight)
        let expandedSearch = primaryPillHeight + catalogSearchInsets + searchTextWidth(albumSearchTitle)
        let preferredWidth = max(expandedSearch, MimmichPrimaryPlacement.photosScopeWidth(windowWidth: windowWidth))
        return min(max(mapTools, preferredWidth), mapTools + max(0, windowWidth - 780) / 2)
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
    @Entry var mimmichWindowToolbarInset: CGFloat?
    @Entry var mimmichNativePrimaryToolbar = false
    @Entry var mimmichWindowWidth: CGFloat = 780
    @Entry var mimmichPageTransferOffset: CGFloat = 0
    @Entry var mimmichPageControlsOpacity = 1.0
    @Entry var mimmichPagePushInProgress = false
    @Entry var mimmichPageRoute: AnyHashable?
    @Entry var mimmichSecondaryHandoff: MimmichSecondaryHandoff?
}

struct MimmichSecondaryOptions: Equatable {
    let width: CGFloat
    let selection: AnyHashable?
}

struct MimmichPageLayout: Equatable {
    var size: CGSize? = nil
    var secondary: MimmichSecondaryOptions? = nil
}

struct MimmichPageLayoutKey: PreferenceKey {
    static var defaultValue: [AnyHashable: MimmichPageLayout] { [:] }

    static func reduce(value: inout [AnyHashable: MimmichPageLayout],
                       nextValue: () -> [AnyHashable: MimmichPageLayout]) {
        value.merge(nextValue()) { current, next in
            MimmichPageLayout(size: next.size ?? current.size, secondary: next.secondary ?? current.secondary)
        }
    }
}

struct MimmichSecondaryHandoff {
    let source: MimmichSecondaryOptions?
    let target: MimmichSecondaryOptions?
    var progress: CGFloat
    let incoming: Bool

    // The incoming page is above the outgoing page. Once measured, it owns the
    // shared glass and matching labels so restored content slides underneath.
    var drawsCapsule: Bool { incoming == (target != nil) }

    var capsuleOpacity: Double {
        if source != nil, target != nil { return 1 }
        return Double(incoming ? progress : 1 - progress)
    }

    var controlsOpacity: Double {
        if let source, let target {
            if source.selection != nil, source == target { return incoming ? 1 : 0 }
            // Clear the departing labels before revealing a different set in the same space.
            let handoff = 0.45
            let position = Double(progress)
            if incoming { return min(1, max(0, (position - handoff) / (0.86 - handoff))) }
            return max(0, 1 - position / handoff)
        }
        return Double(incoming ? progress : 1 - progress)
    }

    func width(fitting naturalWidth: CGFloat) -> CGFloat {
        let start = source?.width ?? (incoming ? 0 : naturalWidth)
        let end = target?.width ?? (incoming ? naturalWidth : 0)
        return start + (end - start) * progress
    }
}

/// Keep both routes mounted until the push finishes. The window toolbar sits outside these layers.
struct MimmichPagePush<Route: Hashable, Page: View>: View {
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.mimmichPushLayoutTrace) private var layoutTrace
    let destination: Route
    let isBackward: (Route, Route) -> Bool
    let width: CGFloat
    let reduceMotion: Bool
    let showsPageToolbar: Bool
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
    @State private var secondaryOptions: [AnyHashable: MimmichSecondaryOptions] = [:]

    init(destination: Route, isBackward: @escaping (Route, Route) -> Bool, width: CGFloat, reduceMotion: Bool, showsPageToolbar: Bool,
         history: AnyView, principal: @escaping (AnyView?, CGFloat) -> AnyView,
         performanceWindow: @escaping () -> NSWindow? = { nil },
         performanceDestination: @escaping (Route) -> String? = { _ in nil }, memoryReport: (() -> MemoryOwnershipReport?)? = nil,
         @ViewBuilder page: @escaping (Route) -> Page) {
        self.destination = destination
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

    var body: some View {
        ZStack {
            ForEach(push.map { [$0.source, $0.target] } ?? [current], id: \.self) { route in
                let incoming = route == push?.target
                let interactive = push == nil && route == destination
                page(route)
                    .environment(\.mimmichPagePerformanceRun, incoming ? performanceRun : nil)
                    .environment(\.mimmichPagePushInProgress, push != nil)
                    .environment(\.mimmichPageRoute, AnyHashable(route))
                    .environment(\.mimmichSecondaryHandoff, push.map {
                        MimmichSecondaryHandoff(source: secondaryOptions[AnyHashable($0.source)],
                                               target: secondaryOptions[AnyHashable($0.target)],
                                               progress: progress, incoming: incoming)
                    })
                    .environment(\.mimmichPageTransferOffset, (push?.travel ?? 0) * ((incoming ? 1 : 0) - progress))
                    .environment(\.mimmichPageControlsOpacity, incoming ? progress : 1 - progress)
                    .allowsHitTesting(interactive)
                    .accessibilityHidden(!interactive)
                    .background {
                        if incoming, motion == nil {
                            GeometryReader { proxy in
                                Color.clear.preference(key: MimmichPageLayoutKey.self,
                                                       value: [AnyHashable(route): MimmichPageLayout(size: proxy.size)])
                            }
                        }
                    }
                    .onAppear {
                        if incoming { MimmichPerformanceTrace.destinationMounted(performanceRun) }
                    }
            }
        }
        .overlayPreferenceValue(MimmichPageToolbarKey.self) { toolbar in
            let current = AnyHashable(current)
            let handoff: MimmichToolbarHandoff = if let push {
                MimmichToolbarHandoff(current: toolbar.handoff(for: current).visibleRoute,
                                      target: toolbar.handoff(for: AnyHashable(push.target)).visibleRoute,
                                      progress: progress)
            } else {
                toolbar.handoff(for: current)
            }
            MimmichPageToolbarHost(showsTools: showsPageToolbar, windowWidth: width, controls: toolbar.tools,
                                   pageHandoff: handoff, viewer: toolbar.viewers[handoff.visibleRoute],
                                   history: history, principal: principal)
        }
        .onPreferenceChange(MimmichPageLayoutKey.self) { layout in
            secondaryOptions = layout.compactMapValues(\.secondary)
            // The page and its capsule report layout together, before motion fixes the target width.
            if let push, motion == nil, let size = layout[AnyHashable(push.target)]?.size,
               size.width >= width - 1, size.height > 0 {
                MimmichPerformanceTrace.destinationLaidOut(performanceRun)
                animate(to: 1)
            }
        }
        .onChange(of: destination) { _, route in select(route, backward: isBackward(current, route)) }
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
        withAnimation(MimmichChromeMetrics.pagePushAnimation, completionCriteria: .logicallyComplete) {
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
    @ViewBuilder
    func mimmichSecondaryPage<Selection: CaseIterable & Equatable>(_ selection: Selection, enabled: Bool = true) -> some View
        where Selection.AllCases == [Selection] {
        if enabled, let index = Selection.allCases.firstIndex(of: selection) {
            mimmichSecondaryPage(index: index)
        } else { self }
    }

    func mimmichSecondaryPage(index: Int) -> some View {
        MimmichSecondaryPagePush(index: index, content: self)
    }

    func mimmichSlidingPageContent(_ enabled: Bool = true) -> some View {
        modifier(MimmichSlidingPageContent(enabled: enabled))
    }

    func mimmichPageControlsHandoff() -> some View { modifier(MimmichPageControlsHandoff()) }
}

private extension EnvironmentValues {
    @Entry var mimmichSecondaryPushForward = true
}

private struct MimmichSecondaryPagePush<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var current: Int?
    @State private var push: Push?
    @State private var interruptedPush: UUID?
    let index: Int
    let content: Content

    private struct Push {
        let id = UUID()
        let source: Int
        let target: Int
        let page: Content
    }

    var body: some View {
        // Reverse immediately, but finish this pair before presenting a third page.
        let waiting = push.flatMap { !reduceMotion && index != $0.source && index != $0.target ? $0 : nil }
        let displayed = waiting?.target ?? index
        let motion = if let current, current != displayed, !reduceMotion {
            Push(source: current, target: displayed, page: content)
        } else { push }
        let forward = motion.map { $0.target > $0.source } ?? true
        ZStack {
            (waiting?.page ?? content)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id(displayed)
                .transition(MimmichSecondarySlide())
        }
        .id(interruptedPush)
        .allowsHitTesting(waiting == nil)
        .environment(\.mimmichSecondaryPushForward, forward)
        .transaction(value: displayed) { transaction in
            transaction.animation = reduceMotion ? nil : MimmichChromeMetrics.pagePushAnimation
            guard let id = motion?.id else { return }
            transaction.addAnimationCompletion {
                if push?.id == id { push = nil }
            }
        }
        .onChange(of: displayed, initial: true) {
            current = displayed
            push = motion
        }
        .onChange(of: reduceMotion) {
            // Changing the animation for future selections won't stop a slide already in flight.
            if reduceMotion, let push {
                interruptedPush = push.id
                self.push = nil
            }
        }
    }
}

// SwiftUI retains the departing page's transition. Both phases need the latest direction,
// including when another selection reverses an unfinished push.
private struct MimmichSecondarySlide: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content.modifier(SlideOffset(phase: phase))
            .allowsHitTesting(phase.isIdentity)
            .accessibilityHidden(!phase.isIdentity)
    }

    private struct SlideOffset: ViewModifier {
        @Environment(\.mimmichSecondaryPushForward) private var forward
        let phase: TransitionPhase

        func body(content: Content) -> some View {
            let travel = CGFloat(phase.value) * (forward ? -1 : 1)
            content.visualEffect { view, proxy in
                view.offset(x: travel * proxy.size.width)
            }
        }
    }
}

private struct MimmichSlidingPageContent: ViewModifier {
    @Environment(\.mimmichPageTransferOffset) private var offset
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.modifier(MimmichSlidingOffset(animatableData: offset))
        } else {
            content
        }
    }
}

private struct MimmichSlidingOffset: ViewModifier, Animatable {
    var animatableData: CGFloat

    func body(content: Content) -> some View {
        content.offset(x: animatableData)
    }
}

private struct MimmichPageControlsHandoff: ViewModifier {
    @Environment(\.mimmichPageControlsOpacity) private var opacity

    func body(content: Content) -> some View {
        content.opacity(opacity)
    }
}

// Both pages contribute items during a push. A different ID replaces the native
// toolbar when the outgoing page disappears, detaching views still in layout.
let mimmichWindowToolbarID = "mimmichWindow"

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
    var fadesControls = true
    @ViewBuilder let bar: () -> Bar

    @ViewBuilder
    func body(content: Content) -> some View {
        if let overlayTop {
            content.overlay(alignment: .top) {
                controls.padding(.top, overlayTop)
            }
        } else {
            // Keep the resting margin inside the scroll viewport so content can pass behind the controls.
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
                .mimmichSlidingPageContent(slidesContent)
                .safeAreaInset(edge: .top, spacing: 0) { controls }
        }
    }

    @ViewBuilder private var controls: some View {
        // The page supplies the moving layer. Its shared navigation stays anchored during a push.
        let row = bar().traceMimmichFrame("pageControls")
        if fadesControls { row.mimmichPageControlsHandoff() }
        else { row }
    }
}
