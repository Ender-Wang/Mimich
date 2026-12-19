import SwiftUI

struct AlbumsView: View {
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mimmichNativePrimaryToolbar) private var usesNativeToolbar
    @Environment(\.mimmichWindowToolbarInset) private var windowToolbarInset
    @Environment(\.mimmichWindowWidth) private var windowWidth
    @AppStorage(GridMetrics.thumbnailSizeKey) private var thumbnailSize = GridMetrics.defaultSize
    @AppStorage("albums.filter") private var filter = AlbumsFilter.all
    @AppStorage("albums.groupBy") private var groupBy = AlbumsGroupBy.none
    @AppStorage("albums.groupOrder") private var groupOrder = AlbumsSortOrder.descending
    @AppStorage("albums.sortBy") private var sortBy = AlbumsSortBy.mostRecentPhoto
    @AppStorage("albums.sortOrder") private var sortOrder = AlbumsSortOrder.ascending
    @AppStorage("albums.collapsedGroups") private var collapsedGroups = "{}"
    @State private var showingOptions = false
    @State private var searchExpanded = false
    @State private var query = ""
    @FocusState private var focusedAlbum: String?

    private var arrangement: AlbumsArrangement {
        AlbumsArrangement(filter: filter, groupBy: groupBy, groupOrder: groupOrder, sortBy: sortBy, sortOrder: sortOrder)
    }

    var body: some View {
        MimmichCardReveal(destination: navigation.card(for: .albums), cover: cover, onReturn: { route in
            if case .album(let id) = route { focusedAlbum = id }
        }) { phase in
            catalog(active: phase == .interactive)
                .modifier(MimmichNavigationInset(slidesContent: true) {
                    if !usesNativeToolbar {
                        HStack {
                            albumSearch
                            Spacer(minLength: 0)
                            albumActions
                        }
                        .padding(.horizontal, MimmichChromeMetrics.windowSideInset)
                        .padding(.vertical, 4)
                    }
                })
                .safeAreaPadding(.top, windowToolbarInset ?? 0)
                .mimmichPageToolbar { albumSearch } actions: { albumActions }
        } detail: { route in
            if case .album(let id) = route {
                AlbumDetailView(id: id, onClose: { navigation.removeCard(route, from: .albums) })
                    .mimmichSlidingPageContent()
            }
        }
        .task { await session.reloadAlbums() }
    }

    private func cover(_ route: SidebarItem) -> CGImage? {
        guard case .album(let id) = route,
              let assetID = session.albums.first(where: { $0.id == id })?.albumThumbnailAssetId else { return nil }
        return session.pipeline.cachedDisplayThumbnailForTransition(assetID, surface: .albumCover)
            ?? session.pipeline.cachedDisplayThumbnailForTransition(assetID)
            ?? session.pipeline.cachedThumbnail(assetID, size: .preview)
            ?? session.pipeline.cachedThumbnail(assetID, size: .thumbnail)
    }

    private func catalog(active: Bool) -> some View {
        let matches = session.albums.filter { query.isEmpty || $0.albumName.localizedCaseInsensitiveContains(query) }
        let groups = arrangement.groups(matches, userID: session.user?.id)
        return Group {
            if groups.isEmpty && !session.albums.isEmpty {
                ContentUnavailableView {
                    Label("No Matching Albums", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("No albums match the selected filter.")
                } actions: {
                    Button("Show All Albums") { closeSearch(); filter = .all }
                }
            } else if groups.isEmpty {
                ContentUnavailableView("No Albums", systemImage: "rectangle.stack",
                                       description: Text("Albums you create or that are shared with you appear here."))
            } else {
                albumGrid(groups, active: active)
            }
        }
    }

    private var collapsed: CollapsedGroups { CollapsedGroups(stored: collapsedGroups) }

    private func albumGrid(_ groups: [AlbumsGroup], active: Bool) -> some View {
        let groupBy = arrangement.effectiveGroupBy
        return ScrollView {
            LazyVGrid(columns: MimmichCoverGrid.columns(at: thumbnailSize),
                      spacing: MimmichCoverGrid.rowSpacing, pinnedViews: [.sectionHeaders]) {
                ForEach(groups) { group in
                    let isCollapsed = collapsed.isCollapsed(group.id, in: groupBy.collapsingKey)
                    Section {
                        if !isCollapsed {
                            ForEach(group.albums) { album in
                                Button { navigation.openCard(.album(album.id)) } label: {
                                    AlbumCell(album: album, pipeline: session.pipeline, sortBy: sortBy)
                                }
                                    .buttonStyle(.plain)
                                    .focused($focusedAlbum, equals: album.id)
                                    .traceMimmichElement(.albumCover)
                                    .id(album.id)
                                    .contextMenu {
                                        MacAlbumWindowMenu(albumID: album.id) // MacIntegration
                                        Divider()
                                        CrosslinkMenuItems(item: .album(album.id)) // Crosslink
                                    }
                            }
                        }
                    } header: {
                        if let header = group.header {
                            // Like Immich, a group header collapses and expands its group.
                            Button {
                                var groups = collapsed
                                groups.toggle(group.id, in: groupBy.collapsingKey)
                                withAnimation(.smooth(duration: 0.3)) { collapsedGroups = groups.stored }
                            } label: {
                                SectionHeader(title: title(header), disclosure: isCollapsed ? .collapsed : .expanded, count: group.albums.count)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint(isCollapsed ? Text("Shows the albums in this group") : Text("Hides the albums in this group"))
                        }
                    }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, MimmichChromeMetrics.catalogSideInset)
            .padding(.top, 8)
            .padding(.bottom, 20)
            .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: groups.flatMap { $0.albums.map(\.id) })
        }
        .scrollPosition(id: Binding(get: { session.albumViewportID }, set: { session.albumViewportID = $0 }), anchor: .top)
        .fastWheelScrolling(active)
    }

    private var albumSearch: some View {
        AlbumSearchControl(expanded: $searchExpanded, query: $query, maximumWidth: usesNativeToolbar
            ? MimmichChromeMetrics.pageLeadingWidth(windowWidth: windowWidth) : nil)
    }

    private var albumActions: some View {
        HStack(spacing: 2) {
            Button { showingOptions.toggle() } label: {
                MimmichToolbarIcon(title: "View Options", symbol: MimmichSymbol.viewOptions)
            }
            .buttonStyle(.plain)
            .traceMimmichElement(.albumOptions)
            .traceMimmichFrame("albumOptions", duringPush: true)
            .popover(isPresented: $showingOptions, arrowEdge: .top) { viewOptions }
            Button { session.albumActions.newAlbum() } label: {
                Image(systemName: "plus").mimmichIcon(.toolbar)
                    .frame(width: MimmichChromeMetrics.primaryControlHeight, height: MimmichChromeMetrics.primaryControlHeight)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain).help("New Album").accessibilityLabel("New Album")
            .traceMimmichElement(.newAlbum)
            .traceMimmichFrame("albumNew", duringPush: true)
        }
        .padding(.horizontal, 3)
        .frame(height: MimmichChromeMetrics.primaryPillHeight)
        .mimmichPageToolGlass()
    }

    private func closeSearch() { searchExpanded = false; query = "" }

    private var viewOptions: some View {
        ViewOptionsPanel {
            ViewOptionsGroup("Show", symbol: "rectangle.stack") {
                Picker("Show", selection: $filter) {
                    Text("All").tag(AlbumsFilter.all)
                    Text("Mine").tag(AlbumsFilter.owned)
                    Text("Shared").tag(AlbumsFilter.shared)
                }
                .traceMimmichElement(.albumScope)
                .onChange(of: filter) { MimmichUITrace.action(.albumScope, "change") }
            }
            Divider()
            ViewOptionsGroup("Sort By", symbol: "list.bullet") {
                Picker("Sort By", selection: $sortBy) {
                    ForEach(AlbumsSortBy.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
            }
            orderPicker("Order", $sortOrder)
            Divider()
            ViewOptionsGroup("Group By", symbol: "rectangle.3.group") {
                Picker("Group By", selection: grouping) {
                    ForEach(AlbumsGroupBy.allCases) { option in
                        Text(option == .none ? "None" : option.title).tag(option).disabled(!arrangement.allows(option))
                    }
                }
            }
            if arrangement.effectiveGroupBy != .none {
                orderPicker("Group Order", $groupOrder.animation(optionsAnimation))
                HStack {
                    Button("Expand All") { setGroupsCollapsed(false) }
                        .accessibilityLabel("Expand All Groups")
                    Spacer()
                    Button("Collapse All") { setGroupsCollapsed(true) }
                        .accessibilityLabel("Collapse All Groups")
                }
                .controlSize(.small)
            }
        }
    }

    private var optionsAnimation: Animation? { reduceMotion ? nil : .smooth(duration: 0.35) }

    private var grouping: Binding<AlbumsGroupBy> {
        Binding(get: { arrangement.effectiveGroupBy }, set: { option in
            guard groupBy != option, arrangement.allows(option) else { return }
            withAnimation(optionsAnimation) {
                groupBy = option
                groupOrder = option.defaultOrder
            }
        })
    }

    private func setGroupsCollapsed(_ collapse: Bool) {
        var groups = collapsed
        let ids = collapse ? arrangement.groups(session.albums, userID: session.user?.id).map(\.id) : []
        groups.set(ids, in: arrangement.effectiveGroupBy.collapsingKey)
        withAnimation(optionsAnimation) { collapsedGroups = groups.stored }
    }

    private func orderPicker(_ title: LocalizedStringKey, _ order: Binding<AlbumsSortOrder>) -> some View {
        ViewOptionsGroup(title, symbol: "arrow.up.arrow.down") {
            Picker(title, selection: order) {
                ForEach(AlbumsSortOrder.allCases) { Text($0.title).tag($0) }
            }
        }
    }

    private func title(_ header: AlbumsGroup.Header) -> String {
        switch header {
        case .year(let year): String(year)
        case .unknownYear: String(localized: "Unknown Year")
        case .mine: String(localized: "My Albums")
        case .owner(let name): name
        }
    }
}

private struct AlbumSearchControl: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var expanded: Bool
    @Binding var query: String
    let maximumWidth: CGFloat?
    @FocusState private var focused: Bool

    var body: some View {
        let fieldWidth = maximumWidth.map { $0 - MimmichChromeMetrics.primaryPillHeight - 16 }
        let title: LocalizedStringResource = (fieldWidth ?? .infinity) < MimmichChromeMetrics.albumSearchTextWidth
            ? "Albums" : MimmichChromeMetrics.albumSearchTitle
        HStack(spacing: 6) {
            Button {
                if expanded { close() }
                else { expanded = true }
            } label: {
                Image(systemName: expanded ? "xmark" : "magnifyingglass").mimmichIcon(.toolbar)
                    .frame(width: MimmichChromeMetrics.primaryPillHeight, height: MimmichChromeMetrics.primaryPillHeight)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(expanded ? "Close Album Search" : "Search Albums")
            .traceMimmichElement(.albumSearch)
            if expanded {
                Text(title).fixedSize()
                    .frame(maxWidth: fieldWidth)
                    .hidden()
                    .overlay {
                        TextField(text: $query) { Text(title) }
                            .textFieldStyle(.plain)
                            .accessibilityLabel("Search Albums")
                            .focused($focused)
                            .onAppear { focused = true }
                            .onExitCommand(perform: close)
                    }
                    .font(.body)
                    .padding(.trailing, 10)
                    .traceMimmichFrame("albumSearch.field", duringPush: true)
            }
        }
        .mimmichPageToolGlass(interactive: true)
        .traceMimmichFrame("albumSearch", duringPush: true)
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: expanded)
        .onChange(of: expanded) { _, expanded in MimmichUITrace.state(.albumSearch, "expanded", expanded) }
    }

    private func close() {
        focused = false
        expanded = false
        query = ""
    }
}

private struct AlbumCell: View {
    let album: Album
    let pipeline: ImagePipeline
    let sortBy: AlbumsSortBy

    var body: some View {
        VStack(spacing: 6) {
            MimmichCatalogCover(route: .album(album.id)) {
                RemoteThumbnail(pipeline: pipeline, assetID: album.albumThumbnailAssetId,
                                size: .preview, traceAlbumCover: true)
            }
            labels.frame(maxWidth: .infinity)
        }
        .contentShape(Rectangle())
    }

    private var labels: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                if album.shared { Image(systemName: "person.2.fill").accessibilityLabel("Shared album") }
                Text("\(album.assetCount) items")
                if let date = sortDate {
                    Text("· \(date)")
                }
            }
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text(album.albumName).font(.callout.weight(.medium)).lineLimit(2)
        }
    }

    private var sortDate: String? {
        let date: String? = switch sortBy {
        case .title, .itemCount: nil
        case .dateCreated: album.createdAt
        case .dateModified: album.updatedAt
        case .mostRecentPhoto: album.endDate
        case .oldestPhoto: album.startDate
        }
        guard let date = date.flatMap(ImmichDate.parse) else { return nil }
        let local = sortBy == .dateCreated || sortBy == .dateModified
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted,
                                               timeZone: local ? .current : .gmt))
    }
}
