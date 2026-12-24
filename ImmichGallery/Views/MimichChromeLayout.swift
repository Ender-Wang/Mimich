import AppKit
import SwiftUI

/// Keep symbol artwork independent of the surrounding caption and button hit area.
enum MimichIconSize {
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
    nonisolated func mimichIcon(_ size: MimichIconSize) -> some View {
        font(size.font)
            .imageScale(.medium)
            .frame(width: ceil(size.points * 1.25), height: size.points + 2)
    }
}

struct MimichIconLabelStyle: LabelStyle {
    var size: MimichIconSize = .inline

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.mimichIcon(size)
            configuration.title
        }
    }
}

enum MimichSymbol {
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

enum MimichChromeMetrics {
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
        let preferredWidth = max(expandedSearch, MimichPrimaryPlacement.photosScopeWidth(windowWidth: windowWidth))
        return min(max(mapTools, preferredWidth), mapTools + max(0, windowWidth - 780) / 2)
    }

    static let primaryControlHeight = primaryPillHeight - 2 * pillVerticalInset
    static let compactControlHeight = compactPillHeight - 2 * pillVerticalInset
    static let secondaryPillTopInset = (secondaryRowHeight - compactPillHeight) / 2
}

struct MimichWindowSurface<Page: View, Controls: View>: View {
    var sharesNativeTitlebar = false
    @ViewBuilder let page: (CGFloat) -> Page
    @ViewBuilder let controls: () -> Controls
    @State private var nativeInset = MimichChromeMetrics.titlebarHeight

    private var controlsTop: CGFloat {
        if sharesNativeTitlebar, nativeInset <= MimichChromeMetrics.titlebarHeight { return 0 }
        return max(MimichChromeMetrics.titlebarHeight, nativeInset)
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
    @Entry var mimichTimelineChromeTop: CGFloat?
    @Entry var mimichWindowToolbarInset: CGFloat?
    @Entry var mimichNativePrimaryToolbar = false
    @Entry var mimichWindowWidth: CGFloat = 780
    @Entry var mimichPageTransferOffset: CGFloat = 0
    @Entry var mimichPageControlsOpacity = 1.0
    @Entry var mimichPagePushInProgress = false
    @Entry var mimichPageRoute: AnyHashable?
    @Entry var mimichSecondaryHandoff: MimichSecondaryHandoff?
}

struct MimichSecondaryOptions: Equatable {
    let width: CGFloat
    let selection: AnyHashable?
}

struct MimichPageLayout: Equatable {
    var size: CGSize? = nil
    var secondary: MimichSecondaryOptions? = nil
}

struct MimichPageLayoutKey: PreferenceKey {
    static var defaultValue: [AnyHashable: MimichPageLayout] { [:] }

    static func reduce(value: inout [AnyHashable: MimichPageLayout],
                       nextValue: () -> [AnyHashable: MimichPageLayout]) {
        value.merge(nextValue()) { current, next in
            MimichPageLayout(size: next.size ?? current.size, secondary: next.secondary ?? current.secondary)
        }
    }
}

struct MimichSecondaryHandoff {
    let source: MimichSecondaryOptions?
    let target: MimichSecondaryOptions?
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

extension View {
    @ViewBuilder
    func mimichSecondaryPage<Selection: CaseIterable & Equatable>(_ selection: Selection, enabled: Bool = true) -> some View
        where Selection.AllCases == [Selection] {
        if enabled, let index = Selection.allCases.firstIndex(of: selection) {
            mimichSecondaryPage(index: index)
        } else { self }
    }

    func mimichSecondaryPage(index: Int) -> some View {
        MimichSecondaryPagePush(index: index, content: self)
    }

    func mimichSlidingPageContent(_ enabled: Bool = true) -> some View {
        modifier(MimichSlidingPageContent(enabled: enabled))
    }

    func mimichPageControlsHandoff() -> some View { modifier(MimichPageControlsHandoff()) }
}

private extension EnvironmentValues {
    @Entry var mimichSecondaryPushForward = true
}

private struct MimichSecondaryPagePush<Content: View>: View {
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
                .transition(MimichSecondarySlide())
        }
        .id(interruptedPush)
        .allowsHitTesting(waiting == nil)
        .transformEnvironment(\.mimichHoverSuppressed) { $0 = $0 || motion != nil }
        .environment(\.mimichSecondaryPushForward, forward)
        .transaction(value: displayed) { transaction in
            transaction.animation = reduceMotion ? nil : MimichChromeMetrics.pagePushAnimation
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
private struct MimichSecondarySlide: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content.modifier(SlideOffset(phase: phase))
            .allowsHitTesting(phase.isIdentity)
            .accessibilityHidden(!phase.isIdentity)
    }

    private struct SlideOffset: ViewModifier {
        @Environment(\.mimichSecondaryPushForward) private var forward
        let phase: TransitionPhase

        func body(content: Content) -> some View {
            let travel = CGFloat(phase.value) * (forward ? -1 : 1)
            content.visualEffect { view, proxy in
                view.offset(x: travel * proxy.size.width)
            }
        }
    }
}

private struct MimichSlidingPageContent: ViewModifier {
    @Environment(\.mimichPageTransferOffset) private var offset
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.modifier(MimichSlidingOffset(animatableData: offset))
        } else {
            content
        }
    }
}

private struct MimichSlidingOffset: ViewModifier, Animatable {
    var animatableData: CGFloat

    func body(content: Content) -> some View {
        content.offset(x: animatableData)
    }
}

private struct MimichPageControlsHandoff: ViewModifier {
    @Environment(\.mimichPageControlsOpacity) private var opacity

    func body(content: Content) -> some View {
        content.opacity(opacity)
    }
}

// Both pages contribute items during a push. A different ID replaces the native
// toolbar when the outgoing page disappears, detaching views still in layout.
let mimichWindowToolbarID = "mimichWindow"

@ToolbarContentBuilder
func mimichWindowToolbarItem<Content: View>(id: String, placement: ToolbarItemPlacement,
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

struct MimichNavigationInset<Bar: View>: ViewModifier {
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
                .mimichSlidingPageContent(slidesContent)
                .safeAreaInset(edge: .top, spacing: 0) { controls }
        }
    }

    @ViewBuilder private var controls: some View {
        // The page supplies the moving layer. Its shared navigation stays anchored during a push.
        let row = bar().traceMimichFrame("pageControls")
        if fadesControls { row.mimichPageControlsHandoff() }
        else { row }
    }
}
