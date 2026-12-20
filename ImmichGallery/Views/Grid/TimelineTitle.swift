import SwiftUI

extension View {
    /// Mark the actual heading, which can be inset inside a taller editable header.
    func timelineTitle() -> some View {
        modifier(TimelineTitleSource())
    }

    /// Plain lists and grids keep their title in the toolbar from the first row.
    func catalogPageTitle(_ title: String) -> some View {
        modifier(CatalogPageTitle(title: title, search: nil))
    }

    func catalogPageTitle(search: CatalogSearchControl) -> some View {
        modifier(CatalogPageTitle(title: String(localized: search.compactTitle), search: search))
    }

    func timelineTitleOverlay(_ title: String, showsHelp: Bool) -> some View {
        overlayPreferenceValue(TimelineTitleAnchor.self) { transfer in
            if let transfer {
                GeometryReader { proxy in
                    // The page spans the window from the leading edge. Keep x in
                    // page coordinates so the title travels with a page push.
                    let target = transfer.target.offsetBy(dx: 0, dy: -proxy.frame(in: .global).minY)
                    TimelineToolbarTitle(title: title, showsHelp: showsHelp,
                                         source: transfer.progress == 1 ? target : proxy[transfer.bounds],
                                         target: target, progress: transfer.progress)
                }
                .allowsHitTesting(false)
                .transition(.identity)
            }
        }
    }
}

struct TimelineHeading: View {
    let title: String

    var body: some View {
        Text(verbatim: title).font(.largeTitle.bold())
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
            .timelineTitle()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, MimmichChromeMetrics.catalogSideInset)
    }
}

private struct CatalogPageTitle: ViewModifier {
    @Environment(\.mimmichNativePrimaryToolbar) private var nativeToolbar
    let title: String
    let search: CatalogSearchControl?

    func body(content: Content) -> some View {
        ZStack { content }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .top, spacing: 0) {
                if !nativeToolbar { TimelineHeading(title: title).padding(.vertical, 12) }
            }
            .mimmichPageToolbar(showsLeading: search != nil, showsActions: false,
                                catalogTitle: CatalogTitle(name: title, expandedSearchWidth: search?.expandedWidth)) {
                search
            } actions: { EmptyView() }
            .toolbar {
                if !nativeToolbar, let search { ToolbarItem(placement: .navigation) { search } }
            }
    }
}

struct CatalogTitle {
    let name: String
    let expandedSearchWidth: CGFloat?

    var width: CGFloat {
        let font = NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)
        return ceil((name as NSString).size(withAttributes: [.font: font]).width) + 2 * MimmichChromeMetrics.titlePadding
    }
}

/// Stay outside the sliding grid and use the same handoff as its toolbar controls.
struct CatalogToolbarTitle: View, Animatable {
    @Environment(\.mimmichNavigationScroll) private var scroll
    let current: CatalogTitle?
    let target: CatalogTitle?
    let showsHelp: Bool
    nonisolated var animatableData: CGFloat

    var body: some View {
        let arriving = animatableData >= 0.5
        if let title = arriving ? target : current, let scroll {
            let slot = MimmichChromeMetrics.titleSlot(after: scroll.leadingToolsFrame, before: scroll.primaryTabsLeading)
            let opacity = MimmichChromeMetrics.catalogTitleOpacity(available: slot.width, titleWidth: title.width,
                                                                   toolsWidth: scroll.leadingToolsFrame.width,
                                                                   expandedSearchWidth: title.expandedSearchWidth)
            if opacity > 0 {
                GeometryReader { proxy in
                    let frame = slot.offsetBy(dx: -proxy.frame(in: .global).minX, dy: -proxy.frame(in: .global).minY)
                    TimelineToolbarTitle(title: title.name, showsHelp: showsHelp, source: frame, target: frame, progress: 1)
                }
                .opacity(opacity * MimmichToolbarHandoff.scale(progress: animatableData, arriving: arriving))
                .allowsHitTesting(false)
                .accessibilityHidden(!showsHelp)
                .transition(.identity)
            }
        }
    }
}

private struct TimelineTitleSource: ViewModifier {
    @Environment(\.mimmichNavigationScroll) private var scroll
    @Environment(\.mimmichNativePrimaryToolbar) private var nativeToolbar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var docked = false

    func body(content: Content) -> some View {
        let tools = scroll?.leadingToolsFrame ?? .zero
        let target = MimmichChromeMetrics.titleSlot(after: tools, before: scroll?.primaryTabsLeading ?? 0)
        let enabled = nativeToolbar && tools.height > 0 && target.width >= tools.height
        let threshold = tools.maxY + TimelineTitleAnchor.clearance
        content
            .modifier(TimelineTitleTransfer(target: target, progress: enabled && docked ? 1 : 0))
            .onGeometryChange(for: Bool.self) { proxy in
                enabled && proxy.frame(in: .global).minY < threshold
            } action: { value in
                withAnimation(reduceMotion ? nil : MimmichChromeMetrics.dockAnimation) { docked = value }
            }
    }
}

private struct TimelineTitleAnchor: PreferenceKey {
    static let clearance: CGFloat = 12
    let bounds: Anchor<CGRect>
    let target: CGRect
    let progress: CGFloat
    static var defaultValue: Self? { nil }
    static func reduce(value: inout Self?, nextValue: () -> Self?) { value = nextValue() ?? value }
}

/// Keep the editable control laid out during the entire trip. It becomes visible again
/// only once the moving title reaches it, even when a scroll reverses mid-animation.
private struct TimelineTitleTransfer: ViewModifier, Animatable {
    let target: CGRect
    nonisolated var progress: CGFloat
    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let lifted = progress > 0
        content
            .opacity(lifted ? 0 : 1)
            .allowsHitTesting(!lifted)
            .accessibilityHidden(lifted)
            .anchorPreference(key: TimelineTitleAnchor.self, value: .bounds) {
                lifted ? TimelineTitleAnchor(bounds: $0, target: target, progress: progress) : nil
            }
    }
}

private struct TimelineToolbarTitle: View {
    @Environment(\.mimmichPagePushInProgress) private var pushing
    let title: String
    let showsHelp: Bool
    let source: CGRect
    let target: CGRect
    let progress: CGFloat

    var body: some View {
        let font = NSFont.preferredFont(forTextStyle: .largeTitle)
        // Unfold wrapped names at their original width. Centering a single line
        // in the full header height would drop the name by half a line on return.
        let lineHeight = min(source.height, ceil(font.ascender - font.descender))
        let fold = source.height > target.height ? 0.16 : 0
        let t = max(0, min(1, (progress - fold) / (1 - fold)))
        // Complete the horizontal move and truncation below the controls. Reverse
        // the same path to the live heading, even if the page is still scrolling.
        let across = 1 - pow(max(0, 1 - t / 0.6), 2)
        let startY = max(source.minY, target.maxY + TimelineTitleAnchor.clearance)
        let height = progress < fold
            ? source.height + (lineHeight - source.height) * progress / fold
            : lineHeight + (target.height - lineHeight) * t
        let size = font.pointSize + (NSFont.systemFontSize - font.pointSize) * t
        Text(verbatim: title)
            .font(t == 0 ? .largeTitle.bold() : .system(size: size, weight: .bold))
            .lineLimit(t == 0 ? nil : 1)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, MimmichChromeMetrics.titlePadding * t)
            .frame(height: height, alignment: t == 0 ? .top : .center)
            .clipped()
            .background { Color.clear.adaptiveGlass(in: Capsule()).opacity(t) }
            .background {
                if progress == 1, showsHelp, !pushing {
                    GeometryReader { proxy in
                        TimelineTitleHelp(title: title, bounds: proxy.frame(in: .global))
                    }
                }
            }
            .frame(width: source.width + (target.width - source.width) * across, alignment: .leading)
            .offset(x: source.minX + (target.minX - source.minX) * across,
                    y: startY + (target.minY - startY) * t * t * t)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The page draws the title underneath the native toolbar. Its capsule can span
/// both toolbar items and the space between them, where AppKit handles hover.
private struct TimelineTitleHelp: NSViewRepresentable {
    let title: String
    let bounds: CGRect

    func makeNSView(context: Context) -> AnchorView { AnchorView() }

    func updateNSView(_ view: AnchorView, context: Context) {
        if view.tip.toolTip != title { view.tip.toolTip = title }
        view.update(bounds)
    }

    static func dismantleNSView(_ view: AnchorView, coordinator: ()) {
        view.tip.removeFromSuperview()
    }

    final class AnchorView: NSView {
        let tip = NSView()
        private var titleBounds = CGRect.zero

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            update(titleBounds)
        }

        func update(_ rect: CGRect) {
            titleBounds = rect
            guard let window, let items = window.toolbar?.visibleItems,
                  let leading = items.first(where: { $0.itemIdentifier.rawValue == "pageLeading" })?.view,
                  let tabs = items.first(where: { $0.itemIdentifier.rawValue == "windowTabs" })?.view,
                  let toolbar = leading.ancestorShared(with: tabs), !rect.isEmpty else {
                tip.removeFromSuperview()
                return
            }
            if tip.superview !== toolbar { toolbar.addSubview(tip) }
            let top = window.contentView.map { $0.convert($0.bounds, to: nil).maxY } ?? window.frame.height
            let frame = CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
            tip.frame = toolbar.convert(frame, from: nil)
        }
    }
}
