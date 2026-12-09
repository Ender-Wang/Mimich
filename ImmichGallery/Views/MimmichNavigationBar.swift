import SwiftUI

enum MimmichTab: Int, CaseIterable, Identifiable {
    case photos, videos, albums, map, library, search

    var id: Self { self }
    var order: Int { rawValue }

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
}

struct MimmichNavigationBar<History: View>: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mimmichNavigationScroll) private var scroll
    @AppStorage(MimmichTabStyle.key) private var style = MimmichTabStyle.iconAndText
    let navigation: PageNavigation
    let search: SearchFieldModel
    let choose: (MimmichTab) -> Void
    var nativeWindowWidth: CGFloat?
    var viewerPresented = false
    @ViewBuilder let history: () -> History

    private var activeTab: MimmichTab { MimmichTab(item: navigation.item) }
    private var expanded: Bool { activeTab == .search && search.expanded }
    private var docked: Bool { !expanded && scroll?.docked(for: navigation.item) == true }
    private var collapsedWidth: CGFloat { style.tabWidth * CGFloat(MimmichTab.allCases.count) + 23 }

    var body: some View {
        Group {
            if let nativeWindowWidth {
                tabIsland.frame(width: viewerPresented ? 1 : MimmichPrimaryPlacement.nativeSlotWidth(
                    windowWidth: nativeWindowWidth, collapsed: collapsedWidth), height: 47)
            } else {
                floatingIslands.padding(.horizontal, 16).frame(height: style.rowHeight)
            }
        }
        .traceMimmichFrame("primaryControls")
        .opacity(viewerPresented ? 0 : 1)
        .allowsHitTesting(!viewerPresented)
        .accessibilityHidden(viewerPresented)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.19), value: viewerPresented)
        .clipped()
        .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: expanded)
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
            let placement = nativeWindowWidth.map {
                MimmichPrimaryPlacement(nativeWindowWidth: $0, collapsed: collapsedWidth, searching: expanded)
            } ?? MimmichPrimaryPlacement(available: proxy.size.width, collapsed: collapsedWidth, searching: expanded)
            tabs(searchWidth: placement.searchWidth)
                .frame(width: placement.width, alignment: .leading)
                .position(x: placement.leading + placement.width / 2, y: proxy.size.height / 2)
                .offset(y: docked ? -style.rowHeight : 0)
                .allowsHitTesting(!docked)
                .accessibilityHidden(docked)
                .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: docked)
        }
    }

    private func tabs(searchWidth: CGFloat) -> some View {
        HStack(spacing: 3) {
            ForEach(MimmichTab.allCases) { tab in
                if tab == .search && expanded {
                    HStack(spacing: 2) {
                        tabButton(tab, showSelection: false)
                        searchField.frame(width: max(0, searchWidth - 2))
                    }
                    .background(.primary.opacity(0.12), in: Capsule())
                } else {
                    tabButton(tab)
                }
            }
        }
        .padding(4)
        .adaptiveGlass(in: Capsule())
    }

    private func tabButton(_ tab: MimmichTab, showSelection: Bool = true) -> some View {
        Button { choose(tab) } label: {
            VStack(spacing: 2) {
                if style != .textOnly {
                    Image(systemName: tab.symbol)
                        .font(.system(size: 22, weight: .semibold))
                        .accessibilityHidden(true)
                }
                if style != .iconOnly {
                    Text(tab.title)
                        .font(style == .textOnly ? .callout : .caption)
                        .lineLimit(1)
                }
            }
            .frame(width: style.tabWidth - 12, height: style == .iconAndText ? 39 : 30)
            .padding(.horizontal, 6)
            .background {
                if showSelection, activeTab == tab { Capsule().fill(.primary.opacity(0.12)) }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(tab.title))
        .accessibilityAddTraits(activeTab == tab ? .isSelected : [])
        .help(Text(tab.title))
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            NativeSearchField(model: search, prompt: String(localized: "Search"))
                .frame(maxWidth: .infinity)
                .accessibilityLabel("Search")
            Button {
                search.expanded = false
                search.pendingFocus = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Collapse Search")
            .help("Collapse Search")
        }
        .padding(.trailing, 6)
    }
}

struct MimmichHistoryControls: View {
    let navigation: PageNavigation
    let back: () -> Void
    let forward: () -> Void

    var body: some View {
        HStack(spacing: 3) {
            historyButton("Back", symbol: "chevron.left", enabled: navigation.canGoBack, action: back)
            historyButton("Forward", symbol: "chevron.right", enabled: navigation.canGoForward, action: forward)
        }
        .padding(4)
    }

    private func historyButton(_ title: LocalizedStringResource, symbol: String, enabled: Bool,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 30, height: 30)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? .primary : .tertiary)
        .disabled(!enabled)
        .accessibilityLabel(Text(title))
        .help(Text(title))
    }
}
