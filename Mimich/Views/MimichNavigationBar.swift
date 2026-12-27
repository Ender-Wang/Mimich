import SwiftUI

enum MimichTab: Int, CaseIterable, Identifiable {
    case photos, videos, albums, map, library, search

    var id: Self { self }
    var order: Int { rawValue }

    var traceElement: MimichUIElement {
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

    func label(for style: MimichTabStyle) -> some View {
        VStack(spacing: 1) {
            if style != .textOnly {
                Image(systemName: symbol)
                    .mimichIcon(style.iconSize)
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

enum MimichTabStyle: String, CaseIterable, Identifiable {
    case iconAndText, textOnly, iconOnly

    static let key = "mimich.tabStyle"
    var id: Self { self }
    var rowHeight: CGFloat { MimichChromeMetrics.primaryRowHeight }
    var tabWidth: CGFloat { self == .iconOnly ? 48 : 64 }
    static let tabSpacing: CGFloat = 3
    static var gaps: CGFloat { tabSpacing * CGFloat(MimichTab.allCases.count - 1) + 2 * MimichChromeMetrics.pillClusterInset }

    var title: LocalizedStringResource {
        switch self {
        case .iconAndText: "Icon and Text"
        case .textOnly: "Text Only"
        case .iconOnly: "Icon Only"
        }
    }
}

extension EnvironmentValues {
    @Entry var mimichPrimaryChromeHeight: CGFloat = 0
    @Entry var mimichSecondaryBarOffset: CGFloat = 0
    @Entry var mimichSharesPageToolGlass = false
    @Entry var mimichCardToolbarRoute: AnyHashable?
}

struct MimichPageTools {
    enum Appearance: Equatable { case timelineOptions }

    let leading: AnyView?
    let actions: AnyView?
    let actionAppearance: Appearance?
    var catalogTitle: CatalogTitle?
}

struct MimichViewerTools: Equatable {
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

struct MimichPageToolbarContent {
    var tools: [AnyHashable: MimichPageTools] = [:]
    var cardHandoffs: [AnyHashable: MimichToolbarHandoff] = [:]
    var viewers: [AnyHashable: MimichViewerTools] = [:]

    func handoff(for route: AnyHashable) -> MimichToolbarHandoff {
        guard let card = cardHandoffs[route] else { return MimichToolbarHandoff(current: route) }
        if card.target != nil { return card }
        return handoff(for: card.current)
    }

    mutating func mergeTools(_ tools: [AnyHashable: MimichPageTools]) {
        self.tools.merge(tools) { current, next in
            MimichPageTools(leading: next.leading ?? current.leading, actions: next.actions ?? current.actions,
                             actionAppearance: next.actions == nil ? current.actionAppearance : next.actionAppearance,
                             catalogTitle: next.catalogTitle ?? current.catalogTitle)
        }
    }
}

struct MimichPageToolbarKey: PreferenceKey {
    static var defaultValue: MimichPageToolbarContent { .init() }

    static func reduce(value: inout MimichPageToolbarContent, nextValue: () -> MimichPageToolbarContent) {
        let next = nextValue()
        value.mergeTools(next.tools)
        value.cardHandoffs.merge(next.cardHandoffs) { _, next in next }
        value.viewers.merge(next.viewers) { _, next in next }
    }
}

private struct MimichPageToolbar<Leading: View, Actions: View>: ViewModifier {
    @Environment(\.mimichNativePrimaryToolbar) private var nativeToolbar
    @Environment(\.mimichPageRoute) private var page
    @Environment(\.mimichCardToolbarRoute) private var cardRoute
    @Environment(\.mimichBackdropRoute) private var route
    let enabled: Bool
    let showsLeading: Bool
    let showsActions: Bool
    let actionAppearance: MimichPageTools.Appearance?
    let catalogTitle: CatalogTitle?
    let leading: () -> Leading
    let actions: () -> Actions

    func body(content: Content) -> some View {
        let tools: [AnyHashable: MimichPageTools] = if nativeToolbar, enabled, let key = cardRoute ?? page {
            [key: MimichPageTools(leading: showsLeading ? AnyView(leading().environment(\.mimichBackdropRoute, route)) : nil,
                                   actions: showsActions ? AnyView(actions().environment(\.mimichBackdropRoute, route)) : nil,
                                   actionAppearance: actionAppearance, catalogTitle: catalogTitle)]
        } else { [:] }
        content.transformPreference(MimichPageToolbarKey.self) { value in
            value.mergeTools(tools)
        }
    }
}

struct MimichPageToolbarHost: View, Animatable {
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let showsTools: Bool
    let windowWidth: CGFloat
    let controls: [AnyHashable: MimichPageTools]
    let pageHandoff: MimichToolbarHandoff
    let viewer: MimichViewerTools?
    let history: AnyView
    let principal: (AnyView?, CGFloat) -> AnyView
    nonisolated var pagePreview: PageSwipePreview?

    // Sample the page spring before crossing into the native toolbar's separate hosting view.
    nonisolated var animatableData: CGFloat {
        get { pagePreview?.progress ?? 0 }
        set { pagePreview?.progress = newValue }
    }

    @State private var retainedViewer: MimichViewerTools?
    @State private var viewerProgress: CGFloat = 0
    @State private var switchingViewer = false
    @State private var viewerAnimation = UUID()
    @State private var backInset: CGFloat?
    @State private var showingIndex = false
    @AppStorage(MimichTabStyle.key) private var tabStyle = MimichTabStyle.iconAndText

    private enum SlotRoute: Hashable { case history, viewer }
    private var viewerRoute: AnyHashable { AnyHashable(SlotRoute.viewer) }
    private var historyRoute: AnyHashable { AnyHashable(SlotRoute.history) }
    private var shownViewer: MimichViewerTools? { viewer ?? retainedViewer.flatMap { $0.isPrivate ? nil : $0 } }
    private var shownProgress: CGFloat { shownViewer == nil ? 0 : viewerProgress }
    private var suppressHover: Bool { pagePreview != nil || pageHandoff.target != nil || switchingViewer }
    private var toolbarLayout: MimichChromeMetrics.ToolbarLayout {
        let tools = controls[pageHandoff.target ?? pageHandoff.current]
        return .init(windowWidth: windowWidth, preferredTabWidth: tabStyle.tabWidth,
                     count: CGFloat(MimichTab.allCases.count), gaps: MimichTabStyle.gaps,
                     hasIndex: session.services.libraryIndex != nil || session.services.catalog != nil,
                     needsBackAndTools: navigation.canGoBack && tools?.leading != nil)
    }
    private var pageBackInset: CGFloat {
        navigation.canGoBack ? MimichChromeMetrics.backControlInset : 0
    }

    private var toolHandoff: MimichToolbarHandoff {
        if switchingViewer, shownViewer != nil {
            return MimichToolbarHandoff(current: pageHandoff.visibleRoute, target: viewerRoute, progress: viewerProgress)
        }
        if viewerProgress == 1, shownViewer != nil { return MimichToolbarHandoff(current: viewerRoute) }
        return pageHandoff
    }

    var body: some View {
        if showsTools {
            let handoff = toolHandoff
            CatalogToolbarTitle(current: controls[handoff.current]?.catalogTitle,
                                target: handoff.target.flatMap { controls[$0]?.catalogTitle },
                                showsHelp: handoff.target == nil, animatableData: handoff.progress)
        }
        Color.clear.frame(width: 0, height: 0).toolbar(id: mimichWindowToolbarID) {
            if showsTools {
                let layout = toolbarLayout
                mimichWindowToolbarItem(id: "windowTabs", placement: .principal) {
                    principal(shownViewer?.title, shownProgress)
                        .environment(\.mimichToolbarLayout, layout)
                        .environment(\.pageSwipePreview, pagePreview)
                        .environment(\.mimichHoverSuppressed, suppressHover)
                        .allowsHitTesting(!switchingViewer)
                        .accessibilityHidden(switchingViewer)
                }
                mimichWindowToolbarItem(id: "pageLeading", placement: .navigation) {
                    leadingTools(width: layout.leadingExtra)
                        .environment(\.mimichHoverSuppressed, suppressHover)
                }
                mimichWindowToolbarItem(id: "pageActions", placement: .primaryAction) {
                    ZStack(alignment: .trailing) {
                        slot(leading: false, width: layout.trailingWidth, trailingInset: layout.inset)
                        HStack(spacing: MimichChromeMetrics.pillClusterInset) {
                            if let catalog = session.services.catalog {
                                CatalogToolbarActions(launch: catalog.launch)
                            } else {
                                if let sync = session.services.libraryIndex?.background {
                                    LibraryIndexButton(sync: sync, presented: $showingIndex)
                                        .transition(.opacity.combined(with: .scale(scale: 0.85)))
                                }
                                AccountMenu(services: session.services, compact: true)
                                    .adaptiveGlass(in: Circle(), interactive: true)
                                    .traceMimichFrame("windowAccount", immediately: true, duringPush: true)
                            }
                        }
                        .modifier(MimichToolbarItemMorph(progress: shownProgress, arriving: false, hasBoth: false))
                        .allowsHitTesting(!switchingViewer && shownProgress == 0)
                        .accessibilityHidden(switchingViewer || shownProgress != 0)
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: layout.inset)
                    .frame(width: layout.trailingWidth, alignment: .trailing)
                    .onChange(of: session.services.libraryIndex == nil) { _, unavailable in
                        if unavailable { showingIndex = false }
                    }
                    .onChange(of: viewer != nil) { if viewer != nil { showingIndex = false } }
                    .onChange(of: ObjectIdentifier(session.services)) { showingIndex = false }
                    .fixedSize()
                    .padding(.trailing, MimichChromeMetrics.toolbarTrailingPadding)
                    .environment(\.mimichHoverSuppressed, suppressHover)
                }
            }
        }
        .mimichToolbarSizing(width: windowWidth) { showsTools ? session.macWindow : nil }
        .onChange(of: pageBackInset, initial: true) { _, inset in
            withAnimation(backInset == nil || reduceMotion ? nil : MimichChromeMetrics.backAnimation) {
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

    private func leadingTools(width: CGFloat) -> some View {
        let viewerInset = MimichChromeMetrics.backControlInset
        let pageInset = backInset ?? pageBackInset
        let inset = pageInset + (viewerInset - pageInset) * shownProgress
        // Keep the native item stable so the tab strip stays put while its leading controls move.
        return ZStack(alignment: .leading) {
            historySlot
            slot(leading: true, width: width - inset)
                .modifier(MimichToolbarLeadingInset(inset: inset))
        }
        .frame(width: width, alignment: .leading)
    }

    private var historySlot: some View {
        let tools: [AnyHashable: MimichPageTools] = [historyRoute: MimichPageTools(leading: history, actions: nil, actionAppearance: nil),
            viewerRoute: MimichPageTools(leading: shownViewer?.back, actions: nil, actionAppearance: nil)]
        let handoff = toolHandoff
        return MimichPageToolSlot(controls: tools, current: handoff.current == viewerRoute ? viewerRoute : historyRoute,
                                   target: switchingViewer && shownViewer != nil ? viewerRoute : nil, progress: viewerProgress,
                                   leading: true, width: MimichChromeMetrics.primaryPillHeight, keepsSource: false, drawsGlass: false)
    }

    private func slot(leading: Bool, width: CGFloat, trailingInset: CGFloat = 0) -> some View {
        let handoff = toolHandoff
        var tools = controls
        if let shownViewer {
            tools[viewerRoute] = MimichPageTools(leading: shownViewer.leading, actions: shownViewer.actions, actionAppearance: nil)
        }
        let source = tools[handoff.current]
        let destination = handoff.target.flatMap { tools[$0] }
        let sameAction = !leading && source?.actionAppearance != nil && source?.actionAppearance == destination?.actionAppearance
        return MimichPageToolSlot(controls: tools, current: handoff.current, target: handoff.target, progress: handoff.progress,
                                   leading: leading, width: width, keepsSource: sameAction,
                                   sourceInset: handoff.current == viewerRoute ? 0 : trailingInset,
                                   targetInset: handoff.target == viewerRoute ? 0 : trailingInset)
    }

    private func updateViewer(_ next: MimichViewerTools?, immediately: Bool = false) {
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
            MimichLayoutLog.event("viewer toolbar open=\(endpoint == 1) phase=start")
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
        MimichLayoutLog.event("viewer toolbar open=\(viewerProgress == 1) phase=settled")
    }
}

struct MimichToolbarLeadingInset: ViewModifier, Animatable {
    nonisolated var inset: CGFloat

    nonisolated var animatableData: CGFloat {
        get { inset }
        set { inset = newValue }
    }

    func body(content: Content) -> some View {
        content.padding(.leading, inset)
    }
}

private enum MimichPageToolLayer: LayoutValueKey {
    enum Role { case shell, source, target }
    static var defaultValue: Role { .shell }
}

private struct MimichPageToolSlot: View, Animatable {
    @Environment(\.mimichNavigationScroll) private var scroll
    let controls: [AnyHashable: MimichPageTools]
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
        return MimichToolbarHandoff.scale(progress: progress, arriving: arriving, hasBoth: hasBoth)
    }

    var body: some View {
        let t = min(1, max(0, progress))
        let source = tool(for: current)
        let incoming = target.flatMap(tool)
        let routes: [AnyHashable] = target.map { [current, $0] } ?? [current]
        let hasBoth = source != nil && incoming != nil
        let shellOpacity = hasBoth || target == nil ? 1 : Double(source == nil ? t : 1 - t)
        MimichPageToolLayout(width: width, leading: leading, progress: t, isTransitioning: target != nil,
                             sourceInset: sourceInset, targetInset: targetInset) {
            if drawsGlass {
                Color.clear.adaptiveGlass(in: Capsule())
                    .traceMimichFrame(leading ? "pageLeading.glass" : "pageActions.glass", duringPush: true)
                    .onGeometryChange(for: CGRect.self) { proxy in
                        // A restored timeline title can already be visible while Back slides in.
                        guard leading else { return .zero }
                        let frame = proxy.frame(in: .global)
                        // A tool can shrink away during a page handoff. Keep the title at full height.
                        let height = MimichChromeMetrics.primaryPillHeight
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
                    control.fixedSize(horizontal: !leading, vertical: true)
                        .environment(\.mimichSharesPageToolGlass, true)
                        .environment(\.mimichLeadingToolWidth, leading ? width : nil)
                        .mimichToolbarArtwork(scale: scale)
                        .allowsHitTesting(target == nil)
                        .accessibilityHidden(target != nil)
                        .layoutValue(key: MimichPageToolLayer.self, value: arriving ? .target : .source)
                }
            }
        }
        .traceMimichFrame(drawsGlass ? (leading ? "pageToolbar.leading" : "pageToolbar.actions") : "pageToolbar.history",
                           duringPush: true)
    }
}

private struct MimichPageToolLayout: Layout {
    let width: CGFloat
    let leading: Bool
    let progress: CGFloat
    let isTransitioning: Bool
    let sourceInset: CGFloat
    let targetInset: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: width, height: MimichChromeMetrics.primaryPillHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let source = subviews.first { $0[MimichPageToolLayer.self] == .source }
        let target = subviews.first { $0[MimichPageToolLayer.self] == .target }
        // Offer the real leading slot to adaptive labels. The glass follows the
        // chosen label's intrinsic size, including during a page handoff.
        let offer = ProposedViewSize(width: leading ? width : nil, height: nil)
        let from = source?.sizeThatFits(offer).width ?? 0
        let to = target?.sizeThatFits(offer).width ?? 0
        func place(_ view: LayoutSubview?, centerOf fullWidth: CGFloat, inset: CGFloat, size: ProposedViewSize) {
            let x = leading ? bounds.minX + fullWidth / 2 : bounds.maxX - fullWidth / 2 - inset
            view?.place(at: CGPoint(x: x, y: bounds.midY), anchor: .center, proposal: size)
        }
        let fraction = isTransitioning ? (from == 0 ? progress : (to == 0 ? 1 - progress : 1)) : 1
        let shellWidth = isTransitioning ? from + (to - from) * progress : from
        let centerWidth = from > 0 && to > 0 ? shellWidth : max(from, to)
        let shell = subviews.first { $0[MimichPageToolLayer.self] == .shell }
        let shellInset = isTransitioning ? sourceInset + (targetInset - sourceInset) * progress : sourceInset
        place(shell, centerOf: centerWidth, inset: shellInset, size: ProposedViewSize(width: shellWidth, height: bounds.height * fraction))
        place(source, centerOf: from, inset: sourceInset, size: offer)
        place(target, centerOf: to, inset: targetInset, size: offer)
    }
}

private struct MimichToolbarItemMorph: ViewModifier, Animatable {
    nonisolated var progress: CGFloat
    let arriving: Bool
    var hasBoth = true

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let scale = MimichToolbarHandoff.scale(progress: progress, arriving: arriving, hasBoth: hasBoth)
        content.mimichToolbarArtwork(scale: scale)
    }
}

extension View {
    func mimichPageToolGlass(interactive: Bool = false) -> some View {
        modifier(MimichPageToolGlass(interactive: interactive))
    }

    func mimichTabCapsule(height: CGFloat) -> some View {
        padding(.horizontal, MimichChromeMetrics.pillClusterInset)
            .frame(height: height)
            .background {
                // Keep the selection above the glass.
                Color.clear.adaptiveGlass(in: Capsule()).allowsHitTesting(false)
            }
    }

    @ViewBuilder
    func mimichSecondaryCapsule(inPageToolbar: Bool, selection: AnyHashable? = nil) -> some View {
        if inPageToolbar { modifier(MimichSecondaryCapsule(selection: selection)).alignMimichSecondaryBar() }
        else { adaptiveGlass(in: Capsule()) }
    }

    func alignMimichSecondaryBar() -> some View {
        modifier(MimichSecondaryBarAlignment())
    }

    func mimichPageToolbar<Leading: View, Actions: View>(
        enabled: Bool = true, showsLeading: Bool = true, showsActions: Bool = true,
        actionAppearance: MimichPageTools.Appearance? = nil, catalogTitle: CatalogTitle? = nil,
        @ViewBuilder leading: @escaping () -> Leading, @ViewBuilder actions: @escaping () -> Actions
    ) -> some View {
        modifier(MimichPageToolbar(enabled: enabled, showsLeading: showsLeading, showsActions: showsActions,
                                    actionAppearance: actionAppearance, catalogTitle: catalogTitle, leading: leading, actions: actions))
    }

    func mimichPageToolbar<Actions: View>(enabled: Bool = true, @ViewBuilder actions: @escaping () -> Actions) -> some View {
        mimichPageToolbar(enabled: enabled, showsLeading: false, leading: { EmptyView() }, actions: actions)
    }
}

private struct MimichPageToolGlass: ViewModifier {
    @Environment(\.mimichSharesPageToolGlass) private var sharesGlass
    let interactive: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if sharesGlass { content }
        else { content.adaptiveGlass(in: Capsule(), interactive: interactive) }
    }
}

private struct MimichSecondaryBarAlignment: ViewModifier {
    @Environment(\.mimichNativePrimaryToolbar) private var usesNativeToolbar
    @Environment(\.mimichSecondaryBarOffset) private var offset

    func body(content: Content) -> some View {
        content.offset(x: usesNativeToolbar ? offset : 0)
    }
}

private struct MimichSecondaryCapsule: ViewModifier {
    @Environment(\.mimichPageRoute) private var route
    @Environment(\.mimichSecondaryHandoff) private var handoff
    let selection: AnyHashable?

    func body(content: Content) -> some View {
        content.modifier(MimichSecondaryCapsuleMotion(handoff: handoff))
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key: MimichPageLayoutKey.self, value: route.map {
                        [$0: MimichPageLayout(secondary: MimichSecondaryOptions(width: proxy.size.width, selection: selection))]
                    } ?? [:])
                }
            }
    }
}

private struct MimichSecondaryCapsuleMotion: ViewModifier, Animatable {
    let handoff: MimichSecondaryHandoff?
    var animatableData: CGFloat

    init(handoff: MimichSecondaryHandoff?) {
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
                            .traceMimichFrame("secondaryCapsule", duringPush: true)
                            .opacity(appearance?.capsuleOpacity ?? 1)
                            .position(x: size.width / 2, y: size.height / 2)
                    }
                    .allowsHitTesting(false)
                }
            }
    }
}

struct MimichTabStrip<Option: Hashable, Item: View>: View {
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
        .animation(reduceMotion ? nil : MimichChromeMetrics.pagePushAnimation, value: selection)
    }
}

struct MimichSecondaryPicker<Option: Hashable, Title: View>: View {
    @Environment(\.mimichNativePrimaryToolbar) private var nativeToolbar
    let options: [Option]
    let selection: Option
    let select: (Option) -> Void
    @ViewBuilder let title: (Option) -> Title

    var body: some View {
        MimichTabStrip(options: options, selection: selection) { option in
            Button { select(option) } label: {
                title(option)
                    .labelStyle(MimichIconLabelStyle(size: .compact))
                    .font(.callout)
                    .padding(.horizontal, MimichChromeMetrics.pillLabelInset)
                    .frame(height: MimichChromeMetrics.compactControlHeight)
                    .contentShape(Capsule())
            }
            .buttonStyle(MimichControlStyle(selected: option == selection))
            .accessibilityAddTraits(option == selection ? .isSelected : [])
        }
        .padding(.horizontal, MimichChromeMetrics.pillClusterInset)
        .frame(height: MimichChromeMetrics.compactPillHeight)
        .fixedSize()
        .mimichSecondaryCapsule(inPageToolbar: nativeToolbar, selection: selection)
        .frame(maxWidth: .infinity)
        .frame(height: MimichChromeMetrics.secondaryRowHeight)
    }
}

struct MimichToolbarButtonGroup<Controls: View>: View {
    var spacing = MimichChromeMetrics.toolbarButtonSpacing
    @ViewBuilder let controls: Controls

    var body: some View {
        HStack(spacing: spacing) { controls }
            .buttonStyle(MimichControlStyle())
            .padding(.horizontal, MimichChromeMetrics.pillVerticalInset)
            .frame(height: MimichChromeMetrics.primaryPillHeight)
    }
}

struct MimichToolbarIcon: View {
    let title: LocalizedStringKey
    let symbol: String

    var body: some View {
        Label(title, systemImage: symbol)
            .labelStyle(.iconOnly)
            .mimichIcon(.toolbar)
            .frame(width: MimichChromeMetrics.primaryControlHeight, height: MimichChromeMetrics.primaryControlHeight)
            .contentShape(Rectangle())
            .help(Text(title))
    }
}

struct MimichNavigationBar<History: View, Promoted: View>: View {
    @Environment(\.mimichToolbarLayout) private var toolbarLayout
    @Environment(LibrarySession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mimichNavigationScroll) private var scroll
    @AppStorage(MimichTabStyle.key) private var style = MimichTabStyle.iconAndText
    let navigation: PageNavigation
    let search: SearchFieldModel
    let choose: (MimichTab) -> Void
    var viewerPresented = false
    var viewerTitle: AnyView?
    var viewerProgress: CGFloat = 0
    var onTabCenter: ((CGFloat) -> Void)?
    @ViewBuilder let history: () -> History
    @ViewBuilder let promoted: () -> Promoted

    private var activeTab: MimichTab { MimichTab(item: navigation.item) }
    private var expanded: Bool { activeTab == .search && search.expanded }
    private var docked: Bool { !expanded && scroll?.docked(for: navigation.item) == true }
    private var tabWidth: CGFloat { toolbarLayout?.tabWidth ?? style.tabWidth }
    private var collapsedWidth: CGFloat {
        toolbarLayout?.collapsedWidth ?? (tabWidth * CGFloat(MimichTab.allCases.count) + MimichTabStyle.gaps)
    }

    var body: some View {
        Group {
            if let toolbarLayout {
                tabIsland.frame(width: viewerPresented ? 1 : toolbarLayout.slotWidth, height: 47)
            } else {
                floatingIslands.padding(.horizontal, MimichChromeMetrics.windowSideInset).frame(height: style.rowHeight)
            }
        }
        .opacity(viewerPresented ? 0 : 1)
        .allowsHitTesting(!viewerPresented)
        .accessibilityHidden(viewerPresented)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.19), value: viewerPresented)
        .clipped()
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
                if let catalog = session.services.catalog {
                    CatalogToolbarActions(launch: catalog.launch)
                } else {
                    AccountMenu(services: session.services, compact: true)
                        .adaptiveGlass(in: Circle())
                }
            }
        }
    }

    private var tabIsland: some View {
        GeometryReader { proxy in
            let placement = toolbarLayout?.placement(expanded: expanded) ??
                MimichPrimaryPlacement(available: proxy.size.width, collapsed: collapsedWidth,
                                       requestedSearchWidth: expanded ? MimichChromeMetrics.ToolbarLayout.searchWidth - tabWidth : 0)
            ZStack {
                MimichPrimaryTabs(style: style, activeTab: activeTab, tabWidth: tabWidth,
                                  searchWidth: placement.searchWidth, search: search, expanded: expanded, choose: choose)
                    .frame(width: placement.width, alignment: .leading)
                    .modifier(MimichToolbarItemMorph(progress: viewerProgress, arriving: false, hasBoth: viewerTitle != nil))
                    .traceMimichFrame("primaryTabs", duringPush: true)
                    .position(x: placement.leading + placement.width / 2, y: proxy.size.height / 2)
                    .offset(y: docked ? -MimichChromeMetrics.dockTravel : 0)
                    .allowsHitTesting(!docked && viewerProgress == 0)
                    .accessibilityHidden(docked || viewerProgress != 0)
                    .animation(reduceMotion ? nil : MimichChromeMetrics.dockAnimation, value: docked)
                if let viewerTitle {
                    viewerTitle
                        .modifier(MimichToolbarItemMorph(progress: viewerProgress, arriving: true))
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
                if toolbarLayout != nil, docked, scroll?.toolbarDocked(for: navigation.item) == true {
                    promoted()
                        .modifier(MimichToolbarItemMorph(progress: viewerProgress, arriving: false, hasBoth: viewerTitle != nil))
                        .position(x: placement.leading + collapsedWidth / 2, y: proxy.size.height / 2)
                        .allowsHitTesting(viewerProgress == 0)
                        .accessibilityHidden(viewerProgress != 0)
                        .transition(.identity)
                }
            }
        }
        // The native items stay fixed while the last tab expands inside its slot.
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.32), value: expanded)
    }
}

/// Shared by the signed-in window and the read-only catalog during launch and disconnection.
struct MimichPrimaryTabs: View {
    @Environment(\.pageSwipePreview) private var pagePreview
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let tabSpacing = MimichTabStyle.tabSpacing
    let style: MimichTabStyle
    let activeTab: MimichTab
    let tabWidth: CGFloat
    let searchWidth: CGFloat
    let search: SearchFieldModel
    let expanded: Bool
    let choose: (MimichTab) -> Void

    var body: some View { tabs(searchWidth: searchWidth) }

    private func tabs(searchWidth: CGFloat) -> some View {
        HStack(spacing: tabSpacing) {
            ForEach(MimichTab.allCases, id: \.self) { tab in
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
            let searchFraction = max(0, 1 + position - CGFloat(MimichTab.search.order))
            Capsule()
                .fill(.primary.opacity(0.12))
                .frame(width: tabWidth + searchWidth * searchFraction)
                .offset(x: position * (tabWidth + tabSpacing))
                .allowsHitTesting(false)
        }
        .animation(reduceMotion ? nil : MimichChromeMetrics.pagePushAnimation, value: activeTab)
        .mimichTabCapsule(height: MimichChromeMetrics.primaryPillHeight)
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
        .frame(width: width, height: MimichChromeMetrics.primaryControlHeight, alignment: .leading)
        .overlay {
            // Keep one magnifier and title in the hierarchy as they move between the two controls.
            SearchArtworkLayout(style: style, tabWidth: tabWidth, progress: expanded ? 1 : 0) {
                Image(systemName: MimichTab.search.symbol)
                    .mimichIcon(.toolbar)
                    .scaleEffect(expanded ? 0.75 : style.searchIconScale)
                    .opacity(expanded ? 0.72 : (style == .textOnly ? 0 : 1))
                Text(MimichTab.search.title)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .scaleEffect(expanded ? 1 : style.searchCaptionScale)
                    .opacity(expanded ? (search.text.isEmpty ? 0.62 : 0) : (style == .iconOnly ? 0 : 1))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func tabButton(_ tab: MimichTab) -> some View {
        Button { choose(tab) } label: {
            Group {
                if tab == .search {
                    Color.clear
                } else {
                    tab.label(for: style)
                }
            }
            .frame(width: tabWidth, height: MimichChromeMetrics.primaryControlHeight)
            .contentShape(Capsule())
        }
        .buttonStyle(MimichControlStyle(selected: activeTab == tab))
        .accessibilityLabel(Text(tab.title))
        .traceMimichElement(tab.traceElement)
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
                .traceMimichElement(.searchField)
                .traceMimichFrame("globalSearch.field", duringPush: true)
            Button {
                search.submit("")
                search.focus()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .mimichIcon(.inline)
                    .foregroundStyle(.secondary)
                    .frame(width: SearchSlotMetrics.clearWidth, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MimichControlStyle())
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
        .frame(height: MimichChromeMetrics.primaryControlHeight)
        .background { SearchFieldClickArea(model: search) }
    }
}

private extension MimichTabStyle {
    var iconSize: MimichIconSize { self == .iconAndText ? .tab : .toolbar }
    var searchIconScale: CGFloat { iconSize.points / MimichIconSize.toolbar.points }
    var captionSize: CGFloat { self == .textOnly ? 11 : 9.5 }
    var searchCaptionScale: CGFloat { captionSize / 13 }
}

private enum SearchSlotMetrics {
    static let fieldInset: CGFloat = 28
    static let clearWidth: CGFloat = 24
    static let clearSpacing: CGFloat = 6
    static let spacing: CGFloat = 4
}

private struct SearchArtworkLayout: Layout {
    let style: MimichTabStyle
    let tabWidth: CGFloat
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: tabWidth, height: MimichChromeMetrics.primaryControlHeight))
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

struct MimichBackControl: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isAvailable: Bool
    let action: () -> Void

    var body: some View {
        ZStack {
            if isAvailable {
                button.transition(.scale(scale: 0.06).combined(with: .opacity))
            }
        }
        .frame(width: MimichChromeMetrics.primaryPillHeight, height: MimichChromeMetrics.primaryPillHeight)
        .animation(reduceMotion ? nil : MimichChromeMetrics.backAnimation, value: isAvailable)
        .allowsHitTesting(isAvailable)
        .accessibilityHidden(!isAvailable)
    }

    private var button: some View {
        MimichBackButton {
            MimichUITrace.action(.historyBack)
            action()
        }
        .traceMimichElement(.historyBack)
        .traceMimichFrame("windowHistory", immediately: true, duringPush: true)
    }
}

struct MimichBackButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Back", systemImage: "chevron.left")
                .labelStyle(.iconOnly)
                .mimichIcon(.toolbar)
                .frame(width: MimichChromeMetrics.primaryPillHeight, height: MimichChromeMetrics.primaryPillHeight)
                .contentShape(Circle())
        }
        .buttonStyle(MimichControlStyle())
        .adaptiveGlass(in: Circle(), interactive: true)
        .accessibilityLabel("Back")
        .help("Back")
    }
}
