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
        case .photos: "photo.on.rectangle.angled"
        case .videos: "play.rectangle"
        case .albums: "rectangle.stack"
        case .map: "globe.europe.africa"
        case .library: "books.vertical.fill"
        case .search: "magnifyingglass"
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
    @Entry var mimmichTimelineGroupingOffset: CGFloat = 0
    @Entry var mimmichSharesPageToolGlass = false
    @Entry var mimmichCardToolbarRoute: AnyHashable?
}

struct MimmichPageTools {
    enum Appearance: Equatable { case timelineOptions }

    let leading: AnyView?
    let actions: AnyView?
    let actionAppearance: Appearance?
}

struct MimmichToolbarHandoff {
    let current: AnyHashable
    var target: AnyHashable? = nil
    var progress: CGFloat = 0

    var visibleRoute: AnyHashable { progress >= 0.5 ? target ?? current : current }
}

struct MimmichPageToolbarContent {
    var tools: [AnyHashable: MimmichPageTools] = [:]
    var cardHandoffs: [AnyHashable: MimmichToolbarHandoff] = [:]

    func handoff(for route: AnyHashable) -> MimmichToolbarHandoff {
        guard let card = cardHandoffs[route] else { return MimmichToolbarHandoff(current: route) }
        if card.target != nil { return card }
        return handoff(for: card.current)
    }

    mutating func mergeTools(_ tools: [AnyHashable: MimmichPageTools]) {
        self.tools.merge(tools) { current, next in
            MimmichPageTools(leading: next.leading ?? current.leading, actions: next.actions ?? current.actions,
                             actionAppearance: next.actions == nil ? current.actionAppearance : next.actionAppearance)
        }
    }
}

struct MimmichPageToolbarKey: PreferenceKey {
    static var defaultValue: MimmichPageToolbarContent { .init() }

    static func reduce(value: inout MimmichPageToolbarContent, nextValue: () -> MimmichPageToolbarContent) {
        let next = nextValue()
        value.mergeTools(next.tools)
        value.cardHandoffs.merge(next.cardHandoffs) { _, next in next }
    }
}

private struct MimmichPageToolbar<Leading: View, Actions: View>: ViewModifier {
    @Environment(\.mimmichNativePrimaryToolbar) private var nativeToolbar
    @Environment(\.mimmichPageViewerPresented) private var viewerPresented
    @Environment(\.mimmichPageRoute) private var page
    @Environment(\.mimmichCardToolbarRoute) private var cardRoute
    @Environment(\.mimmichBackdropRoute) private var route
    let enabled: Bool
    let showsLeading: Bool
    let showsActions: Bool
    let actionAppearance: MimmichPageTools.Appearance?
    let leading: () -> Leading
    let actions: () -> Actions

    func body(content: Content) -> some View {
        let tools: [AnyHashable: MimmichPageTools] = if nativeToolbar, enabled, !viewerPresented, let key = cardRoute ?? page {
            [key: MimmichPageTools(leading: showsLeading ? AnyView(leading().environment(\.mimmichBackdropRoute, route)) : nil,
                                   actions: showsActions ? AnyView(actions().environment(\.mimmichBackdropRoute, route)) : nil,
                                   actionAppearance: actionAppearance)]
        } else { [:] }
        content.transformPreference(MimmichPageToolbarKey.self) { value in
            value.mergeTools(tools)
        }
    }
}

struct MimmichPageToolbarHost: View {
    @Environment(LibrarySession.self) private var session
    let showsTools: Bool
    let windowWidth: CGFloat
    let controls: [AnyHashable: MimmichPageTools]
    let current: AnyHashable
    let target: AnyHashable?
    let progress: CGFloat

    var body: some View {
        Color.clear.frame(width: 0, height: 0).toolbar(id: "mimmichWindow") {
            if showsTools {
                mimmichWindowToolbarItem(id: "pageLeading", placement: .navigation) {
                    slot(leading: true, width: MimmichChromeMetrics.pageLeadingWidth(windowWidth: windowWidth))
                }
                mimmichWindowToolbarItem(id: "pageActions", placement: .primaryAction) {
                    HStack(spacing: 4) {
                        slot(leading: false, width: MimmichChromeMetrics.pageActionWidth)
                        AccountMenu(services: session.services, compact: true)
                            .adaptiveGlass(in: Circle(), interactive: true)
                            .traceMimmichFrame("windowAccount", immediately: true, duringPush: true)
                    }
                    .fixedSize()
                    .padding(.trailing, MimmichChromeMetrics.toolbarTrailingPadding)
                }
            }
        }
    }

    private func slot(leading: Bool, width: CGFloat) -> some View {
        let source = controls[current]
        let destination = target.flatMap { controls[$0] }
        let sameAction = !leading && source?.actionAppearance != nil && source?.actionAppearance == destination?.actionAppearance
        return MimmichPageToolSlot(controls: controls, current: current, target: target, progress: progress,
                                   leading: leading, width: width, keepsSource: sameAction)
    }
}

private enum MimmichPageToolLayer: LayoutValueKey {
    enum Role { case shell, source, target }
    static var defaultValue: Role { .shell }
}

private struct MimmichPageToolSlot: View, Animatable {
    let controls: [AnyHashable: MimmichPageTools]
    let current: AnyHashable
    let target: AnyHashable?
    nonisolated var progress: CGFloat
    let leading: Bool
    let width: CGFloat
    let keepsSource: Bool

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
        let amount = arriving ? progress : 1 - progress
        return hasBoth ? max(0, 2 * amount - 1) : amount
    }

    var body: some View {
        let t = min(1, max(0, progress))
        let source = tool(for: current)
        let incoming = target.flatMap(tool)
        let routes: [AnyHashable] = target.map { [current, $0] } ?? [current]
        let hasBoth = source != nil && incoming != nil
        let shellOpacity = hasBoth || target == nil ? 1 : Double(source == nil ? t : 1 - t)
        MimmichPageToolLayout(width: width, leading: leading, progress: t, isTransitioning: target != nil) {
            Color.clear.adaptiveGlass(in: Capsule())
                .traceMimmichFrame(leading ? "pageLeading.glass" : "pageActions.glass", duringPush: true)
                .opacity(shellOpacity)
                .allowsHitTesting(false)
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
        .traceMimmichFrame(leading ? "pageToolbar.leading" : "pageToolbar.actions", duringPush: true)
    }
}

private struct MimmichPageToolLayout: Layout {
    let width: CGFloat
    let leading: Bool
    let progress: CGFloat
    let isTransitioning: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: width, height: MimmichChromeMetrics.primaryPillHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let source = subviews.first { $0[MimmichPageToolLayer.self] == .source }
        let target = subviews.first { $0[MimmichPageToolLayer.self] == .target }
        let from = source?.sizeThatFits(.unspecified).width ?? 0
        let to = target?.sizeThatFits(.unspecified).width ?? 0
        func place(_ view: LayoutSubview?, centerOf fullWidth: CGFloat, size: ProposedViewSize) {
            let x = leading ? bounds.minX + fullWidth / 2 : bounds.maxX - fullWidth / 2
            view?.place(at: CGPoint(x: x, y: bounds.midY), anchor: .center, proposal: size)
        }
        let fraction = isTransitioning ? (from == 0 ? progress : (to == 0 ? 1 - progress : 1)) : 1
        let shellWidth = isTransitioning ? from + (to - from) * progress : from
        let centerWidth = from > 0 && to > 0 ? shellWidth : max(from, to)
        let shell = subviews.first { $0[MimmichPageToolLayer.self] == .shell }
        place(shell, centerOf: centerWidth, size: ProposedViewSize(width: shellWidth, height: bounds.height * fraction))
        place(source, centerOf: from, size: .unspecified)
        place(target, centerOf: to, size: .unspecified)
    }
}

extension View {
    func mimmichPageToolGlass(interactive: Bool = false) -> some View {
        modifier(MimmichPageToolGlass(interactive: interactive))
    }

    @ViewBuilder
    func mimmichSecondaryCapsule(inPageToolbar: Bool, selection: AnyHashable? = nil) -> some View {
        if inPageToolbar { modifier(MimmichSecondaryCapsule(selection: selection)) }
        else { adaptiveGlass(in: Capsule()) }
    }

    func mimmichPageToolbar<Leading: View, Actions: View>(
        enabled: Bool = true, showsLeading: Bool = true, showsActions: Bool = true,
        actionAppearance: MimmichPageTools.Appearance? = nil,
        @ViewBuilder leading: @escaping () -> Leading, @ViewBuilder actions: @escaping () -> Actions
    ) -> some View {
        modifier(MimmichPageToolbar(enabled: enabled, showsLeading: showsLeading, showsActions: showsActions,
                                    actionAppearance: actionAppearance, leading: leading, actions: actions))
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

struct MimmichSecondaryPicker<Option: Hashable, Title: View>: View {
    @Environment(\.mimmichNativePrimaryToolbar) private var nativeToolbar
    @Environment(\.mimmichTimelineGroupingOffset) private var offset
    let options: [Option]
    let selection: Option
    let select: (Option) -> Void
    @ViewBuilder let title: (Option) -> Title

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                Button { select(option) } label: {
                    title(option)
                        .font(.callout)
                        .padding(.horizontal, MimmichChromeMetrics.pillLabelInset)
                        .frame(height: MimmichChromeMetrics.compactControlHeight)
                        .background { if option == selection { Capsule().fill(.primary.opacity(0.12)) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(option == selection ? .isSelected : [])
            }
        }
        .padding(.horizontal, MimmichChromeMetrics.pillClusterInset)
        .frame(height: MimmichChromeMetrics.compactPillHeight)
        .fixedSize()
        .mimmichSecondaryCapsule(inPageToolbar: nativeToolbar, selection: selection)
        .offset(x: nativeToolbar ? offset : 0)
        .frame(maxWidth: .infinity)
        .frame(height: MimmichChromeMetrics.secondaryRowHeight)
    }
}

struct MimmichToolbarButtonGroup<Controls: View>: View {
    @ViewBuilder let controls: Controls

    var body: some View {
        HStack(spacing: 2) { controls }
            .buttonStyle(.plain)
            .padding(.horizontal, 3)
            .frame(height: MimmichChromeMetrics.primaryPillHeight)
    }
}

struct MimmichToolbarIcon: View {
    let title: LocalizedStringKey
    let symbol: String

    var body: some View {
        Label(title, systemImage: symbol)
            .labelStyle(.iconOnly)
            .font(.system(size: 17, weight: .medium))
            .frame(width: MimmichChromeMetrics.primaryControlHeight, height: MimmichChromeMetrics.primaryControlHeight)
            .contentShape(Circle())
            .help(Text(title))
    }
}

struct MimmichNavigationBar<History: View, Promoted: View>: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mimmichNavigationScroll) private var scroll
    @AppStorage(MimmichTabStyle.key) private var style = MimmichTabStyle.iconAndText
    let navigation: PageNavigation
    let search: SearchFieldModel
    let choose: (MimmichTab) -> Void
    var nativeWindowWidth: CGFloat?
    var viewerPresented = false
    var onTabCenter: ((CGFloat) -> Void)?
    @ViewBuilder let history: () -> History
    @ViewBuilder let promoted: () -> Promoted

    private var activeTab: MimmichTab { MimmichTab(item: navigation.item) }
    private var expanded: Bool { activeTab == .search && search.expanded }
    private var docked: Bool { !expanded && scroll?.docked(for: navigation.item) == true }
    private var tabWidth: CGFloat {
        guard let nativeWindowWidth else { return style.tabWidth }
        let count = CGFloat(MimmichTab.allCases.count)
        let gaps = 3 * (count - 1) + 2 * MimmichChromeMetrics.pillClusterInset
        let slot = MimmichPrimaryPlacement.nativeSlotWidth(windowWidth: nativeWindowWidth, collapsed: 40 * count + gaps,
                                                          leadingExtra: toolsLeadingExtra, trailingExtra: toolsTrailingExtra)
        // Keep the Search field usable at the minimum width while reserving stable tool slots.
        return min(style.tabWidth, max(40, (slot - SearchSlotMetrics.minimumWidth - gaps) / (count - 1)))
    }

    private var collapsedWidth: CGFloat {
        let count = CGFloat(MimmichTab.allCases.count)
        return tabWidth * count + 3 * (count - 1) + 2 * MimmichChromeMetrics.pillClusterInset
    }

    private var toolsLeadingExtra: CGFloat {
        MimmichChromeMetrics.pageLeadingWidth(windowWidth: nativeWindowWidth ?? 0) + 4
    }
    private var toolsTrailingExtra: CGFloat { MimmichChromeMetrics.pageActionWidth + 4 }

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
                history().adaptiveGlass(in: Capsule())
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
                    .traceMimmichFrame("primaryTabs", duringPush: true)
                    .position(x: placement.leading + placement.width / 2, y: proxy.size.height / 2)
                    .offset(y: docked ? -MimmichChromeMetrics.dockTravel : 0)
                    .allowsHitTesting(!docked)
                    .accessibilityHidden(docked)
                    .animation(reduceMotion ? nil : MimmichChromeMetrics.dockAnimation, value: docked)
                if let onTabCenter {
                    Color.clear.frame(width: 1, height: 1)
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).midX } action: { center in
                            if center > 0 { onTabCenter(center) }
                        }
                        .position(x: placement.leading + collapsedWidth / 2, y: proxy.size.height / 2)
                        .allowsHitTesting(false)
                }
                if nativeWindowWidth != nil, docked, scroll?.toolbarDocked(for: navigation.item) == true {
                    promoted()
                        .position(x: placement.leading + collapsedWidth / 2, y: proxy.size.height / 2)
                        .transition(.identity)
                }
            }
        }
    }

    private func tabs(searchWidth: CGFloat) -> some View {
        HStack(spacing: 3) {
            ForEach(MimmichTab.allCases) { tab in
                if tab == .search {
                    searchSlot(width: tabWidth + searchWidth)
                } else {
                    tabButton(tab)
                }
            }
        }
        .padding(.horizontal, MimmichChromeMetrics.pillClusterInset)
        .frame(height: MimmichChromeMetrics.primaryPillHeight)
        .adaptiveGlass(in: Capsule())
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
                    .font(.system(size: 16, weight: .semibold))
                    .scaleEffect((expanded ? 12 : style.iconSize) / 16)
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
                    VStack(spacing: 1) {
                        if style != .textOnly {
                            Image(systemName: tab.symbol)
                                .font(.system(size: style.iconSize, weight: .semibold))
                                .accessibilityHidden(true)
                        }
                        if style != .iconOnly {
                            Text(tab.title)
                                .font(.system(size: style.captionSize))
                                .lineLimit(1)
                        }
                    }
                }
            }
            .frame(width: tabWidth, height: MimmichChromeMetrics.primaryControlHeight)
            .background {
                if activeTab == tab { Capsule().fill(.primary.opacity(0.12)) }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(tab.title))
        .traceMimmichElement(tab.traceElement)
        .accessibilityAddTraits(activeTab == tab ? .isSelected : [])
        .help(Text(tab.title))
    }

    private var searchField: some View {
        HStack(spacing: SearchSlotMetrics.spacing) {
            HStack(spacing: SearchSlotMetrics.clearSpacing) {
                NativeSearchField(model: search, prompt: "", embeddedInNavigation: true)
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .frame(height: 18)
                    .accessibilityLabel("Search")
                    .traceMimmichElement(.searchField)
                    .traceMimmichFrame("globalSearch.field", duringPush: true)
                Button {
                    search.submit("")
                    search.focus()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(width: SearchSlotMetrics.clearWidth, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(search.text.isEmpty ? 0 : 1)
                .disabled(search.text.isEmpty)
                .allowsHitTesting(!search.text.isEmpty)
                .accessibilityHidden(search.text.isEmpty)
                .accessibilityLabel("Clear Search Text")
                .help("Clear Search Text")
            }
            .padding(.leading, SearchSlotMetrics.fieldInset)
            Button {
                MimmichUITrace.action(.searchCollapse)
                search.expanded = false
                search.pendingFocus = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: SearchSlotMetrics.collapseWidth, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Collapse Search")
            .traceMimmichElement(.searchCollapse)
            .help("Collapse Search")
        }
        .padding(.trailing, SearchSlotMetrics.spacing)
    }
}

private extension MimmichTabStyle {
    var iconSize: CGFloat { self == .iconAndText ? 15 : 16 }
    var captionSize: CGFloat { self == .textOnly ? 11 : 9.5 }
    var searchCaptionScale: CGFloat { captionSize / 13 }
}

private enum SearchSlotMetrics {
    static let fieldInset: CGFloat = 28
    static let fieldWidth: CGFloat = 84
    static let clearWidth: CGFloat = 24
    static let collapseWidth: CGFloat = 28
    static let clearSpacing: CGFloat = 6
    static let spacing: CGFloat = 4
    static let width = fieldInset + fieldWidth + clearSpacing + clearWidth + spacing + collapseWidth + spacing
    static let minimumWidth = width - fieldWidth + 42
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
        let titleDrop = style == .iconAndText ? (icon.height * style.iconSize / 16 + 1) / 2 : 0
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

struct MimmichHistoryControls: View {
    let navigation: PageNavigation
    let back: () -> Void
    let forward: () -> Void

    var body: some View {
        HStack(spacing: 3) {
            historyButton("Back", symbol: "chevron.left", element: .historyBack, enabled: navigation.canGoBack, action: back)
            historyButton("Forward", symbol: "chevron.right", element: .historyForward, enabled: navigation.canGoForward, action: forward)
        }
        .padding(.horizontal, MimmichChromeMetrics.pillClusterInset)
        .frame(height: MimmichChromeMetrics.primaryPillHeight)
        .traceMimmichFrame("windowHistory", immediately: true, duringPush: true)
    }

    private func historyButton(_ title: LocalizedStringResource, symbol: String, element: MimmichUIElement, enabled: Bool,
                               action: @escaping () -> Void) -> some View {
        Button {
            MimmichUITrace.action(element)
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 30, height: MimmichChromeMetrics.primaryControlHeight)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? .primary : .tertiary)
        .disabled(!enabled)
        .accessibilityLabel(Text(title))
        .traceMimmichElement(element)
        .help(Text(title))
    }
}
