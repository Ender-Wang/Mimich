import SwiftUI

enum MimmichTab: Int, CaseIterable, Identifiable {
    case photos, videos, albums, map, library, search

    var id: Self { self }
    var order: Int { rawValue }

    var traceElement: MimmichUIElement {
        switch self {
        case .photos: .photosTab
        case .videos: .videosTab
        case .albums: .albumsTab
        case .map: .mapTab
        case .library: .libraryTab
        case .search: .searchTab
        }
    }

    init(item: SidebarItem) {
        switch item {
        case .library: self = .photos
        case .videos: self = .videos
        case .albums, .album: self = .albums
        case .explore(.map), .explore(.places), .placeCard: self = .map
        case .search: self = .search
        case .scopedTimeline(let tab, _): self = tab
        default: self = .library
        }
    }

    var destination: SidebarItem {
        switch self {
        case .photos: .library
        case .videos: .videos
        case .albums: .albums
        case .map: .explore(.map)
        case .library: .discovery
        case .search: .search
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .photos: "Photos"
        case .videos: "Videos"
        case .albums: "Albums"
        case .map: "Map"
        case .library: "Library"
        case .search: "Search"
        }
    }

    var symbol: String {
        switch self {
        case .photos: "photo"
        case .videos: "play.rectangle"
        case .albums: "rectangle.stack"
        case .map: "map"
        case .library: "books.vertical"
        case .search: "magnifyingglass"
        }
    }

    func label(for style: MimmichTabStyle) -> some View {
        VStack(spacing: 1) {
            if style != .textOnly {
                Image(systemName: symbol)
                    .mimmichIcon(style.iconSize)
                    .accessibilityHidden(true)
            }
            if style != .iconOnly {
                Text(title)
                    .font(.system(size: style.captionSize))
                    .lineLimit(1)
            }
        }
    }
}

enum MimmichTabStyle: String, CaseIterable, Identifiable {
    case iconAndText, textOnly, iconOnly

    static let key = "mimmich.tabStyle"
    var id: Self { self }
    var rowHeight: CGFloat { MimmichChromeMetrics.primaryRowHeight }
    var tabWidth: CGFloat { self == .iconOnly ? 48 : 64 }

    var title: LocalizedStringResource {
        switch self {
        case .iconAndText: "Icon and Text"
        case .textOnly: "Text Only"
        case .iconOnly: "Icon Only"
        }
    }
}

extension EnvironmentValues {
    @Entry var mimmichPrimaryChromeHeight: CGFloat = 0
    @Entry var mimmichSecondaryBarOffset: CGFloat = 0
    @Entry var mimmichSharesPageToolGlass = false
    @Entry var mimmichCardToolbarRoute: AnyHashable?
}

struct MimmichPageTools {
    enum Appearance: Equatable { case timelineOptions }

    let leading: AnyView?
    let actions: AnyView?
    let actionAppearance: Appearance?
    var catalogTitle: CatalogTitle?
}

struct MimmichToolbarHandoff {
    let current: AnyHashable
    var target: AnyHashable? = nil
    var progress: CGFloat = 0

    var visibleRoute: AnyHashable { progress >= 0.5 ? target ?? current : current }

    static func scale(progress: CGFloat, arriving: Bool, hasBoth: Bool = true) -> CGFloat {
        let t = min(1, max(0, progress))
        let amount = arriving ? t : 1 - t
        return hasBoth ? max(0, 2 * amount - 1) : amount
    }
}

struct MimmichViewerTools: Equatable {
    let item: AssetItem
    let place: String?
    let isPrivate: Bool
    let back: AnyView
    let leading: AnyView?
    let title: AnyView?
    let actions: AnyView

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.place == rhs.place && lhs.isPrivate == rhs.isPrivate
    }
}

struct MimmichPageToolbarContent {
    var tools: [AnyHashable: MimmichPageTools] = [:]
    var cardHandoffs: [AnyHashable: MimmichToolbarHandoff] = [:]
    var viewers: [AnyHashable: MimmichViewerTools] = [:]

    func handoff(for route: AnyHashable) -> MimmichToolbarHandoff {
        guard let card = cardHandoffs[route] else { return MimmichToolbarHandoff(current: route) }
        if card.target != nil { return card }
        return handoff(for: card.current)
    }

    mutating func mergeTools(_ tools: [AnyHashable: MimmichPageTools]) {
        self.tools.merge(tools) { current, next in
            MimmichPageTools(leading: next.leading ?? current.leading, actions: next.actions ?? current.actions,
                             actionAppearance: next.actions == nil ? current.actionAppearance : next.actionAppearance,
                             catalogTitle: next.catalogTitle ?? current.catalogTitle)
        }
    }
}

struct MimmichPageToolbarKey: PreferenceKey {
    static var defaultValue: MimmichPageToolbarContent { .init() }

    static func reduce(value: inout MimmichPageToolbarContent, nextValue: () -> MimmichPageToolbarContent) {
        let next = nextValue()
        value.mergeTools(next.tools)
        value.cardHandoffs.merge(next.cardHandoffs) { _, next in next }
        value.viewers.merge(next.viewers) { _, next in next }
    }
}

private struct MimmichPageToolbar<Leading: View, Actions: View>: ViewModifier {
    @Environment(\.mimmichNativePrimaryToolbar) private var nativeToolbar
    @Environment(\.mimmichPageRoute) private var page
    @Environment(\.mimmichCardToolbarRoute) private var cardRoute
    @Environment(\.mimmichBackdropRoute) private var route
    let enabled: Bool
    let showsLeading: Bool
    let showsActions: Bool
    let actionAppearance: MimmichPageTools.Appearance?
    let catalogTitle: CatalogTitle?
    let leading: () -> Leading
    let actions: () -> Actions

    func body(content: Content) -> some View {
        let tools: [AnyHashable: MimmichPageTools] = if nativeToolbar, enabled, let key = cardRoute ?? page {
            [key: MimmichPageTools(leading: showsLeading ? AnyView(leading().environment(\.mimmichBackdropRoute, route)) : nil,
                                   actions: showsActions ? AnyView(actions().environment(\.mimmichBackdropRoute, route)) : nil,
                                   actionAppearance: actionAppearance, catalogTitle: catalogTitle)]
        } else { [:] }
        content.transformPreference(MimmichPageToolbarKey.self) { value in
            value.mergeTools(tools)
        }
    }
}

struct MimmichPageToolbarHost: View, Animatable {
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let showsTools: Bool
    let windowWidth: CGFloat
    let controls: [AnyHashable: MimmichPageTools]
    let pageHandoff: MimmichToolbarHandoff
    let viewer: MimmichViewerTools?
    let history: AnyView
    let principal: (AnyView?, CGFloat) -> AnyView
    nonisolated var pagePreview: PageSwipePreview?

    // Sample the page spring before crossing into the native toolbar's separate hosting view.
    nonisolated var animatableData: CGFloat {
        get { pagePreview?.progress ?? 0 }
        set { pagePreview?.progress = newValue }
    }

    @State private var retainedViewer: MimmichViewerTools?
    @State private var viewerProgress: CGFloat = 0
    @State private var switchingViewer = false
    @State private var viewerAnimation = UUID()
    @State private var backInset: CGFloat?

    private enum SlotRoute: Hashable { case history, viewer }
    private var viewerRoute: AnyHashable { AnyHashable(SlotRoute.viewer) }
    private var historyRoute: AnyHashable { AnyHashable(SlotRoute.history) }
    private var shownViewer: MimmichViewerTools? { viewer ?? retainedViewer.flatMap { $0.isPrivate ? nil : $0 } }
    private var shownProgress: CGFloat { shownViewer == nil ? 0 : viewerProgress }
    private var suppressHover: Bool { pagePreview != nil || pageHandoff.target != nil || switchingViewer }
    private var accountWidth: CGFloat { MimmichChromeMetrics.primaryPillHeight + MimmichChromeMetrics.pillClusterInset }
    private var pageBackInset: CGFloat {
        navigation.canGoBack ? MimmichChromeMetrics.backControlInset : 0
    }

    private var toolHandoff: MimmichToolbarHandoff {
        if switchingViewer, shownViewer != nil {
            return MimmichToolbarHandoff(current: pageHandoff.visibleRoute, target: viewerRoute, progress: viewerProgress)
        }
        if viewerProgress == 1, shownViewer != nil { return MimmichToolbarHandoff(current: viewerRoute) }
        return pageHandoff
    }

    var body: some View {
        if showsTools {
            let handoff = toolHandoff
            CatalogToolbarTitle(current: controls[handoff.current]?.catalogTitle,
                                target: handoff.target.flatMap { controls[$0]?.catalogTitle },
                                showsHelp: handoff.target == nil, animatableData: handoff.progress)
        }
        Color.clear.frame(width: 0, height: 0).toolbar(id: mimmichWindowToolbarID) {
            if showsTools {
                mimmichWindowToolbarItem(id: "windowTabs", placement: .principal) {
                    principal(shownViewer?.title, shownProgress)
                        .environment(\.pageSwipePreview, pagePreview)
                        .environment(\.mimmichHoverSuppressed, suppressHover)
                        .allowsHitTesting(!switchingViewer)
                        .accessibilityHidden(switchingViewer)
                }
                mimmichWindowToolbarItem(id: "pageLeading", placement: .navigation) {
                    leadingTools
                        .environment(\.mimmichHoverSuppressed, suppressHover)
                }
                mimmichWindowToolbarItem(id: "pageActions", placement: .primaryAction) {
                    ZStack(alignment: .trailing) {
                        slot(leading: false, width: MimmichChromeMetrics.pageActionWidth(windowWidth: windowWidth) + accountWidth)
                        AccountMenu(services: session.services, compact: true)
                            .adaptiveGlass(in: Circle(), interactive: true)
                            .traceMimmichFrame("windowAccount", immediately: true, duringPush: true)
                            .modifier(MimmichToolbarItemMorph(progress: shownProgress, arriving: false, hasBoth: false))
                            .allowsHitTesting(!switchingViewer && shownProgress == 0)
                            .accessibilityHidden(switchingViewer || shownProgress != 0)
                    }
                    .fixedSize()
                    .padding(.trailing, MimmichChromeMetrics.toolbarTrailingPadding)
                    .environment(\.mimmichHoverSuppressed, suppressHover)
                }
            }
        }
        .onChange(of: pageBackInset, initial: true) { _, inset in
            withAnimation(backInset == nil || reduceMotion ? nil : MimmichChromeMetrics.backAnimation) {
                backInset = inset
            }
        }
        .onChange(of: viewer, initial: true) { _, next in updateViewer(next) }
        .onChange(of: reduceMotion) { if reduceMotion { updateViewer(viewer, immediately: true) } }
        .task(id: viewerAnimation) {
            guard switchingViewer else { return }
            let id = viewerAnimation
            do { try await Task.sleep(for: .milliseconds(650)) }
            catch { return }
            finishViewerAnimation(id)
        }
    }

    private var leadingTools: some View {
        let width = MimmichChromeMetrics.pageLeadingWidth(windowWidth: windowWidth)
        let viewerInset = MimmichChromeMetrics.backControlInset
        let pageInset = backInset ?? pageBackInset
        let inset = pageInset + (viewerInset - pageInset) * shownProgress
        // Keep the native item stable so the tab strip stays put while its leading controls move.
        return ZStack(alignment: .leading) {
            historySlot
            slot(leading: true, width: width)
                .modifier(MimmichToolbarLeadingInset(inset: inset))
        }
        .frame(width: width + viewerInset, alignment: .leading)
    }

    private var historySlot: some View {
        let tools: [AnyHashable: MimmichPageTools] = [historyRoute: MimmichPageTools(leading: history, actions: nil, actionAppearance: nil),
            viewerRoute: MimmichPageTools(leading: shownViewer?.back, actions: nil, actionAppearance: nil)]
        let handoff = toolHandoff
        return MimmichPageToolSlot(controls: tools, current: handoff.current == viewerRoute ? viewerRoute : historyRoute,
                                   target: switchingViewer && shownViewer != nil ? viewerRoute : nil, progress: viewerProgress,
                                   leading: true, width: MimmichChromeMetrics.primaryPillHeight, keepsSource: false, drawsGlass: false)
    }

    private func slot(leading: Bool, width: CGFloat) -> some View {
        let handoff = toolHandoff
        var tools = controls
        if let shownViewer {
            tools[viewerRoute] = MimmichPageTools(leading: shownViewer.leading, actions: shownViewer.actions, actionAppearance: nil)
        }
        let source = tools[handoff.current]
        let destination = handoff.target.flatMap { tools[$0] }
        let sameAction = !leading && source?.actionAppearance != nil && source?.actionAppearance == destination?.actionAppearance
        return MimmichPageToolSlot(controls: tools, current: handoff.current, target: handoff.target, progress: handoff.progress,
                                   leading: leading, width: width, keepsSource: sameAction,
                                   sourceInset: leading || handoff.current == viewerRoute ? 0 : accountWidth,
                                   targetInset: leading || handoff.target == viewerRoute ? 0 : accountWidth)
    }

    private func updateViewer(_ next: MimmichViewerTools?, immediately: Bool = false) {
        if let next { retainedViewer = next }
        let endpoint: CGFloat = next == nil ? 0 : 1
        if immediately || reduceMotion || (next == nil && retainedViewer?.isPrivate == true) {
            viewerAnimation = UUID()
            viewerProgress = endpoint
            switchingViewer = false
            if next == nil { retainedViewer = nil }
        } else if viewerProgress != endpoint {
            let id = UUID()
            viewerAnimation = id
            switchingViewer = true
            MimmichLayoutLog.event("viewer toolbar open=\(endpoint == 1) phase=start")
            withAnimation(.smooth(duration: next == nil ? 0.24 : 0.30)) {
                viewerProgress = endpoint
            } completion: {
                finishViewerAnimation(id)
            }
        }
    }

    private func finishViewerAnimation(_ id: UUID) {
        guard viewerAnimation == id, switchingViewer else { return }
        switchingViewer = false
        if viewerProgress == 0 { retainedViewer = nil }
        MimmichLayoutLog.event("viewer toolbar open=\(viewerProgress == 1) phase=settled")
    }
}

struct MimmichToolbarLeadingInset: ViewModifier, Animatable {
    nonisolated var inset: CGFloat

    nonisolated var animatableData: CGFloat {
        get { inset }
        set { inset = newValue }
    }

    func body(content: Content) -> some View {
        content.padding(.leading, inset)
    }
}

private enum MimmichPageToolLayer: LayoutValueKey {
    enum Role { case shell, source, target }
    static var defaultValue: Role { .shell }
}

private struct MimmichPageToolSlot: View, Animatable {
    @Environment(\.mimmichNavigationScroll) private var scroll
    let controls: [AnyHashable: MimmichPageTools]
    let current: AnyHashable
    let target: AnyHashable?
    nonisolated var progress: CGFloat
    let leading: Bool
    let width: CGFloat
    let keepsSource: Bool
    var sourceInset: CGFloat = 0
    var targetInset: CGFloat = 0
    var drawsGlass = true

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    private func tool(for route: AnyHashable) -> AnyView? {
        leading ? controls[route]?.leading : controls[route]?.actions
    }

    private func scale(at progress: CGFloat, arriving: Bool, hasBoth: Bool) -> CGFloat {
        if target == nil { return 1 }
        if keepsSource { return arriving ? 0 : 1 }
        return MimmichToolbarHandoff.scale(progress: progress, arriving: arriving, hasBoth: hasBoth)
    }

    var body: some View {
        let t = min(1, max(0, progress))
        let source = tool(for: current)
        let incoming = target.flatMap(tool)
        let routes: [AnyHashable] = target.map { [current, $0] } ?? [current]
        let hasBoth = source != nil && incoming != nil
        let shellOpacity = hasBoth || target == nil ? 1 : Double(source == nil ? t : 1 - t)
        MimmichPageToolLayout(width: width, leading: leading, progress: t, isTransitioning: target != nil,
                             sourceInset: sourceInset, targetInset: targetInset) {
            if drawsGlass {
                Color.clear.adaptiveGlass(in: Capsule())
                    .traceMimmichFrame(leading ? "pageLeading.glass" : "pageActions.glass", duringPush: true)
                    .onGeometryChange(for: CGRect.self) { proxy in
                        // A restored timeline title can already be visible while Back slides in.
                        guard leading else { return .zero }
                        let frame = proxy.frame(in: .global)
                        // A tool can shrink away during a page handoff. Keep the title at full height.
                        let height = MimmichChromeMetrics.primaryPillHeight
                        return CGRect(x: frame.minX, y: frame.midY - height / 2, width: frame.width, height: height)
                    } action: { frame in
                        // A settled, zero-width slot still marks the space just after Back.
                        if frame.height > 0 { scroll?.leadingToolsFrame = frame }
                    }
                    .opacity(shellOpacity)
                    .allowsHitTesting(false)
            }
            ForEach(routes, id: \.self) { (route: AnyHashable) in
                if let control = tool(for: route) {
                    let arriving = route == target
                    let scale = scale(at: t, arriving: arriving, hasBoth: hasBoth)
                    control.fixedSize()
                        .environment(\.mimmichSharesPageToolGlass, true)
                        .scaleEffect(max(0.06, scale))
                        .opacity(min(1, Double(scale) * 3))
                        .allowsHitTesting(target == nil)
                        .accessibilityHidden(target != nil)
                        .layoutValue(key: MimmichPageToolLayer.self, value: arriving ? .target : .source)
                }
            }
        }
        .traceMimmichFrame(drawsGlass ? (leading ? "pageToolbar.leading" : "pageToolbar.actions") : "pageToolbar.history",
                           duringPush: true)
    }
}

private struct MimmichPageToolLayout: Layout {
    let width: CGFloat
    let leading: Bool
    let progress: CGFloat
    let isTransitioning: Bool
    let sourceInset: CGFloat
    let targetInset: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: width, height: MimmichChromeMetrics.primaryPillHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let source = subviews.first { $0[MimmichPageToolLayer.self] == .source }
        let target = subviews.first { $0[MimmichPageToolLayer.self] == .target }
        let from = source?.sizeThatFits(.unspecified).width ?? 0
        let to = target?.sizeThatFits(.unspecified).width ?? 0
        func place(_ view: LayoutSubview?, centerOf fullWidth: CGFloat, inset: CGFloat, size: ProposedViewSize) {
            let x = leading ? bounds.minX + fullWidth / 2 : bounds.maxX - fullWidth / 2 - inset
            view?.place(at: CGPoint(x: x, y: bounds.midY), anchor: .center, proposal: size)
        }
        let fraction = isTransitioning ? (from == 0 ? progress : (to == 0 ? 1 - progress : 1)) : 1
        let shellWidth = isTransitioning ? from + (to - from) * progress : from
        let centerWidth = from > 0 && to > 0 ? shellWidth : max(from, to)
        let shell = subviews.first { $0[MimmichPageToolLayer.self] == .shell }
        let shellInset = isTransitioning ? sourceInset + (targetInset - sourceInset) * progress : sourceInset
        place(shell, centerOf: centerWidth, inset: shellInset, size: ProposedViewSize(width: shellWidth, height: bounds.height * fraction))
        place(source, centerOf: from, inset: sourceInset, size: .unspecified)
        place(target, centerOf: to, inset: targetInset, size: .unspecified)
    }
}

private struct MimmichToolbarItemMorph: ViewModifier, Animatable {
    nonisolated var progress: CGFloat
    let arriving: Bool
    var hasBoth = true

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let scale = MimmichToolbarHandoff.scale(progress: progress, arriving: arriving, hasBoth: hasBoth)
        content.scaleEffect(max(0.06, scale)).opacity(min(1, Double(scale) * 3))
    }
}

extension View {
    func mimmichPageToolGlass(interactive: Bool = false) -> some View {
        modifier(MimmichPageToolGlass(interactive: interactive))
    }

    func mimmichTabCapsule(height: CGFloat) -> some View {
        padding(.horizontal, MimmichChromeMetrics.pillClusterInset)
            .frame(height: height)
            .background {
                // Keep the selection above the glass.
                Color.clear.adaptiveGlass(in: Capsule()).allowsHitTesting(false)
            }
    }

    @ViewBuilder
    func mimmichSecondaryCapsule(inPageToolbar: Bool, selection: AnyHashable? = nil) -> some View {
        if inPageToolbar { modifier(MimmichSecondaryCapsule(selection: selection)).alignMimmichSecondaryBar() }
        else { adaptiveGlass(in: Capsule()) }
    }

    func alignMimmichSecondaryBar() -> some View {
        modifier(MimmichSecondaryBarAlignment())
    }

    func mimmichPageToolbar<Leading: View, Actions: View>(
        enabled: Bool = true, showsLeading: Bool = true, showsActions: Bool = true,
        actionAppearance: MimmichPageTools.Appearance? = nil, catalogTitle: CatalogTitle? = nil,
        @ViewBuilder leading: @escaping () -> Leading, @ViewBuilder actions: @escaping () -> Actions
    ) -> some View {
        modifier(MimmichPageToolbar(enabled: enabled, showsLeading: showsLeading, showsActions: showsActions,
                                    actionAppearance: actionAppearance, catalogTitle: catalogTitle, leading: leading, actions: actions))
    }

    func mimmichPageToolbar<Actions: View>(enabled: Bool = true, @ViewBuilder actions: @escaping () -> Actions) -> some View {
        mimmichPageToolbar(enabled: enabled, showsLeading: false, leading: { EmptyView() }, actions: actions)
    }
}

private struct MimmichPageToolGlass: ViewModifier {
    @Environment(\.mimmichSharesPageToolGlass) private var sharesGlass
    let interactive: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if sharesGlass { content }
        else { content.adaptiveGlass(in: Capsule(), interactive: interactive) }
    }
}

private struct MimmichSecondaryBarAlignment: ViewModifier {
    @Environment(\.mimmichNativePrimaryToolbar) private var usesNativeToolbar
    @Environment(\.mimmichSecondaryBarOffset) private var offset

    func body(content: Content) -> some View {
        content.offset(x: usesNativeToolbar ? offset : 0)
    }
}

private struct MimmichSecondaryCapsule: ViewModifier {
    @Environment(\.mimmichPageRoute) private var route
    @Environment(\.mimmichSecondaryHandoff) private var handoff
    let selection: AnyHashable?

    func body(content: Content) -> some View {
        content.modifier(MimmichSecondaryCapsuleMotion(handoff: handoff))
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key: MimmichPageLayoutKey.self, value: route.map {
                        [$0: MimmichPageLayout(secondary: MimmichSecondaryOptions(width: proxy.size.width, selection: selection))]
                    } ?? [:])
                }
            }
    }
}

private struct MimmichSecondaryCapsuleMotion: ViewModifier, Animatable {
    let handoff: MimmichSecondaryHandoff?
    var animatableData: CGFloat

    init(handoff: MimmichSecondaryHandoff?) {
        self.handoff = handoff
        animatableData = handoff?.progress ?? 0
    }

    func body(content: Content) -> some View {
        var appearance = handoff
        appearance?.progress = min(1, max(0, animatableData))
        return content.opacity(appearance?.controlsOpacity ?? 1)
            .background {
                if appearance?.drawsCapsule != false {
                    GeometryReader { proxy in
                        let size = proxy.size
                        let width = appearance?.width(fitting: size.width) ?? size.width
                        Color.clear
                            .frame(width: width, height: size.height)
                            .adaptiveGlass(in: Capsule())
                            .traceMimmichFrame("secondaryCapsule", duringPush: true)
                            .opacity(appearance?.capsuleOpacity ?? 1)
                            .position(x: size.width / 2, y: size.height / 2)
                    }
                    .allowsHitTesting(false)
                }
            }
    }
}

struct MimmichTabStrip<Option: Hashable, Item: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selectionAnimation
    let options: [Option]
    let selection: Option?
    var spacing: CGFloat = 2
    @ViewBuilder let item: (Option) -> Item

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(options, id: \.self) { option in
                item(option)
                    .matchedGeometryEffect(id: option, in: selectionAnimation)
            }
        }
        .background {
            if let selection {
                Capsule()
                    .fill(.primary.opacity(0.12))
                    .matchedGeometryEffect(id: selection, in: selectionAnimation, isSource: false)
                    .id(reduceMotion)
                    .allowsHitTesting(false)
            }
        }
        .animation(reduceMotion ? nil : MimmichChromeMetrics.pagePushAnimation, value: selection)
    }
}

struct MimmichSecondaryPicker<Option: Hashable, Title: View>: View {
    @Environment(\.mimmichNativePrimaryToolbar) private var nativeToolbar
    let options: [Option]
    let selection: Option
    let select: (Option) -> Void
    @ViewBuilder let title: (Option) -> Title

    var body: some View {
        MimmichTabStrip(options: options, selection: selection) { option in
            Button { select(option) } label: {
                title(option)
                    .labelStyle(MimmichIconLabelStyle(size: .compact))
                    .font(.callout)
                    .padding(.horizontal, MimmichChromeMetrics.pillLabelInset)
                    .frame(height: MimmichChromeMetrics.compactControlHeight)
                    .contentShape(Capsule())
            }
            .buttonStyle(MimmichControlStyle(selected: option == selection))
            .accessibilityAddTraits(option == selection ? .isSelected : [])
        }
        .padding(.horizontal, MimmichChromeMetrics.pillClusterInset)
        .frame(height: MimmichChromeMetrics.compactPillHeight)
        .fixedSize()
        .mimmichSecondaryCapsule(inPageToolbar: nativeToolbar, selection: selection)
        .frame(maxWidth: .infinity)
        .frame(height: MimmichChromeMetrics.secondaryRowHeight)
    }
}

struct MimmichToolbarButtonGroup<Controls: View>: View {
    var spacing = MimmichChromeMetrics.toolbarButtonSpacing
    @ViewBuilder let controls: Controls

    var body: some View {
        HStack(spacing: spacing) { controls }
            .buttonStyle(MimmichControlStyle())
            .padding(.horizontal, MimmichChromeMetrics.pillVerticalInset)
            .frame(height: MimmichChromeMetrics.primaryPillHeight)
    }
}

struct MimmichToolbarIcon: View {
    let title: LocalizedStringKey
    let symbol: String

    var body: some View {
        Label(title, systemImage: symbol)
            .labelStyle(.iconOnly)
            .mimmichIcon(.toolbar)
            .frame(width: MimmichChromeMetrics.primaryControlHeight, height: MimmichChromeMetrics.primaryControlHeight)
            .contentShape(Rectangle())
            .help(Text(title))
    }
}

struct MimmichNavigationBar<History: View, Promoted: View>: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.pageSwipePreview) private var pagePreview
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mimmichNavigationScroll) private var scroll
    @AppStorage(MimmichTabStyle.key) private var style = MimmichTabStyle.iconAndText
    let navigation: PageNavigation
    let search: SearchFieldModel
    let choose: (MimmichTab) -> Void
    var nativeWindowWidth: CGFloat?
    var viewerPresented = false
    var viewerTitle: AnyView?
    var viewerProgress: CGFloat = 0
    var onTabCenter: ((CGFloat) -> Void)?
    @ViewBuilder let history: () -> History
    @ViewBuilder let promoted: () -> Promoted

    private let tabSpacing: CGFloat = 3
    private var activeTab: MimmichTab { MimmichTab(item: navigation.item) }
    private var expanded: Bool { activeTab == .search && search.expanded }
    private var docked: Bool { !expanded && scroll?.docked(for: navigation.item) == true }
    private var tabWidth: CGFloat {
        guard let nativeWindowWidth else { return style.tabWidth }
        let count = CGFloat(MimmichTab.allCases.count)
        let gaps = tabSpacing * (count - 1) + 2 * MimmichChromeMetrics.pillClusterInset
        let limit = MimmichPrimaryPlacement.nativeTabWidthLimit(windowWidth: nativeWindowWidth, count: count, gaps: gaps,
                                                               minimumSearchWidth: SearchSlotMetrics.minimumWidth,
                                                               leadingExtra: toolsLeadingExtra, trailingExtra: toolsTrailingExtra)
        return min(style.tabWidth, limit)
    }

    private var collapsedWidth: CGFloat {
        let count = CGFloat(MimmichTab.allCases.count)
        return tabWidth * count + tabSpacing * (count - 1) + 2 * MimmichChromeMetrics.pillClusterInset
    }

    private var toolsLeadingExtra: CGFloat {
        MimmichChromeMetrics.pageLeadingWidth(windowWidth: nativeWindowWidth ?? 0) + MimmichChromeMetrics.backControlInset
    }
    private var toolsTrailingExtra: CGFloat {
        MimmichChromeMetrics.pageActionWidth(windowWidth: nativeWindowWidth ?? 0) + MimmichChromeMetrics.pillClusterInset
    }

    var body: some View {
        Group {
            if let nativeWindowWidth {
                let slot = MimmichPrimaryPlacement.nativeSlotWidth(windowWidth: nativeWindowWidth, collapsed: collapsedWidth,
                                                                  leadingExtra: toolsLeadingExtra, trailingExtra: toolsTrailingExtra)
                tabIsland.frame(width: viewerPresented ? 1 : slot, height: 47)
            } else {
                floatingIslands.padding(.horizontal, MimmichChromeMetrics.windowSideInset).frame(height: style.rowHeight)
            }
        }
        .opacity(viewerPresented ? 0 : 1)
        .allowsHitTesting(!viewerPresented)
        .accessibilityHidden(viewerPresented)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.19), value: viewerPresented)
        .clipped()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.32), value: expanded)
    }

    private var floatingIslands: some View {
        Group {
            if #available(macOS 26, *) {
                GlassEffectContainer(spacing: 12) { islands }
            } else {
                islands
            }
        }
    }

    private var islands: some View {
        ZStack {
            tabIsland
            HStack {
                history()
                Spacer(minLength: 0)
                AccountMenu(services: session.services, compact: true)
                    .adaptiveGlass(in: Circle())
            }
        }
    }

    private var tabIsland: some View {
        GeometryReader { proxy in
            let requestedSearchWidth = expanded ? SearchSlotMetrics.width - tabWidth : 0
            let placement = nativeWindowWidth.map {
                MimmichPrimaryPlacement(nativeWindowWidth: $0, collapsed: collapsedWidth,
                                        requestedSearchWidth: requestedSearchWidth, leadingExtra: toolsLeadingExtra,
                                        trailingExtra: toolsTrailingExtra)
            } ?? MimmichPrimaryPlacement(available: proxy.size.width, collapsed: collapsedWidth, requestedSearchWidth: requestedSearchWidth)
            ZStack {
                tabs(searchWidth: placement.searchWidth)
                    .frame(width: placement.width, alignment: .leading)
                    .modifier(MimmichToolbarItemMorph(progress: viewerProgress, arriving: false, hasBoth: viewerTitle != nil))
                    .traceMimmichFrame("primaryTabs", duringPush: true)
                    .position(x: placement.leading + placement.width / 2, y: proxy.size.height / 2)
                    .offset(y: docked ? -MimmichChromeMetrics.dockTravel : 0)
                    .allowsHitTesting(!docked && viewerProgress == 0)
                    .accessibilityHidden(docked || viewerProgress != 0)
                    .animation(reduceMotion ? nil : MimmichChromeMetrics.dockAnimation, value: docked)
                if let viewerTitle {
                    viewerTitle
                        .modifier(MimmichToolbarItemMorph(progress: viewerProgress, arriving: true))
                        .position(x: placement.leading + collapsedWidth / 2, y: proxy.size.height / 2)
                        .accessibilityHidden(viewerProgress != 1)
                        .allowsHitTesting(false)
                }
                if let onTabCenter {
                    Color.clear.frame(width: collapsedWidth, height: 1)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                            if frame.midX > 0 {
                                scroll?.primaryTabsLeading = frame.minX
                                onTabCenter(frame.midX)
                            }
                        }
                        .position(x: placement.leading + collapsedWidth / 2, y: proxy.size.height / 2)
                        .allowsHitTesting(false)
                }
                if nativeWindowWidth != nil, docked, scroll?.toolbarDocked(for: navigation.item) == true {
                    promoted()
                        .modifier(MimmichToolbarItemMorph(progress: viewerProgress, arriving: false, hasBoth: viewerTitle != nil))
                        .position(x: placement.leading + collapsedWidth / 2, y: proxy.size.height / 2)
                        .allowsHitTesting(viewerProgress == 0)
                        .accessibilityHidden(viewerProgress != 0)
                        .transition(.identity)
                }
            }
        }
    }

    private func tabs(searchWidth: CGFloat) -> some View {
        HStack(spacing: tabSpacing) {
            ForEach(MimmichTab.allCases, id: \.self) { tab in
                if tab == .search {
                    searchSlot(width: tabWidth + searchWidth)
                } else {
                    tabButton(tab)
                }
            }
        }
        .background(alignment: .leading) {
            let position = pagePreview?.tabPosition(from: activeTab) ?? CGFloat(activeTab.order)
            // Search is the last slot and expands past its trailing edge.
            let searchFraction = max(0, 1 + position - CGFloat(MimmichTab.search.order))
            Capsule()
                .fill(.primary.opacity(0.12))
                .frame(width: tabWidth + searchWidth * searchFraction)
                .offset(x: position * (tabWidth + tabSpacing))
                .allowsHitTesting(false)
        }
        .animation(reduceMotion ? nil : MimmichChromeMetrics.pagePushAnimation, value: activeTab)
        .mimmichTabCapsule(height: MimmichChromeMetrics.primaryPillHeight)
    }

    private func searchSlot(width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            if expanded {
                searchField
                    .transition(.opacity)
            } else {
                tabButton(.search)
                    .transition(.opacity)
            }
        }
        .frame(width: width, height: MimmichChromeMetrics.primaryControlHeight, alignment: .leading)
        .overlay {
            // Keep one magnifier and title in the hierarchy as they move between the two controls.
            SearchArtworkLayout(style: style, tabWidth: tabWidth, progress: expanded ? 1 : 0) {
                Image(systemName: MimmichTab.search.symbol)
                    .mimmichIcon(.toolbar)
                    .scaleEffect(expanded ? 0.75 : style.searchIconScale)
                    .opacity(expanded ? 0.72 : (style == .textOnly ? 0 : 1))
                Text(MimmichTab.search.title)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .scaleEffect(expanded ? 1 : style.searchCaptionScale)
                    .opacity(expanded ? (search.text.isEmpty ? 0.62 : 0) : (style == .iconOnly ? 0 : 1))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func tabButton(_ tab: MimmichTab) -> some View {
        Button { choose(tab) } label: {
            Group {
                if tab == .search {
                    Color.clear
                } else {
                    tab.label(for: style)
                }
            }
            .frame(width: tabWidth, height: MimmichChromeMetrics.primaryControlHeight)
            .contentShape(Capsule())
        }
        .buttonStyle(MimmichControlStyle(selected: activeTab == tab))
        .accessibilityLabel(Text(tab.title))
        .traceMimmichElement(tab.traceElement)
        .accessibilityAddTraits(activeTab == tab ? .isSelected : [])
        .help(Text(tab.title))
    }

    private var searchField: some View {
        HStack(spacing: SearchSlotMetrics.clearSpacing) {
            NativeSearchField(model: search, prompt: "", embeddedInNavigation: true)
                .frame(minWidth: 0, maxWidth: .infinity)
                .frame(height: 18)
                .accessibilityLabel("Search")
                .accessibilityAction(named: "Collapse Search") { search.collapse() }
                .traceMimmichElement(.searchField)
                .traceMimmichFrame("globalSearch.field", duringPush: true)
            Button {
                search.submit("")
                search.focus()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .mimmichIcon(.inline)
                    .foregroundStyle(.secondary)
                    .frame(width: SearchSlotMetrics.clearWidth, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MimmichControlStyle())
            .opacity(search.text.isEmpty ? 0 : 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: search.text.isEmpty)
            .disabled(search.text.isEmpty)
            .allowsHitTesting(!search.text.isEmpty)
            .accessibilityHidden(search.text.isEmpty)
            .accessibilityLabel("Clear Search Text")
            .help("Clear Search Text")
        }
        .padding(.leading, SearchSlotMetrics.fieldInset)
        .padding(.trailing, SearchSlotMetrics.spacing)
        .frame(height: MimmichChromeMetrics.primaryControlHeight)
        .background { SearchFieldClickArea(model: search) }
    }
}

private extension MimmichTabStyle {
    var iconSize: MimmichIconSize { self == .iconAndText ? .tab : .toolbar }
    var searchIconScale: CGFloat { iconSize.points / MimmichIconSize.toolbar.points }
    var captionSize: CGFloat { self == .textOnly ? 11 : 9.5 }
    var searchCaptionScale: CGFloat { captionSize / 13 }
}

private enum SearchSlotMetrics {
    static let fieldInset: CGFloat = 28
    static let clearWidth: CGFloat = 24
    static let clearSpacing: CGFloat = 6
    static let spacing: CGFloat = 4
    static let width: CGFloat = 178
    static let minimumWidth: CGFloat = 136
}

private struct SearchArtworkLayout: Layout {
    let style: MimmichTabStyle
    let tabWidth: CGFloat
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: tabWidth, height: MimmichChromeMetrics.primaryControlHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let icon = subviews[0].sizeThatFits(.unspecified)
        let title = subviews[1].sizeThatFits(.unspecified)
        let center = tabWidth / 2
        let iconLift = style == .iconAndText ? (title.height * style.searchCaptionScale + 1) / 2 : 0
        let titleDrop = style == .iconAndText ? (icon.height * style.searchIconScale + 1) / 2 : 0
        // Give the stacked artwork room to separate before it settles on a shared centerline.
        let horizontal = progress * (2 - progress)
        let vertical = progress * progress

        subviews[0].place(at: CGPoint(x: bounds.minX + center + (15 - center) * horizontal,
                                      y: bounds.midY - iconLift * (1 - vertical)), anchor: .center, proposal: .unspecified)
        let titleCenter = SearchSlotMetrics.fieldInset + title.width / 2
        subviews[1].place(at: CGPoint(x: bounds.minX + center + (titleCenter - center) * horizontal,
                                      y: bounds.midY + titleDrop * (1 - vertical)), anchor: .center, proposal: .unspecified)
    }
}

struct MimmichBackControl: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isAvailable: Bool
    let action: () -> Void

    var body: some View {
        ZStack {
            if isAvailable {
                button.transition(.scale(scale: 0.06).combined(with: .opacity))
            }
        }
        .frame(width: MimmichChromeMetrics.primaryPillHeight, height: MimmichChromeMetrics.primaryPillHeight)
        .animation(reduceMotion ? nil : MimmichChromeMetrics.backAnimation, value: isAvailable)
        .allowsHitTesting(isAvailable)
        .accessibilityHidden(!isAvailable)
    }

    private var button: some View {
        MimmichBackButton {
            MimmichUITrace.action(.historyBack)
            action()
        }
        .traceMimmichElement(.historyBack)
        .traceMimmichFrame("windowHistory", immediately: true, duringPush: true)
    }
}

struct MimmichBackButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Back", systemImage: "chevron.left")
                .labelStyle(.iconOnly)
                .mimmichIcon(.toolbar)
                .frame(width: MimmichChromeMetrics.primaryPillHeight, height: MimmichChromeMetrics.primaryPillHeight)
                .contentShape(Circle())
        }
        .buttonStyle(MimmichControlStyle())
        .adaptiveGlass(in: Circle(), interactive: true)
        .accessibilityLabel("Back")
        .help("Back")
    }
}
