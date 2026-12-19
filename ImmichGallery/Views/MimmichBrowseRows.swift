import SwiftUI

extension EnvironmentValues {
    @Entry fileprivate var mimmichBrowseCardWidth: CGFloat?
}

struct MimmichBrowseRow<Cards: View>: View {
    @AppStorage(GridMetrics.thumbnailSizeKey) private var thumbnailSize = GridMetrics.defaultSize
    let title: LocalizedStringResource
    let symbol: String
    let open: () -> Void
    var showsCoverGrid = false
    var returnTarget: String?
    var measureViewport: ((CGRect) -> Void)?
    @ViewBuilder let cards: Cards

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                MimmichUITrace.action(.libraryRow, "open")
                open()
            } label: {
                HStack(spacing: 8) {
                    Label { Text(title) } icon: { Image(systemName: symbol).mimmichIcon(.compact) }
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                .font(.headline)
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .traceMimmichElement(.libraryRow)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, MimmichChromeMetrics.catalogSideInset)

            if showsCoverGrid {
                LazyVGrid(columns: MimmichCoverGrid.columns(at: thumbnailSize), spacing: MimmichCoverGrid.rowSpacing) { cards }
                    .padding(.horizontal, MimmichChromeMetrics.catalogSideInset)
            } else {
                MimmichBrowseRail(title: title, returnTarget: returnTarget, measureViewport: measureViewport) {
                    cards.padding(.bottom, 3)
                }
            }
        }
    }
}

private struct MimmichBrowseRail<Cards: View>: View {
    @Environment(\.mimmichTimelineColumns) private var timelineColumns
    @AppStorage(GridMetrics.thumbnailSizeKey) private var thumbnailSize = GridMetrics.defaultSize
    @State private var viewportWidth: CGFloat?
    let title: LocalizedStringResource
    var indicators: ScrollIndicatorVisibility = .automatic
    var returnTarget: String?
    var measureViewport: ((CGRect) -> Void)?
    @ViewBuilder let cards: Cards

    private var cardWidth: CGFloat {
        if let timelineColumns { return timelineColumns.tileSide }
        guard let viewportWidth else { return thumbnailSize }
        let layout = GridMetrics.ColumnZoom(viewportWidth: viewportWidth).layout(at: thumbnailSize)
        return min(layout.tileSide, thumbnailSize * 1.8)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: GridMetrics.tileSpacing) { cards }
                    .environment(\.mimmichBrowseCardWidth, cardWidth)
            }
            .contentMargins(.horizontal, GridMetrics.tileInset, for: .scrollContent)
            .scrollIndicators(indicators)
            .accessibilityLabel(Text(title))
            .onChange(of: returnTarget) { _, target in
                if let target { proxy.scrollTo(target, anchor: .center) }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                if frame.width > 0, viewportWidth != frame.width { viewportWidth = frame.width }
                measureViewport?(frame)
            }
        }
    }
}

enum MimmichCoverGrid {
    static let rowSpacing: CGFloat = 20

    static func columns(at thumbnailSize: Double) -> [GridItem] {
        // Let wrapped titles grow down without shifting neighboring covers.
        var column = GridMetrics.tileColumn(size: thumbnailSize)
        column.alignment = .top
        return [column]
    }
}

struct MimmichCatalogCover<Artwork: View>: View {
    let route: SidebarItem
    @ViewBuilder let artwork: Artwork

    var body: some View {
        let cornerRadius: CGFloat = 10
        Color.clear.aspectRatio(4 / 3.0, contentMode: .fit)
            .overlay { artwork }
            .clipShape(.rect(cornerRadius: cornerRadius))
            .mimmichCardSource(route, cornerRadius: cornerRadius)
    }
}

struct MimmichBrowseCard: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.displayScale) private var displayScale
    @Environment(\.mimmichBrowseCardWidth) private var alignedWidth
    var assetID: String?
    let title: String?
    var subtitle: String?
    var icon = "photo.on.rectangle"
    var circle = false
    var width = 144.0
    var thumbnailSurface: DisplayThumbnail.Surface?
    var cardRevealID: SidebarItem?
    private var visibleAssetID: String? {
        assetID.flatMap { session.services.hiddenAssetIDs.contains($0) ? nil : $0 }
    }

    var body: some View {
        let naturalWidth = circle ? 82 : width
        let cardWidth = alignedWidth ?? naturalWidth
        let scale = cardWidth / naturalWidth
        let size = circle ? CGSize(width: 64 * scale, height: 64 * scale) : CGSize(width: cardWidth, height: 90 * scale)
        let rendition = thumbnailSurface.map {
            DisplayThumbnail(size: .thumbnail, pixelWidth: size.width * displayScale,
                             pixelHeight: size.height * displayScale, surface: $0)
        }
        let thumbnail = RemoteThumbnail(pipeline: session.pipeline, assetID: visibleAssetID, placeholderSystemImage: icon,
                                        displayRendition: rendition)
            .frame(width: size.width, height: size.height)
        VStack(alignment: circle ? .center : .leading, spacing: 5) {
            if circle {
                thumbnail.clipShape(Circle())
            } else {
                thumbnail.clipShape(.rect(cornerRadius: 7))
                    .mimmichCardSource(cardRevealID, cornerRadius: 7)
            }
            if let title { Text(title).font(.callout.weight(.medium)).lineLimit(1) }
            if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
        }
        .frame(width: cardWidth, alignment: circle ? .center : .leading)
        .contentShape(Rectangle())
        .traceMimmichElement(.libraryCard)
    }
}

struct MimmichBrowsePreview: Identifiable {
    let id = UUID()
    let model: AssetGridModel
    let anchors: MimmichBrowseAnchors
}

@MainActor @Observable
final class MimmichBrowseAnchors {
    var frames: [String: CGRect] = [:]
    var viewport: CGRect = .null
    var target: String?
    var focusID: String?
    var movingID: String?

    var visibleFrames: [String: CGRect] {
        frames.filter { _, frame in !frame.isEmpty && viewport.contains(CGPoint(x: frame.midX, y: frame.midY)) }
    }

    func prepareReturn(_ id: String) async {
        guard visibleFrames[id] == nil else { return }
        target = id
        defer { target = nil }
        for _ in 0..<10 {
            guard visibleFrames[id] == nil, !Task.isCancelled else { return }
            try? await Task.sleep(for: .milliseconds(16))
        }
    }
}

struct MimmichBrowsePresentation: ViewModifier {
    @Environment(LibrarySession.self) private var session
    @Binding var preview: MimmichBrowsePreview?

    func body(content: Content) -> some View {
        ZStack {
            content
                .opacity(preview?.model.viewerID == nil ? 1 : 0)
                .allowsHitTesting(preview?.model.viewerID == nil)
            if let preview {
                AssetGridHost(model: preview.model, title: "", header: EmptyView(),
                              externalTileFrames: preview.anchors.visibleFrames,
                              prepareExternalReturn: preview.anchors.prepareReturn,
                              externalFlightDidChange: { preview.anchors.movingID = $0 },
                              previewClosed: {
                                  preview.anchors.movingID = nil
                                  self.preview = nil
                                  preview.anchors.focusID = preview.model.selection.first
                              })
                    .id(preview.id)
                    .allowsHitTesting(preview.model.viewerID != nil)
            }
        }
        .onChange(of: session.services.hiddenAssetIDs) { _, hidden in
            guard let preview else { return }
            if preview.model.sections.contains(where: { section in
                section.assets?.contains(where: { hidden.contains($0.id) }) == true
            }) { self.preview = nil }
        }
    }
}

struct MimmichAssetBrowseRow: View {
    @Environment(LibrarySession.self) private var session
    let source: GridSource
    let title: LocalizedStringResource
    let symbol: String
    let open: () -> Void
    let showPreview: (MimmichBrowsePreview) -> Void
    @State private var items: [AssetItem] = []
    @State private var anchors = MimmichBrowseAnchors()
    @FocusState private var focusedID: String?

    var body: some View {
        MimmichBrowseRow(title: title, symbol: symbol, open: open, returnTarget: anchors.target, measureViewport: { anchors.viewport = $0 }) {
            ForEach(items.filter { !session.services.hiddenAssetIDs.contains($0.id) }) { asset in
                Button {
                    let visible = items.filter { !session.services.hiddenAssetIDs.contains($0.id) }
                    let model = AssetGridModel(source: source, session: session, preview: visible)
                    model.open(asset.id)
                    anchors.focusID = nil
                    showPreview(MimmichBrowsePreview(model: model, anchors: anchors))
                } label: {
                    MimmichBrowseCard(assetID: asset.id, title: nil, icon: asset.isVideo ? "play.rectangle" : "photo")
                        .opacity(anchors.movingID == asset.id ? 0 : 1)
                }
                .buttonStyle(.plain)
                .id(asset.id)
                .focused($focusedID, equals: asset.id)
                .accessibilityLabel(asset.date.map(ImmichDate.long) ?? String(localized: "Asset"))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { anchors.frames[asset.id] = $0 }
                .onDisappear { anchors.frames[asset.id] = nil }
            }
        }
        .task(id: session.macGridRevision) { await load() }
        .onChange(of: anchors.focusID) { _, id in if let id { focusedID = id } }
    }

    private func load() async {
        do {
            let client = session.client
            let limit = 12
            let result: [AssetItem]
            if source == .recentlyTaken {
                result = try await loadRecentCameraPreview(limit: limit)
            } else if source == .trash, let query = source.timelineQuery {
                result = try await loadTrashPreview(query, limit: limit)
            } else if source == .recentlyAdded, let query = source.timelineQuery {
                let buckets = try await client.timeBuckets(query)
                if let first = buckets.first {
                    let columns = try await client.timeBucket(first.timeBucket, query)
                    result = Array(AssetItem.from(columns).prefix(limit))
                } else {
                    result = []
                }
            } else {
                let page = try await client.metadataSearch(
                    visibility: source == .archive ? "archive" : source == .favorites ? nil : "timeline",
                    isFavorite: source == .favorites ? true : nil,
                    page: .init(page: 1), size: limit)
                result = page.items.filter { $0.visibility != "locked" }.map(AssetItem.init)
            }
            guard !Task.isCancelled else { return }
            items = result.filter { !session.services.hiddenAssetIDs.contains($0.id) }
            let visible = Set(items.map(\.id))
            anchors.frames = anchors.frames.filter { visible.contains($0.key) }
        } catch {
            if !Task.isCancelled { session.handle(error) }
        }
    }

    private func loadRecentCameraPreview(limit: Int) async throws -> [AssetItem] {
        var preview: [AssetItem] = []
        var page: ImmichClient.SearchPage? = .init(page: 1)
        let version = session.version
        while let current = page, preview.count < limit {
            let result = try await session.client.searchRecentCameraAssets(page: current, serverVersion: version)
            let hidden = session.services.hiddenAssetIDs
            let visible = result.items.lazy.filter { !hidden.contains($0.id) }
            preview.append(contentsOf: visible.prefix(limit - preview.count).map(AssetItem.init))
            page = result.followingPage
        }
        return preview
    }

    private func loadTrashPreview(_ query: TimelineQuery, limit: Int) async throws -> [AssetItem] {
        let client = session.client
        let buckets = try await client.timeBuckets(query)
        var preview: [AssetItem] = []
        for bucket in buckets {
            try Task.checkCancellation()
            let columns = try await client.timeBucket(bucket.timeBucket, query)
            let hidden = session.services.hiddenAssetIDs
            let items = AssetItem.from(columns).lazy.filter { $0.isTrashed && !hidden.contains($0.id) }
            preview.append(contentsOf: items.prefix(limit - preview.count))
            if preview.count == limit { break }
        }
        return preview
    }
}

struct MimmichPeopleBrowseRow: View {
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation
    @State private var people: [Person] = []
    var choose: ((Person) -> Void)?

    var body: some View {
        MimmichBrowseRow(title: "People", symbol: "person.2", open: { navigation.select(.people) }) {
            ForEach(people) { person in
                Button {
                    if let choose { choose(person) }
                    else { navigation.openCard(.personTimeline(person)) }
                } label: {
                    MimmichPersonCard(pipeline: session.pipeline, person: person)
                }
                .buttonStyle(.plain)
            }
        }
        .task {
            guard session.features.facialRecognition else { return }
            if let response = try? await session.client.people(page: 1, size: 14), !Task.isCancelled {
                people = response.people.filter { !$0.isHidden }
            }
        }
    }
}

private struct MimmichPersonCard: View {
    @Environment(\.mimmichBrowseCardWidth) private var alignedWidth
    let pipeline: ImagePipeline
    let person: Person
    @State private var picture: CGImage?

    var body: some View {
        let cardWidth = alignedWidth ?? 82
        let diameter = cardWidth * (64.0 / 82)
        VStack(spacing: 5) {
            Group {
                if let picture {
                    Image(decorative: picture, scale: 1).resizable().scaledToFill()
                } else {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: diameter * (58.0 / 64)))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: diameter, height: diameter)
            .clipShape(Circle())
            .accessibilityHidden(true)
            Text(person.name.isEmpty ? String(localized: "Unnamed") : person.name)
                .font(.callout.weight(.medium)).lineLimit(1)
        }
        .frame(width: cardWidth)
        .task(id: person.id) {
            picture = await pipeline.personThumbnail(person.id)
        }
    }
}

struct MimmichMemoriesRow: View {
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation
    @Environment(\.openWindow) private var openWindow
    var showHeading = true
    @State private var memories: [ExploreMemory] = []

    var body: some View {
        Group {
            if !memories.isEmpty {
                if showHeading {
                    MimmichBrowseRow(title: "Memories", symbol: "sparkles.rectangle.stack",
                                     open: { navigation.select(.explore(.memories)) }) { cards }
                } else {
                    MimmichBrowseRail(title: "Memories", indicators: .hidden) { cards }
                        .padding(.vertical, 8)
                }
            } else if showHeading {
                MimmichBrowseRow(title: "Memories", symbol: "sparkles.rectangle.stack",
                                 open: { navigation.select(.explore(.memories)) }) { EmptyView() }
            }
        }
        .task {
            guard let preferences = try? await session.client.explorePreferences(), preferences.memories?.enabled == true,
                  let response = try? await session.client.exploreMemories(page: 1), !Task.isCancelled else { return }
            memories = Array(response.compactMap { memory in
                var visible = memory
                visible.assets.removeAll { $0.visibility == "locked" || session.services.hiddenAssetIDs.contains($0.id) }
                return visible.assets.isEmpty ? nil : visible
            }.sorted { $0.data.year > $1.data.year }.prefix(12))
        }
    }

    private var cards: some View {
        ForEach(memories) { memory in
            Button { openWindow(id: "explore-memory", value: memory.id) } label: {
                let month = memory.assets.first.flatMap { ImmichDate.parse($0.localDateTime) }
                    .map { $0.formatted(.dateTime.month(.abbreviated).year()) } ?? String(memory.data.year)
                let years = max(0, Calendar.current.component(.year, from: Date()) - memory.data.year)
                let age = years == 1 ? String(localized: "1 year ago") : String(localized: "\(years) years ago")
                MimmichBrowseCard(assetID: memory.assets.first?.id,
                                  title: memory.data.personName ?? String(localized: "On This Day"),
                                  subtitle: "\(age) · \(month) · \(memory.assets.count) photos", width: 200)
            }
            .buttonStyle(.plain)
        }
    }
}
