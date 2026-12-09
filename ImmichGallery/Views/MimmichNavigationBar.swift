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
        case .library: "books.vertical"
        case .search: "magnifyingglass"
        }
    }
}

enum MimmichTabStyle: String, CaseIterable, Identifiable {
    case iconAndText, textOnly, iconOnly

    static let key = "mimmich.tabStyle"
    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .iconAndText: "Icon and Text"
        case .textOnly: "Text Only"
        case .iconOnly: "Icon Only"
        }
    }
}

struct MimmichNavigationInset<Bar: View>: ViewModifier {
    @ViewBuilder let bar: () -> Bar

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.safeAreaBar(edge: .top, spacing: 0, content: bar)
        } else {
            content.safeAreaInset(edge: .top, spacing: 0, content: bar)
        }
    }
}

struct MimmichNavigationBar: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mimmichNavigationScroll) private var scroll
    @AppStorage(MimmichTabStyle.key) private var style = MimmichTabStyle.iconAndText
    let navigation: PageNavigation
    let search: SearchFieldModel
    let choose: (MimmichTab) -> Void
    let back: () -> Void
    let forward: () -> Void
    var viewerPresented = false

    private var activeTab: MimmichTab { MimmichTab(item: navigation.item) }
    private var expanded: Bool { activeTab == .search && search.expanded }
    private var docked: Bool { !expanded && scroll?.docked(for: navigation.item) == true }

    var body: some View {
        Group {
            if #available(macOS 26, *) {
                GlassEffectContainer(spacing: 12) { islands }
            } else {
                islands
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .opacity(viewerPresented ? 0 : 1)
        .allowsHitTesting(!viewerPresented)
        .accessibilityHidden(viewerPresented)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.19), value: viewerPresented)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { scroll?.resize($0) }
        .clipped()
        .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: expanded)
    }

    private var islands: some View {
        HStack(spacing: 12) {
            HStack(spacing: 3) {
                historyButton("Back", symbol: "chevron.left", enabled: navigation.canGoBack, action: back)
                historyButton("Forward", symbol: "chevron.right", enabled: navigation.canGoForward, action: forward)
            }
            .padding(4)
            .adaptiveGlass(in: Capsule())

            HStack(spacing: 3) {
                ForEach(MimmichTab.allCases) { tab in
                    if tab == .search && expanded {
                        HStack(spacing: 2) {
                            tabButton(tab, showSelection: false)
                            searchField
                        }
                        .background(.primary.opacity(0.12), in: Capsule())
                    } else {
                        tabButton(tab)
                    }
                }
            }
            .padding(4)
            .adaptiveGlass(in: Capsule())
            .frame(maxWidth: .infinity)
            .offset(y: docked ? -(scroll?.primaryHeight ?? 61) : 0)
            .allowsHitTesting(!docked)
            .accessibilityHidden(docked)
            .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: docked)

            AccountMenu(services: session.services, compact: true)
                .adaptiveGlass(in: Circle())
        }
    }

    private func tabButton(_ tab: MimmichTab, showSelection: Bool = true) -> some View {
        Button { choose(tab) } label: {
            VStack(spacing: 2) {
                if style != .textOnly {
                    Image(systemName: tab.symbol)
                        .font(.system(size: 18, weight: .semibold))
                        .accessibilityHidden(true)
                }
                if style != .iconOnly {
                    Text(tab.title)
                        .font(style == .textOnly ? .callout : .caption)
                        .lineLimit(1)
                }
            }
            .frame(minWidth: style == .iconOnly ? 36 : 52, minHeight: style == .iconAndText ? 39 : 30)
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
                .frame(minWidth: 120, idealWidth: 180, maxWidth: 270)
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
