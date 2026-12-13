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
    let page: ExplorePage
    var body: some View {
        if page == .map { ExploreMapView() }
        else if page == .places { ExplorePlacesView() }
        else { detail.navigationTitle(String(localized: page.title)) }
    }

    private var detail: some View {
        Group {
            switch page {
            case .map, .places: EmptyView()
            case .memories: ExploreMemoriesView()
            case .tags: ExploreTagsView()
            case .folders: ExploreFoldersView()
            case .locked: ExploreLockedView()
            }
        }
    }
}

enum PlaceCard: Hashable {
    case city(id: String, name: String)
    case country(PlacesGroup.Header)
}

struct ExplorePlaceTimeline: View {
    let city: String

    var body: some View {
        AssetGridContainer(source: .explore(.city(city)), title: Text(verbatim: city))
    }
}

struct ExplorePlacesView: View {
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mimmichPrimaryChromeHeight) private var primaryChromeHeight
    @Environment(\.mimmichTimelineChromeTop) private var chromeTop
    @State private var cities: [AssetResponse] = []
    @State private var error: String?
    @FocusState private var focusedCard: SidebarItem?
    @AppStorage(GridMetrics.thumbnailSizeKey) private var thumbnailSize = GridMetrics.defaultSize
    @AppStorage("places.groupBy") private var groupBy = PlacesGroupBy.none

    private let route = SidebarItem.explore(.places)
    private var countries: [PlacesGroup] { PlacesArrangement(groupBy: .country).groups(cities) }
    private var catalogTop: CGFloat { (chromeTop ?? 0) + primaryChromeHeight }

    var body: some View {
        MimmichCardReveal(destination: navigation.card(for: route), cover: cover, onReturn: { focusedCard = $0 }) { _ in
            placesGrid {
                if groupBy == .country {
                    ForEach(countries) { group in
                        if let country = group.header { countryCard(group, country: country) }
                    }
                } else { cityCards(cities) }
            }
            .id(groupBy)
            .transition(.blurReplace)
            .modifier(MimmichNavigationInset(slidesContent: true, fadesControls: false) { groupingControl })
            .safeAreaPadding(.top, catalogTop)
            .overlay {
                if let error { ContentUnavailableView("Places Unavailable", systemImage: "globe", description: Text(error)) }
            }
        } detail: { card in
            switch card {
            case .placeCard(.city(_, let city)): ExplorePlaceTimeline(city: city)
            case .placeCard(.country(let country)): countryDetail(card: card, country: country)
            default: EmptyView()
            }
        }
        .task {
            do { cities = try await session.client.exploreCities().filter { $0.visibility != "locked" } }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private var groupingControl: some View {
        HStack(spacing: 2) {
            ForEach(PlacesGroupBy.allCases) { mode in
                Button {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { groupBy = mode }
                } label: {
                    Text(mode.title).font(.callout)
                        .padding(.horizontal, MimmichChromeMetrics.pillLabelInset)
                        .frame(height: MimmichChromeMetrics.compactControlHeight)
                        .background { if groupBy == mode { Capsule().fill(.primary.opacity(0.12)) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(groupBy == mode ? .isSelected : [])
            }
        }
        .padding(.horizontal, MimmichChromeMetrics.pillClusterInset)
        .frame(height: MimmichChromeMetrics.compactPillHeight)
        .fixedSize()
        .mimmichSecondaryCapsule(inPageToolbar: chromeTop != nil, selection: groupBy)
        .traceMimmichFrame("placesGrouping", duringPush: true)
        .frame(maxWidth: .infinity)
        .frame(height: MimmichChromeMetrics.secondaryRowHeight)
    }

    private func placesGrid<Cards: View>(country: String? = nil, @ViewBuilder cards: () -> Cards) -> some View {
        ScrollView {
            if let country {
                Text(country).font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
            }
            LazyVGrid(columns: MimmichCoverGrid.columns(at: thumbnailSize), spacing: MimmichCoverGrid.rowSpacing, content: cards)
                .padding(MimmichChromeMetrics.catalogSideInset)
        }
    }

    private func cityCards(_ places: [AssetResponse], in parent: SidebarItem? = nil) -> some View {
        ForEach(places) { asset in
            if let city = asset.exifInfo?.city {
                let card = SidebarItem.placeCard(.city(id: asset.id, name: city))
                ExplorePlaceCell(asset: asset, city: city, card: card, showsCountry: parent == nil) {
                    navigation.openCard(card, inside: parent)
                }
                .focused($focusedCard, equals: card)
            }
        }
    }

    private func countryCard(_ group: PlacesGroup, country: PlacesGroup.Header) -> some View {
        let card = SidebarItem.placeCard(.country(country))
        return Button { navigation.openCard(card) } label: {
            ExploreCountryCard(title: Self.title(country), places: group.places, card: card)
        }
        .buttonStyle(.plain)
        .focused($focusedCard, equals: card)
    }

    private func countryDetail(card: SidebarItem, country: PlacesGroup.Header) -> some View {
        let places = countries.first { $0.header == country }?.places ?? []
        return MimmichCardReveal(destination: navigation.card(for: route, inside: card), cover: cover, onReturn: { focusedCard = $0 }) { _ in
            placesGrid(country: Self.title(country)) { cityCards(places, in: card) }
                .mimmichSlidingPageContent()
                .safeAreaPadding(.top, catalogTop)
        } detail: { city in
            if case .placeCard(.city(_, let name)) = city { ExplorePlaceTimeline(city: name) }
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

    private static func title(_ header: PlacesGroup.Header) -> String {
        switch header {
        case .country(let country): country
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
            .clipShape(.rect(cornerRadius: 10))
            .mimmichCardSource(card, cornerRadius: 10)
            Text(title).font(.headline).lineLimit(1)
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
                    .aspectRatio(1, contentMode: .fit).clipShape(.rect(cornerRadius: 10))
                    .mimmichCardSource(card, cornerRadius: 10)
                Text(city).font(.headline)
                if showsCountry { Text(asset.exifInfo?.country ?? "").foregroundStyle(.secondary) }
            }
        }
        .buttonStyle(.plain)
        .contextMenu { CrosslinkMenuItems(item: .place(.init(city: city, country: asset.exifInfo?.country))) } // Crosslink
    }
}

struct ExploreFoldersView: View {
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation
    @State private var roots: [ExploreFolderNode] = []
    @State private var error: String?
    var body: some View {
        List(roots, children: \.children) { node in
            Button { navigation.openPage(.folderTimeline(node)) } label: {
                Label(node.name, systemImage: "folder")
            }
            .buttonStyle(.plain).help(node.id)
        }
        .overlay { if let error { ContentUnavailableView("Folders Unavailable", systemImage: "folder", description: Text(error)) } }
        .task {
            do { roots = ExploreFolderNode.tree(try await session.client.explorePaths()) }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct ExploreFolderView: View {
    @AppStorage(GridMetrics.thumbnailSizeKey) private var thumbnailSize = GridMetrics.defaultSize
    let node: ExploreFolderNode

    var body: some View {
        // Like an album's or a person's page: the folder's name, its path and its subfolders head the page and scroll
        // away with its photos, and the toolbar shows the name once they have.
        AssetGridContainer(source: .explore(.folder(node.id)), title: Text(verbatim: node.name), headerScrolls: true) {
            header
        }
        // The subfolders are what a folder without photos of its own holds, so its empty page only says so quietly.
        .environment(\.gridEmptyNote, node.children == nil ? nil : "No photos directly in this folder")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: node.name).font(.largeTitle.bold()).lineLimit(1)
                .help(node.name)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: node.id).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                .textSelection(.enabled)
            if let children = node.children {
                LazyVGrid(columns: MimmichCoverGrid.columns(at: thumbnailSize), spacing: 8) {
                    ForEach(children) { ExploreSubfolderTile(node: $0) }
                }
                .padding(.top, 12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, MimmichChromeMetrics.catalogSideInset).padding(.top, 16).padding(.bottom, 12)
    }
}

/// A subfolder, as Finder's icon view shows one: opening it shows its photos and its own subfolders.
private struct ExploreSubfolderTile: View {
    @Environment(PageNavigation.self) private var navigation
    let node: ExploreFolderNode
    @State private var hovering = false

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
            .background(.quaternary.opacity(hovering ? 1 : 0), in: .rect(cornerRadius: 8))
            .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(node.id)
    }
}
