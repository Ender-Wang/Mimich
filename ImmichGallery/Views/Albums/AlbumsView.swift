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
    @AppStorage("albums.view") private var viewMode = AlbumsViewMode.cover
    @AppStorage("albums.collapsedGroups") private var collapsedGroups = "{}"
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
                .mimmichSecondaryPage(filter)
                .modifier(MimmichNavigationInset(slidesContent: true, fadesControls: !usesNativeToolbar) { albumControls })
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
            LazyVGrid(columns: viewMode == .list ? [GridItem(.flexible())] : MimmichCoverGrid.columns(at: thumbnailSize),
                      spacing: viewMode == .list ? 8 : MimmichCoverGrid.rowSpacing, pinnedViews: [.sectionHeaders]) {
                ForEach(groups) { group in
                    let isCollapsed = collapsed.isCollapsed(group.id, in: groupBy.collapsingKey)
                    Section {
                        if !isCollapsed {
                            ForEach(group.albums) { album in
                                Button { navigation.openCard(.album(album.id)) } label: {
                                    AlbumCell(album: album, pipeline: session.pipeline, sortBy: sortBy, list: viewMode == .list)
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
            .padding(.vertical, 20)
            .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: groups.flatMap { $0.albums.map(\.id) })
            .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: viewMode)
        }
        .scrollPosition(id: Binding(get: { session.albumViewportID }, set: { session.albumViewportID = $0 }), anchor: .top)
        .fastWheelScrolling(active)
    }

    private var albumControls: some View {
        ZStack {
            if !usesNativeToolbar {
                HStack {
                    albumSearch
                    Spacer(minLength: 0)
                    albumActions
                }
            }
            MimmichTabStrip(options: filter == .owned ? AlbumsFilter.allCases : [.all, .shared], selection: filter) { scope in
                switch scope {
                case .all: scopeButton(scope, title: "All", symbol: "rectangle.stack")
                case .owned: scopeButton(scope, title: "Mine", symbol: "person.crop.circle")
                case .shared: scopeButton(scope, title: "Shared", symbol: "person.2")
                }
            }
            .padding(3).mimmichSecondaryCapsule(inPageToolbar: usesNativeToolbar, selection: filter)
        }
        .padding(.horizontal, 16).padding(.vertical, 4)
        .frame(minHeight: MimmichChromeMetrics.secondaryRowHeight)
    }

    private var albumSearch: some View {
        AlbumSearchControl(expanded: $searchExpanded, query: $query, maximumWidth: usesNativeToolbar
            ? MimmichChromeMetrics.pageLeadingWidth(windowWidth: windowWidth) : nil)
    }

    private var albumActions: some View {
        HStack(spacing: 2) {
            viewOptions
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

    private func scopeButton(_ scope: AlbumsFilter, title: LocalizedStringResource, symbol: String) -> some View {
        Button {
            MimmichUITrace.action(.albumScope, "change")
            filter = scope
        } label: {
            Label { Text(title) } icon: { Image(systemName: symbol).mimmichIcon(.compact) }
                .font(.callout)
                .padding(.horizontal, 10)
                .frame(minHeight: 28)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .traceMimmichElement(.albumScope)
        .accessibilityAddTraits(filter == scope ? .isSelected : [])
    }

    private func closeSearch() { searchExpanded = false; query = "" }

    private var viewOptions: some View {
        Menu {
            Picker("Sort Albums", selection: $sortBy) {
                ForEach(AlbumsSortBy.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            Divider()
            orderPicker("Order", $sortOrder).pickerStyle(.inline)
            Divider()
            Toggle("List View", isOn: Binding(get: { viewMode == .list }, set: { viewMode = $0 ? .list : .cover }))
            Toggle("Only My Albums", isOn: Binding(get: { filter == .owned }, set: { filter = $0 ? .owned : .all }))
            Menu("Grouping") {
                Picker("Group By", selection: Binding(
                    get: { arrangement.effectiveGroupBy },
                    set: { option in
                        guard groupBy != option else { return }
                        withAnimation(.smooth(duration: 0.35)) {
                            groupBy = option
                            groupOrder = option.defaultOrder
                        }
                    }
                )) {
                    ForEach(AlbumsGroupBy.allCases) { option in
                        Text(option.title).tag(option).disabled(!arrangement.allows(option))
                    }
                }
                .pickerStyle(.inline)
                orderPicker("Group Order", $groupOrder.animation(.smooth(duration: 0.35))).disabled(arrangement.effectiveGroupBy == .none)
                if viewMode == .cover {
                    let groupBy = arrangement.effectiveGroupBy
                    Button("Expand All Groups") {
                        var groups = collapsed
                        groups.set([], in: groupBy.collapsingKey)
                        withAnimation(.smooth(duration: 0.3)) { collapsedGroups = groups.stored }
                    }
                    .disabled(groupBy == .none)
                    Button("Collapse All Groups") {
                        var groups = collapsed
                        groups.set(arrangement.groups(session.albums, userID: session.user?.id).map(\.id), in: groupBy.collapsingKey)
                        withAnimation(.smooth(duration: 0.3)) { collapsedGroups = groups.stored }
                    }
                    .disabled(groupBy == .none)
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down").mimmichIcon(.toolbar)
                .frame(width: MimmichChromeMetrics.primaryControlHeight, height: MimmichChromeMetrics.primaryControlHeight)
        }
        .menuStyle(.borderlessButton).fixedSize()
        .menuIndicator(.hidden)
        .help("Album Options").accessibilityLabel("Album Options")
        .traceMimmichFrame("albumOptions", duringPush: true)
    }

    private func orderPicker(_ title: LocalizedStringKey, _ order: Binding<AlbumsSortOrder>) -> some View {
        Picker(title, selection: order) {
            ForEach(AlbumsSortOrder.allCases) { Text($0.title).tag($0) }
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
    let list: Bool

    var body: some View {
        let layout = list ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 6))
        layout {
            MimmichCatalogCover(route: .album(album.id), compact: list) {
                RemoteThumbnail(pipeline: pipeline, assetID: album.albumThumbnailAssetId,
                                size: list ? .thumbnail : .preview, traceAlbumCover: true)
            }
            labels.frame(maxWidth: .infinity, alignment: list ? .leading : .center)
            if list { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
        }
        .padding(list ? 6 : 0)
        .contentShape(Rectangle())
    }

    private var labels: some View {
        VStack(alignment: list ? .leading : .center, spacing: 4) {
            HStack(spacing: 4) {
                if album.shared { Image(systemName: "person.2.fill").accessibilityLabel("Shared album") }
                Text("\(album.assetCount) items")
                if let date = sortDate {
                    Text("· \(date)")
                }
            }
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text(album.albumName).font(.callout.weight(.medium)).lineLimit(list ? 1 : 2)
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
