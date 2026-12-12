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
        case .explore(.map), .explore(.places): self = .map
        case .search: self = .search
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
}

private struct MimmichPageToolbar<Leading: View, Actions: View>: ViewModifier {
    @Environment(LibrarySession.self) private var session
    @Environment(\.mimmichNativePrimaryToolbar) private var nativeToolbar
    @Environment(\.mimmichOwnsPageToolbar) private var ownsToolbar
    @Environment(\.mimmichPagePushInProgress) private var pushInProgress
    @Environment(\.mimmichPageViewerPresented) private var viewerPresented
    let enabled: Bool
    let showsLeading: Bool
    let leading: () -> Leading
    let actions: () -> Actions

    func body(content: Content) -> some View {
        content.toolbar(id: "mimmichWindow") {
            if nativeToolbar, ownsToolbar, enabled, !viewerPresented {
                if showsLeading {
                    mimmichWindowToolbarItem(id: "pageLeading", placement: .navigation) {
                        leading().fixedSize()
                            .allowsHitTesting(!pushInProgress)
                            .traceMimmichFrame("pageToolbar.leading", duringPush: true)
                    }
                }
                mimmichWindowToolbarItem(id: "pageActions", placement: .primaryAction) {
                    HStack(spacing: 4) {
                        actions().allowsHitTesting(!pushInProgress)
                            .traceMimmichFrame("pageToolbar.actions", duringPush: true)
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
}

extension View {
    func mimmichPageToolbar<Leading: View, Actions: View>(
        enabled: Bool = true, showsLeading: Bool = true,
        @ViewBuilder leading: @escaping () -> Leading, @ViewBuilder actions: @escaping () -> Actions
    ) -> some View {
        modifier(MimmichPageToolbar(enabled: enabled, showsLeading: showsLeading, leading: leading, actions: actions))
    }

    func mimmichPageToolbar<Actions: View>(enabled: Bool = true, @ViewBuilder actions: @escaping () -> Actions) -> some View {
        mimmichPageToolbar(enabled: enabled, showsLeading: false, leading: { EmptyView() }, actions: actions)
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
    var timelineToolbar = false
    var viewerPresented = false
    @ViewBuilder let history: () -> History
    @ViewBuilder let promoted: () -> Promoted

    private var activeTab: MimmichTab { MimmichTab(item: navigation.item) }
    private var expanded: Bool { activeTab == .search && search.expanded }
    private var docked: Bool { !expanded && scroll?.docked(for: navigation.item) == true }
    private var tabWidth: CGFloat {
        guard let nativeWindowWidth else { return style.tabWidth }
        // Use the widest combination of page tools so switching tabs keeps the same tab widths.
        let count = CGFloat(MimmichTab.allCases.count)
        let gaps = 3 * (count - 1) + 2 * MimmichChromeMetrics.pillClusterInset
        return min(style.tabWidth, max(40, (nativeWindowWidth - MimmichChromeMetrics.pageToolsClearance - gaps) / count))
    }

    private var collapsedWidth: CGFloat {
        let count = CGFloat(MimmichTab.allCases.count)
        return tabWidth * count + 3 * (count - 1) + 2 * MimmichChromeMetrics.pillClusterInset
    }

    private var usesSearchSlot: Bool { activeTab == .search }
    private var searchTrailingExtra: CGFloat { MimmichChromeMetrics.primaryPillHeight + 4 }

    var body: some View {
        Group {
            if let nativeWindowWidth {
                let slot = timelineToolbar || usesSearchSlot ? MimmichPrimaryPlacement.nativeSlotWidth(
                    windowWidth: nativeWindowWidth, collapsed: collapsedWidth, timelineToolbar: timelineToolbar,
                    trailingExtra: usesSearchSlot ? searchTrailingExtra : 0
                ) : collapsedWidth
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
            let placement = nativeWindowWidth.flatMap { usesSearchSlot ? $0 : nil }.map {
                MimmichPrimaryPlacement(nativeWindowWidth: $0, collapsed: collapsedWidth,
                                        requestedSearchWidth: requestedSearchWidth, trailingExtra: searchTrailingExtra)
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
                if let nativeWindowWidth, docked, scroll?.toolbarDocked(for: navigation.item) == true {
                    promoted()
                        .position(x: timelineToolbar ? proxy.size.width / 2 : MimmichPrimaryPlacement.nativeSlotCenter(windowWidth: nativeWindowWidth, slotWidth: proxy.size.width),
                                  y: proxy.size.height / 2)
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
