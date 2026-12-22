import SwiftUI

struct AlbumsView: View {
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation
    @Environment(\.pageSwipePreview) private var pagePreview
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mimmichNativePrimaryToolbar) private var usesNativeToolbar
    @Environment(\.mimmichWindowToolbarInset) private var windowToolbarInset
    @Environment(\.mimmichWindowWidth) private var windowWidth
    #if DEBUG
    @Environment(\.mimmichPagePushInProgress) private var pushing
    #endif
    @AppStorage(GridMetrics.thumbnailSizeKey) private var thumbnailSize = GridMetrics.defaultSize
    @WindowValue(\.albumFilter) private var filter
    @WindowValue(\.albumGrouping) private var groupBy
    @WindowValue(\.groupOrder) private var groupOrder
    @WindowValue(\.albumSort) private var sortBy
    @WindowValue(\.albumOrder) private var sortOrder
    @WindowValue(\.collapsedGroups) private var collapsedGroups
    @Binding var search: CatalogSearch
    @State private var loading = true
    @State private var retry = 0
    @FocusState private var focusedAlbum: String?

    private var arrangement: AlbumsArrangement {
        AlbumsArrangement(filter: filter, groupBy: groupBy, groupOrder: groupOrder, sortBy: sortBy, sortOrder: sortOrder)
    }

    var body: some View {
        MimmichCardReveal(destination: navigation.card(for: .albums, preview: pagePreview), cover: cover, onReturn: { route in
            if case .album(let id) = route { focusedAlbum = id }
        }) { phase in
            catalog(active: phase == .interactive)
                .mimmichCollectionCrossfade(filter)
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
                #if DEBUG
                .onChange(of: pushing, initial: true) { _, active in
                    traceToolbar(active ? "transition" : "settled")
                }
                #endif
        } detail: { route in
            if case .album(let id) = route {
                AlbumDetailView(id: id, onClose: { navigation.removeCard(route, from: .albums) })
                    .mimmichSlidingPageContent()
            }
        }
        .task(id: retry) {
            loading = true
            await session.reloadAlbums()
            loading = false
        }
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
        let term = search.term
        let matches = session.albums.filter { term.isEmpty || $0.albumName.localizedCaseInsensitiveContains(term) }
        let groups = arrangement.groups(matches, userID: session.user?.id)
        return Group {
            if groups.isEmpty && loading {
                ProgressView().controlSize(.large)
            } else if groups.isEmpty, let error = session.services.albumsLoadError {
                CatalogLoadFailure(title: "Couldn’t Load Albums", message: error) { retry += 1 }
            } else if groups.isEmpty && !session.albums.isEmpty {
                ContentUnavailableView {
                    Label("No Matching Albums", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("No albums match the selected filter.")
                } actions: {
                    Button("Show All Albums") { search = CatalogSearch(); filter = .all }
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
        let collapsed = collapsed
        let ids = groups.flatMap { group in
            collapsed.isCollapsed(group.id, in: groupBy.collapsingKey) ? [] : group.albums.map(\.id)
        }
        let scope = BrowseScope(query: search.term, filter: filter == .all ? "" : filter.rawValue,
                                order: sortBy.rawValue + sortOrder.rawValue)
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
                                    .mimmichMediaTarget(enabled: active)
                                    .focused($focusedAlbum, equals: album.id)
                                    .traceMimmichElement(.albumCover)
                                    .browseItem(album.id)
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
                            .buttonStyle(MimmichControlStyle(row: true, padding: .fitted))
                            .accessibilityHint(isCollapsed ? Text("Shows the albums in this group") : Text("Hides the albums in this group"))
                        }
                    }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, MimmichChromeMetrics.catalogSideInset)
            .padding(.top, MimmichChromeMetrics.catalogTopInset)
            .padding(.bottom, 20)
            .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: groups.flatMap { $0.albums.map(\.id) })
        }
        .rememberPosition(session.browsing.albums, ids: ids, scope: scope, thumbnailSize: groupBy == .none ? thumbnailSize : nil)
        .suppressHoverWhileScrolling()
        .fastWheelScrolling(active)
    }

    private var albumSearch: some View {
        CatalogSearchControl(search: $search, title: MimmichChromeMetrics.albumSearchTitle, compactTitle: "Albums",
                             closeTitle: "Close Album Search", element: .albumSearch, windowWidth: usesNativeToolbar ? windowWidth : nil)
    }

    private var albumActions: some View {
        MimmichToolbarButtonGroup {
            viewOptions
                .traceMimmichElement(.albumOptions)
                .traceMimmichFrame("albumOptions", duringPush: true)
            Button { session.albumActions.newAlbum() } label: {
                MimmichToolbarIcon(title: "New Album", symbol: "plus")
            }
            .traceMimmichElement(.newAlbum)
            .traceMimmichFrame("albumNew", duringPush: true)
        }
        .mimmichPageToolGlass()
        #if DEBUG
        .onAppear { traceToolbar("actions appeared") }
        .onDisappear { traceToolbar("actions removed") }
        #endif
    }

    #if DEBUG
    private func traceToolbar(_ phase: String) {
        guard let window = session.macWindow, let toolbar = window.toolbar else {
            MimmichLayoutLog.event("albums toolbar \(phase) unavailable")
            return
        }
        let items = toolbar.items.compactMap { item -> String? in
            let id = item.itemIdentifier.rawValue
            guard ["pageLeading", "windowTabs", "pageActions"].contains(id) else { return nil }
            guard let view = item.view else { return "\(id)=missing" }
            return "\(id)=\(view.window === window ? "attached" : "detached")"
        }
        MimmichLayoutLog.event("albums toolbar \(phase) window=\(window.windowNumber) \(items.joined(separator: " "))")
    }
    #endif

    private var viewOptions: some View {
        let scope = ViewOptionsScope(filters: [filter == .all ? nil : filter.title], fallback: AlbumsFilter.all.title) {
            filter = .all
        }
        return ViewOptionsButton(scope: scope) {
            ViewOptionsGroup("Show", symbol: "rectangle.stack") {
                Picker("Show", selection: $filter) {
                    Text("All").tag(AlbumsFilter.all)
                    Text("Mine").tag(AlbumsFilter.owned)
                    Text("Shared").tag(AlbumsFilter.shared)
                }
                .traceMimmichElement(.albumScope)
                .onChange(of: filter) { MimmichUITrace.action(.albumScope, "change") }
            }
            #if DEBUG
            .onAppear { traceToolbar("options appeared") }
            .onDisappear { traceToolbar("options disappeared") }
            #endif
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
            Text(album.albumName)
                .font(.callout.weight(.medium))
                .multilineTextAlignment(.center)
                .lineLimit(2)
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
