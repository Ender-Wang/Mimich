import SwiftUI

extension View {
    /// Mark the actual heading, which can be inset inside a taller editable header.
    func timelineTitle() -> some View {
        modifier(TimelineTitleSource())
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

private struct TimelineTitleSource: ViewModifier {
    @Environment(\.mimmichNavigationScroll) private var scroll
    @Environment(\.mimmichNativePrimaryToolbar) private var nativeToolbar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var docked = false

    func body(content: Content) -> some View {
        let tools = scroll?.leadingToolsFrame ?? .zero
        let gap = MimmichChromeMetrics.pillClusterInset
        let width = (scroll?.primaryTabsLeading ?? 0) - tools.maxX - 2 * gap
        let target = CGRect(x: tools.maxX + gap, y: tools.minY, width: max(0, width), height: tools.height)
        let enabled = nativeToolbar && !tools.isEmpty && width >= tools.height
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
            .padding(.horizontal, 12 * t)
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
