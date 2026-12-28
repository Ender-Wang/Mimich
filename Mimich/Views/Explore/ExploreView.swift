import SwiftUI

enum ExplorePage: String, CaseIterable, Hashable {
    case map = "Map", places = "Places", memories = "Memories", tags = "Tags", folders = "Folders", locked = "Locked Folder"
    var title: LocalizedStringResource {
        switch self {
        case .map: "Map"
        case .places: "Places"
        case .memories: "Memories"
        case .tags: "Tags"
        case .folders: "Folders"
        case .locked: "Locked Folder"
        }
    }
    var icon: String {
        switch self {
        case .map: "map"
        case .places: "globe.europe.africa"
        case .memories: "sparkles.rectangle.stack"
        case .tags: "tag"
        case .folders: "folder"
        case .locked: "lock"
        }
    }
}

struct ExploreView: View {
    @Environment(\.pageSwipePreview) private var pagePreview
    let page: ExplorePage
    @Binding var search: CatalogSearch
    var body: some View {
        if page == .map { ExploreMapView() }
        else if page == .places { ExplorePlacesView(search: $search) }
        else { detail.navigationTitle(String(localized: page.title)) }
    }

    private var detail: some View {
        Group {
            switch page {
            case .map, .places: EmptyView()
            case .memories: ExploreMemoriesView()
            case .tags: ExploreTagsView(search: $search)
            case .folders: ExploreFoldersView(search: $search)
            case .locked:
                // A peek at the Library tab must not trigger authentication.
                if pagePreview?.pageTarget == .explore(.locked) {
                    ContentUnavailableView("Locked Folder", systemImage: "lock.fill")
                        .mimichSlidingPageContent()
                } else { ExploreLockedView() }
            }
        }
    }
}

enum PlaceCard: Hashable {
    case city(id: String, name: String)
    case country(PlacesGroup.Header)
}

struct ExplorePlaceTimeline: View {
    @Environment(LibrarySession.self) private var session
    let id: String
    let city: String

    var body: some View {
        AssetGridContainer(source: .explore(.city(city)), title: session.services.placeSync?.city(city, id: id) ?? city)
    }
}

struct ExplorePlacesView: View {
    @Environment(\.pageSwipePreview) private var pagePreview
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation
    @Environment(\.mimichPrimaryChromeHeight) private var primaryChromeHeight
    @Environment(\.mimichNativePrimaryToolbar) private var nativeToolbar
    @Environment(\.mimichTimelineChromeTop) private var chromeTop
    @Environment(\.mimichWindowWidth) private var windowWidth
    @Binding var search: CatalogSearch
    @State private var cities: [AssetResponse] = []
    @State private var error: String?
    @State private var loading = true
    @State private var retry = 0
    @FocusState private var focusedCard: SidebarItem?
    @AppStorage(GridMetrics.thumbnailSizeKey) private var thumbnailSize = GridMetrics.defaultSize
    @WindowValue(\.placesGroup) private var groupBy

    private let route = SidebarItem.explore(.places)
    private var countries: [PlacesGroup] { PlacesArrangement(groupBy: .country).groups(cities) }
    private var catalogTop: CGFloat { (chromeTop ?? 0) + primaryChromeHeight }

    var body: some View {
        MimichCardReveal(destination: navigation.card(for: route, preview: pagePreview), cover: cover, onReturn: { focusedCard = $0 }) { _ in
            let groups = PlacesArrangement(groupBy: groupBy).groups(cities, matching: search.term) { asset in
                guard let labels = session.services.placeSync else { return false }
                let country = asset.exifInfo?.country
                return labels.city(asset.exifInfo?.city ?? "", id: asset.id, country: country).localizedStandardContains(search.term)
                    || labels.country(country ?? "").localizedStandardContains(search.term)
            }
            placesGrid {
                ForEach(groups) { group in
                    if let country = group.header { countryCard(group, country: country) }
                    else { cityCards(group.places) }
                }
            }
            .rememberPosition(session.browsing.places.row(groupBy.rawValue),
                              ids: groups.flatMap { $0.header == nil ? $0.places.map(\.id) : [$0.id] },
                              scope: BrowseScope(query: search.term, order: groupBy.rawValue), thumbnailSize: thumbnailSize)
            .overlay {
                if !cities.isEmpty && !search.term.isEmpty && groups.isEmpty {
                    ContentUnavailableView.search(text: search.term)
                }
            }
            .mimichCollectionCrossfade(groupBy)
            .catalogPageTitle(search: placesSearch)
            .mimichSlidingPageContent()
            .safeAreaPadding(.top, catalogTop)
            .mimichPageToolbar { MimichToolbarButtonGroup { groupingControl } }
            .toolbar {
                if !nativeToolbar {
                    ToolbarItem(placement: .primaryAction) { groupingControl }
                }
            }
            .overlay {
                if cities.isEmpty && loading {
                    MimichCoverGrid.Loading().padding(.top, catalogTop)
                } else if let error {
                    CatalogLoadFailure(title: "Places Unavailable", message: error) { retry += 1 }
                } else if cities.isEmpty {
                    ContentUnavailableView("No Places", systemImage: "globe")
                }
            }
        } detail: { card in
            switch card {
            case .placeCard(.city(let id, let city)): ExplorePlaceTimeline(id: id, city: city)
            case .placeCard(.country(let country)): countryDetail(card: card, country: country)
            default: EmptyView()
            }
        }
        .task(id: retry) {
            loading = true
            error = nil
            defer { loading = false }
            if let browser = session.services.catalog?.launch.browser {
                cities = await browser.cities()
                return
            }
            if cities.isEmpty, let index = session.services.libraryIndex {
                let local = await index.localLocations()
                guard !Task.isCancelled else { return }
                var seen = Set<[String]>()
                cities = local.compactMap { row -> AssetResponse? in
                    guard let city = row.city, !session.services.hiddenAssetIDs.contains(row.id),
                          seen.insert([row.country ?? "", city]).inserted else { return nil }
                    return AssetResponse(id: row.id, type: .image, originalFileName: "", fileCreatedAt: "",
                                         localDateTime: "", isFavorite: false, isTrashed: false,
                                         exifInfo: Exif(city: city, country: row.country))
                }.sorted { ($0.exifInfo?.city ?? "").localizedStandardCompare($1.exifInfo?.city ?? "") == .orderedAscending }
            }
            do { cities = try await session.client.exploreCities().filter { $0.visibility != "locked" } }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private var placesSearch: CatalogSearchControl {
        CatalogSearchControl(search: $search, title: "Search Places", compactTitle: "Places",
                             closeTitle: "Close Places Search", element: .placesSearch, windowWidth: nativeToolbar ? windowWidth : nil)
    }

    private var groupingControl: some View {
        ViewOptionsButton(scope: ViewOptionsScope(groupBy.title)) {
            ViewOptionsGroup("Group By", symbol: "globe.europe.africa") {
                Picker("Group By", selection: $groupBy) {
                    ForEach(PlacesGroupBy.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            }
        }
    }

    private func placesGrid<Cards: View>(@ViewBuilder cards: () -> Cards) -> some View {
        ScrollView {
            LazyVGrid(columns: MimichCoverGrid.columns(at: thumbnailSize), spacing: MimichCoverGrid.rowSpacing, content: cards)
                .scrollTargetLayout()
                .padding([.horizontal, .bottom], MimichChromeMetrics.catalogSideInset)
                .padding(.top, MimichChromeMetrics.catalogTopInset)
        }
        .suppressHoverWhileScrolling()
    }

    private func cityCards(_ places: [AssetResponse], in parent: SidebarItem? = nil) -> some View {
        ForEach(places) { asset in
            if let city = asset.exifInfo?.city {
                let card = SidebarItem.placeCard(.city(id: asset.id, name: city))
                ExplorePlaceCell(asset: asset, city: city, card: card, showsCountry: parent == nil) {
                    navigation.openCard(card, inside: parent)
                }
                .focused($focusedCard, equals: card)
                .browseItem(asset.id)
            }
        }
    }

    private func countryCard(_ group: PlacesGroup, country: PlacesGroup.Header) -> some View {
        let card = SidebarItem.placeCard(.country(country))
        return Button { navigation.openCard(card) } label: {
            ExploreCountryCard(title: title(country), places: group.places, card: card)
        }
        .buttonStyle(.plain)
        .mimichMediaTarget()
        .focused($focusedCard, equals: card)
        .browseItem(group.id)
    }

    private func countryDetail(card: SidebarItem, country: PlacesGroup.Header) -> some View {
        let group = countries.first { $0.header == country }
        let places = group?.places ?? []
        return MimichCardReveal(destination: navigation.card(for: route, inside: card), cover: cover, onReturn: { focusedCard = $0 }) { _ in
            placesGrid { cityCards(places, in: card) }
                .rememberPosition(session.browsing.places.row("country." + (group?.id ?? "")), ids: places.map(\.id),
                                  thumbnailSize: thumbnailSize)
                .catalogPageTitle(title(country))
                .mimichSlidingPageContent()
                .safeAreaPadding(.top, catalogTop)
        } detail: { city in
            if case .placeCard(.city(let id, let name)) = city { ExplorePlaceTimeline(id: id, city: name) }
        }
    }

    private func cover(_ route: SidebarItem) -> CGImage? {
        switch route {
        case .placeCard(.city(let id, _)): return session.pipeline.cachedDisplayThumbnailForTransition(id)
        case .placeCard(.country(let country)):
            guard let group = countries.first(where: { $0.header == country }) else { return nil }
            let tiles = group.places.prefix(group.places.count >= 4 ? 4 : 1)
            let images = tiles.map { session.pipeline.cachedDisplayThumbnailForTransition($0.id) }
            guard images.contains(where: { $0 != nil }) else { return nil }
            let mosaic = ExploreCountryCover(count: images.count) { index in
                Rectangle().fill(.quaternary).overlay {
                    if let image = images[index] {
                        Image(decorative: image, scale: 1).resizable().scaledToFill()
                    }
                }.clipped()
            }
            return ImageRenderer(content: mosaic.frame(width: 256, height: 256)).cgImage
        default: return nil
        }
    }

    private func title(_ header: PlacesGroup.Header) -> String {
        switch header {
        case .country(let country): session.services.placeSync?.country(country) ?? country
        case .unknownCountry: String(localized: "Unknown Country")
        }
    }
}

private struct ExploreCountryCover<Tile: View>: View {
    let count: Int
    @ViewBuilder let tile: (Int) -> Tile

    var body: some View {
        if count >= 4 {
            VStack(spacing: 2) {
                ForEach(0..<2, id: \.self) { row in
                    HStack(spacing: 2) { ForEach(0..<2, id: \.self) { column in tile(row * 2 + column) } }
                }
            }
        } else if count > 0 {
            tile(0)
        }
    }
}

/// A country: a mosaic of its first four places (or the first one's photo), its name and how many places.
private struct ExploreCountryCard: View {
    @Environment(LibrarySession.self) private var session
    let title: String
    let places: [AssetResponse]
    let card: SidebarItem

    var body: some View {
        VStack(alignment: .leading) {
            ExploreCountryCover(count: places.count) { index in
                RemoteThumbnail(pipeline: session.pipeline, assetID: places[index].id)
            }
            .aspectRatio(1, contentMode: .fit)
            .mimichHoverCover(in: .rect(cornerRadius: 10))
            .mimichCardSource(card, cornerRadius: 10)
            PlaceName(text: title).font(.headline).lineLimit(1)
            Text("\(places.count) places").foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }
}

private struct ExplorePlaceCell: View {
    @Environment(LibrarySession.self) private var session
    let asset: AssetResponse
    let city: String
    let card: SidebarItem
    let showsCountry: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading) {
                RemoteThumbnail(pipeline: session.pipeline, assetID: asset.id)
                    .aspectRatio(1, contentMode: .fit)
                    .mimichHoverCover(in: .rect(cornerRadius: 10))
                    .mimichCardSource(card, cornerRadius: 10)
                let country = asset.exifInfo?.country ?? ""
                let labels = session.services.placeSync
                PlaceName(text: labels?.city(city, id: asset.id, country: country) ?? city).font(.headline)
                if showsCountry { PlaceName(text: labels?.country(country) ?? country).foregroundStyle(.secondary) }
            }
        }
        .buttonStyle(.plain)
        .mimichMediaTarget()
        .contextMenu { CrosslinkMenuItems(item: .place(.init(city: city, country: asset.exifInfo?.country))) } // Crosslink
    }
}

struct ExploreFoldersView: View {
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation
    @Environment(\.mimichNativePrimaryToolbar) private var nativeToolbar
    @Environment(\.mimichWindowWidth) private var windowWidth
    @Binding var search: CatalogSearch
    @State private var roots: [ExploreFolderNode]?
    @WindowValue(\.expandedFolders) private var expanded
    @State private var error: String?

    var body: some View {
        let term = search.term
        let matches = term.isEmpty ? [] : ExploreFolderNode.matches(in: roots ?? [], term: term)
        let noResults = roots != nil && !term.isEmpty && matches.isEmpty
        BrowseOutline(roots: term.isEmpty ? (roots ?? []) : matches, children: \.children,
                      expanded: $expanded, memory: session.browsing.folders, query: term) { node in
            folderButton(node, title: term.isEmpty ? node.name : node.id)
        }
        .overlay {
            if let error { ContentUnavailableView("Folders Unavailable", systemImage: "folder", description: Text(error)) }
            else if noResults { ContentUnavailableView.search(text: term) }
        }
        .catalogPageTitle(search: folderSearch)
        .task {
            let library = session.services.libraryIndex
            let ticket = library?.lease
            if let browser = session.services.catalog?.launch.browser {
                roots = ExploreFolderNode.tree(await browser.read([String].self, .folders) ?? [])
                return
            }
            if let paths = await library?.read([String].self, .folders) { roots = ExploreFolderNode.tree(paths) }
            do {
                let paths = try await session.client.explorePaths()
                try Task.checkCancellation()
                roots = ExploreFolderNode.tree(paths)
                if let ticket { await library?.write(paths, .folders, lease: ticket) }
            }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private var folderSearch: CatalogSearchControl {
        CatalogSearchControl(search: $search, title: "Search Folders", compactTitle: "Folders",
                             closeTitle: "Close Folder Search", element: .foldersSearch, windowWidth: nativeToolbar ? windowWidth : nil)
    }

    private func folderButton(_ node: ExploreFolderNode, title: String) -> some View {
        Button { navigation.openPage(.folderTimeline(node)) } label: {
            Label(title, systemImage: "folder").lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(MimichControlStyle(row: true)).help(node.id)
    }
}

struct ExploreFolderView: View {
    let node: ExploreFolderNode

    var body: some View {
        // Like an album's or a person's page: the folder's name, its path and its subfolders head the page and scroll
        // away with its photos, and the toolbar shows the name once they have.
        AssetGridContainer(source: .explore(.folder(node.id)), title: node.name, headerScrolls: true) {
            ExploreFolderHeader(node: node)
        }
        // The subfolders are what a folder without photos of its own holds, so its empty page only says so quietly.
        .environment(\.gridEmptyNote, node.children == nil ? nil : "No photos directly in this folder")
    }
}

private struct ExploreFolderHeader: View {
    @Environment(\.mimichTimelineColumns) private var timelineColumns
    @AppStorage(GridMetrics.thumbnailSizeKey) private var thumbnailSize = GridMetrics.defaultSize
    let node: ExploreFolderNode

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: node.name).font(.largeTitle.bold()).lineLimit(1)
                .help(node.name)
                .accessibilityAddTraits(.isHeader)
                .timelineTitle()
            Text(verbatim: node.id).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                .textSelection(.enabled)
            if let children = node.children {
                LazyVGrid(columns: timelineColumns?.items ?? MimichCoverGrid.columns(at: thumbnailSize), spacing: 8) {
                    ForEach(children) { ExploreSubfolderTile(node: $0) }
                }
                .padding(.top, 12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, MimichChromeMetrics.catalogSideInset).padding(.top, 16).padding(.bottom, 12)
    }
}

/// A subfolder, as Finder's icon view shows one: opening it shows its photos and its own subfolders.
private struct ExploreSubfolderTile: View {
    @Environment(PageNavigation.self) private var navigation
    let node: ExploreFolderNode

    var body: some View {
        Button { navigation.openPage(.folderTimeline(node)) } label: {
            VStack(spacing: 6) {
                Image(systemName: "folder.fill")
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 40))
                    .foregroundStyle(.tint)
                    .frame(height: 44)
                    .accessibilityHidden(true)
                Text(verbatim: node.name).font(.callout).lineLimit(2).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10).padding(.horizontal, 6)
            .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(MimichControlStyle(row: true, padding: .fitted))
        .help(node.id)
    }
}
