import SwiftUI

extension EnvironmentValues {
    @Entry var mimichBrowseCardWidth: CGFloat?
    @Entry var browsePreview: Binding<MimichBrowsePreview?>?
}

struct MimichBrowseRow<Cards: View>: View {
    @AppStorage(GridMetrics.thumbnailSizeKey) private var thumbnailSize = GridMetrics.defaultSize
    let title: LocalizedStringResource
    let symbol: String
    let open: () -> Void
    var showsCoverGrid = false
    var ids: [String] = []
    var returnTarget: String?
    var measureViewport: ((CGRect) -> Void)?
    @ViewBuilder let cards: Cards

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                MimichUITrace.action(.libraryRow, "open")
                open()
            } label: {
                HStack(spacing: 8) {
                    Label { Text(title) } icon: { Image(systemName: symbol).mimichIcon(.compact) }
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                .font(.headline)
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(MimichControlStyle(row: true, padding: .sides))
            .traceMimichElement(.libraryRow)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, MimichChromeMetrics.catalogSideInset)

            if showsCoverGrid {
                LazyVGrid(columns: MimichCoverGrid.columns(at: thumbnailSize), spacing: MimichCoverGrid.rowSpacing) { cards }
                    .scrollTargetLayout()
                    .padding(.horizontal, MimichChromeMetrics.catalogSideInset)
            } else {
                MimichBrowseRail(title: title, ids: ids, returnTarget: returnTarget, measureViewport: measureViewport) {
                    cards.padding(.bottom, 3)
                }
            }
        }
    }
}

private extension GeometryProxy {
    // The memories row stays mounted far above a lazy timeline. Offscreen positions can't
    // serve as a viewer transition source and can change repeatedly as months load.
    var browseFrame: CGRect {
        if let viewport = bounds(of: .scrollView(axis: .vertical)),
           viewport.minY >= size.height || viewport.maxY <= 0 { return .null }
        return frame(in: .global)
    }
}

private struct MimichBrowseRail<Cards: View>: View {
    @Environment(\.browseRowPosition) private var rowPosition
    @State private var localPosition = BrowsePosition()
    @Environment(\.mimichTimelineColumns) private var timelineColumns
    @AppStorage(GridMetrics.thumbnailSizeKey) private var thumbnailSize = GridMetrics.defaultSize
    @State private var viewportWidth: CGFloat?
    let title: LocalizedStringResource
    var ids: [String] = []
    var indicators: ScrollIndicatorVisibility = .automatic
    var returnTarget: String?
    var measureViewport: ((CGRect) -> Void)?
    var onBackgroundTap: (() -> Void)?
    @ViewBuilder let cards: Cards

    private var cardWidth: CGFloat {
        if let timelineColumns { return timelineColumns.tileSide }
        guard let viewportWidth else { return thumbnailSize }
        let layout = GridMetrics.ColumnZoom(viewportWidth: viewportWidth, spacing: MimichCoverGrid.spacing).layout(at: thumbnailSize)
        return min(layout.tileSide, thumbnailSize * 1.8)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: timelineColumns?.spacing ?? MimichCoverGrid.spacing) { cards }
                    .scrollTargetLayout()
                    .environment(\.mimichBrowseCardWidth, cardWidth)
                    .background {
                        // The horizontal scroll view intercepts taps before they reach the grid's background.
                        if let onBackgroundTap {
                            Color.clear.contentShape(Rectangle()).onTapGesture(perform: onBackgroundTap)
                        }
                    }
            }
            .contentMargins(.horizontal, GridMetrics.tileInset, for: .scrollContent)
            .suppressHoverWhileScrolling()
            .rememberPosition(rowPosition ?? localPosition, ids: ids, axis: .horizontal, leadingMargin: GridMetrics.tileInset)
            .scrollIndicators(indicators)
            .accessibilityLabel(Text(title))
            .onChange(of: returnTarget) { _, target in
                if let target { proxy.scrollTo(target, anchor: .center) }
            }
            .onGeometryChange(for: CGRect.self) { $0.browseFrame } action: { frame in
                if frame.width > 0, viewportWidth != frame.width { viewportWidth = frame.width }
                measureViewport?(frame)
            }
        }
    }
}

enum MimichCoverGrid {
    static let spacing: CGFloat = 4
    static let rowSpacing: CGFloat = 20

    struct Loading: View {
        var people = false
        @AppStorage(GridMetrics.thumbnailSizeKey) private var size = GridMetrics.defaultSize

        var body: some View {
            GeometryReader { geometry in
                let count = GridMetrics.ColumnZoom(viewportWidth: geometry.size.width, spacing: MimichCoverGrid.spacing)
                    .columns(at: size)
                LazyVGrid(columns: MimichCoverGrid.columns(at: size), spacing: MimichCoverGrid.rowSpacing) {
                    ForEach(0..<(count * 3), id: \.self) { _ in
                        TimelineTilePlaceholder()
                            .aspectRatio(people ? 1 : 4.0 / 3, contentMode: .fit)
                            .clipShape(.rect(cornerRadius: people ? 1000 : 10))
                            .padding(.bottom, 22)
                    }
                }.padding(.horizontal, GridMetrics.tileInset)
            }
            .mask(LinearGradient(colors: [.black, .black.opacity(0.65), .clear], startPoint: .top, endPoint: .bottom))
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Loading…")
        }
    }

    static func columns(at thumbnailSize: Double) -> [GridItem] {
        // Let wrapped titles grow down without shifting neighboring covers.
        var column = GridMetrics.tileColumn(size: thumbnailSize, spacing: spacing)
        column.alignment = .top
        return [column]
    }
}

struct MimichCatalogCover<Artwork: View>: View {
    let route: SidebarItem
    @ViewBuilder let artwork: Artwork

    var body: some View {
        let cornerRadius: CGFloat = 10
        Color.clear.aspectRatio(4 / 3.0, contentMode: .fit)
            .overlay { artwork }
            .mimichHoverCover(in: .rect(cornerRadius: cornerRadius))
            .mimichCardSource(route, cornerRadius: cornerRadius)
    }
}

struct MimichBrowseCard: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.displayScale) private var displayScale
    @Environment(\.mimichBrowseCardWidth) private var alignedWidth
    var assetID: String?
    let title: String?
    var subtitle: String?
    var icon = "photo.on.rectangle"
    var circle = false
    var thumbnailSurface: DisplayThumbnail.Surface?
    var cardRevealID: SidebarItem?
    private var visibleAssetID: String? {
        assetID.flatMap { session.services.hiddenAssetIDs.contains($0) ? nil : $0 }
    }

    var body: some View {
        let cardWidth = alignedWidth ?? (circle ? 82 : 144)
        let diameter = cardWidth * (64.0 / 82)
        let size = circle ? CGSize(width: diameter, height: diameter) : CGSize(width: cardWidth, height: cardWidth * (90.0 / 144))
        let rendition = thumbnailSurface.map {
            DisplayThumbnail(size: .thumbnail, pixelWidth: size.width * displayScale,
                             pixelHeight: size.height * displayScale, surface: $0)
        }
        let thumbnail = RemoteThumbnail(pipeline: session.pipeline, assetID: visibleAssetID, placeholderSystemImage: icon,
                                        displayRendition: rendition)
            .frame(width: size.width, height: size.height)
            .mimichMediaZoom()
        VStack(alignment: circle ? .center : .leading, spacing: 5) {
            if circle {
                thumbnail.clipShape(Circle())
            } else {
                thumbnail.clipShape(.rect(cornerRadius: 7))
                    .mimichCardSource(cardRevealID, cornerRadius: 7)
            }
            if let title { Text(title).font(.callout.weight(.medium)).lineLimit(1) }
            if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
        }
        .frame(width: cardWidth, alignment: circle ? .center : .leading)
        .contentShape(Rectangle())
        .mimichMediaTarget(enabled: visibleAssetID != nil)
        .traceMimichElement(.libraryCard)
    }
}

@MainActor
struct MimichBrowsePreview: Identifiable {
    let id = UUID()
    let model: AssetGridModel
    let anchors: MimichBrowseAnchors

    static func memory(_ memory: ExploreMemory, duration: Int, session: LibrarySession, anchors: MimichBrowseAnchors,
                       cards: Binding<[ExploreMemory]>, savedOnly: Bool = false) -> Self? {
        guard let model = AssetGridModel(memory: memory, duration: duration, session: session, changed: { updated in
            guard let index = cards.wrappedValue.firstIndex(where: { $0.id == updated.id }) else { return }
            if updated.assets.isEmpty || (savedOnly && updated.isSaved == false) {
                cards.wrappedValue.remove(at: index)
            } else {
                cards.wrappedValue[index] = updated
            }
        }) else { return nil }
        anchors.focusID = nil
        return Self(model: model, anchors: anchors)
    }

    // Every slide returns to the same cover, even after stepping away from the first photo.
    func sourceID(for assetID: String) -> String { model.memoryPlayback?.memory.id ?? assetID }

    var tileFrames: [String: CGRect] {
        guard model.memoryPlayback != nil else { return anchors.visibleFrames }
        guard let id = model.viewerID, let frame = anchors.visibleFrames[sourceID(for: id)] else { return [:] }
        return [id: frame]
    }
}

@MainActor @Observable
final class MimichBrowseAnchors {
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

struct MimichBrowsePresentation: ViewModifier {
    @Environment(LibrarySession.self) private var session
    @Binding var preview: MimichBrowsePreview?
    @State private var pull = ViewerPull()

    func body(content: Content) -> some View {
        ZStack {
            content
                .environment(\.browsePreview, $preview)
                .opacity(pull.sourceOpacity(covered: preview?.model.viewerID != nil))
                .allowsHitTesting(preview?.model.viewerID == nil)
                .disabled(preview?.model.viewerID != nil)
                .accessibilityHidden(preview?.model.viewerID != nil)
            if let preview {
                AssetGridHost(model: preview.model, title: "", header: EmptyView(),
                              externalTileFrames: preview.tileFrames, externalPull: $pull,
                              prepareExternalReturn: { await preview.anchors.prepareReturn(preview.sourceID(for: $0)) },
                              externalFlightDidChange: { preview.anchors.movingID = $0.map(preview.sourceID) },
                              previewClosed: {
                                  guard self.preview?.id == preview.id else { return }
                                  preview.anchors.movingID = nil
                                  self.preview = nil
                                  preview.anchors.focusID = preview.model.selection.first.map(preview.sourceID)
                              })
                    .id(preview.id)
                    .allowsHitTesting(preview.model.viewerID != nil)
                    .task(id: preview.id) {
                        guard session.services.catalog == nil, let memory = preview.model.memoryPlayback?.memory else { return }
                        do { try await session.client.exploreSeenMemory(memory.id) }
                        catch {
                            if !Task.isCancelled { session.handle(error); preview.model.lastError = error.localizedDescription }
                        }
                    }
            }
        }
        .onChange(of: session.services.hiddenAssetIDs) { _, hidden in
            guard let preview else { return }
            if preview.model.memoryPlayback != nil {
                preview.model.removeMemoryItems(hidden)
                return
            }
            if preview.model.sections.contains(where: { section in
                section.assets?.contains(where: { hidden.contains($0.id) }) == true
            }) { self.preview = nil }
        }
    }
}

struct MimichAssetBrowseRow: View {
    @Environment(LibrarySession.self) private var session
    let source: GridSource
    let title: LocalizedStringResource
    let symbol: String
    let open: () -> Void
    let showPreview: (MimichBrowsePreview) -> Void
    @State private var items: [AssetItem] = []
    @State private var loading = true
    @State private var anchors = MimichBrowseAnchors()
    @FocusState private var focusedID: String?

    var body: some View {
        let visible = items.filter { !session.services.hiddenAssetIDs.contains($0.id) }
        MimichBrowseRow(title: title, symbol: symbol, open: open, ids: visible.map(\.id), returnTarget: anchors.target, measureViewport: { anchors.viewport = $0 }) {
            ForEach(visible) { asset in
                Button {
                    let model = AssetGridModel(source: source, session: session, preview: visible)
                    model.open(asset.id)
                    anchors.focusID = nil
                    showPreview(MimichBrowsePreview(model: model, anchors: anchors))
                } label: {
                    MimichBrowseCard(assetID: asset.id, title: nil, icon: asset.isVideo ? "play.rectangle" : "photo")
                        .opacity(anchors.movingID == asset.id ? 0 : 1)
                }
                .buttonStyle(.plain)
                .browseItem(asset.id)
                .focused($focusedID, equals: asset.id)
                .accessibilityLabel(asset.date.map(ImmichDate.long) ?? String(localized: "Asset"))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { anchors.frames[asset.id] = $0 }
                .onDisappear { anchors.frames[asset.id] = nil }
            }
        }
        .reserveBrowseHeight(loading: loading)
        .task(id: [session.macGridRevision, session.services.libraryIndex?.background.publication ?? 0]) {
            await load()
            if !Task.isCancelled { loading = false }
        }
        .onChange(of: anchors.focusID) { _, id in if let id { focusedID = id } }
    }

    private func load() async {
        do {
            let client = session.client
            let limit = 12
            if let browser = session.services.catalog?.launch.browser {
                items = try await browser.preview(source, limit: limit)
                return
            }
            if let card = LibraryCard(source: source), let library = session.services.libraryIndex,
               let local = await library.preview(card, limit: limit, hidden: session.services.hiddenAssetIDs) {
                guard !Task.isCancelled else { return }
                items = local
                loading = false
                let ids = Set(local.map(\.id))
                anchors.frames = anchors.frames.filter { ids.contains($0.key) }
                LibraryIndexLog.event("collections preview=\(card.rawValue) source=local count=\(local.count)")
                // The live Favorites and Date Added queries may include items outside the owned catalog.
                if session.services.deferringCatalogRefresh { return }
                if card != .favorites, card != .recentlyAdded, library.background.accepted.contains(card) { return }
            }
            try Task.checkCancellation()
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
            guard !Task.isCancelled else { return }
            switch error {
            case ImmichError.unauthorized, ImmichError.http(403, _), ImmichError.http(404, _):
                items = []
                anchors.frames.removeAll()
            default: break
            }
            session.handle(error)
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

struct MimichPeopleBrowseRow: View {
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation
    @State private var people: [Person] = []
    @State private var loading = true
    var choose: ((Person) -> Void)?

    var body: some View {
        MimichBrowseRow(title: "People", symbol: "person.2", open: { navigation.select(.people) }, ids: people.map(\.id)) {
            ForEach(people) { person in
                Button {
                    if let choose { choose(person) }
                    else { navigation.openCard(.personTimeline(person)) }
                } label: {
                    MimichPersonCard(pipeline: session.pipeline, person: person)
                }
                .buttonStyle(.plain)
                .browseItem(person.id)
            }
        }
        .reserveBrowseHeight(loading: loading)
        .task(id: session.services.libraryIndex?.background.publication) {
            defer { if !Task.isCancelled { loading = false } }
            guard session.features.facialRecognition else { return }
            if let browser = session.services.catalog?.launch.browser {
                people = Array((await browser.people()).prefix(14))
                return
            }
            if let library = session.services.libraryIndex, let local = await library.read([Person].self, .people) {
                people = Array(local.filter { !$0.isHidden }.prefix(14))
                loading = false
                if session.services.deferringCatalogRefresh || library.background.accepted.contains(.people) { return }
            }
            if let response = try? await session.client.people(page: 1, size: 14), !Task.isCancelled {
                people = response.people.filter { !$0.isHidden }
            }
        }
    }
}

private struct MimichPersonCard: View {
    @Environment(\.mimichBrowseCardWidth) private var alignedWidth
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
            .mimichHoverCover(in: Circle())
            .accessibilityHidden(true)
            Text(person.name.isEmpty ? String(localized: "Unnamed") : person.name)
                .font(.callout.weight(.medium)).lineLimit(1)
        }
        .frame(width: cardWidth)
        .contentShape(Rectangle())
        .mimichMediaTarget()
        .task(id: person.id) {
            picture = await pipeline.personThumbnail(person.id)
        }
    }
}

struct MimichMemoryCard: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.mimichBrowseCardWidth) private var rowWidth
    let memory: ExploreMemory
    let anchors: MimichBrowseAnchors
    var isTimeline = false
    var isSelected = false

    private var heading: String {
        if memory.type == "birthday" { return memory.title }
        guard !isTimeline, let timestamp = memory.memoryAt ?? memory.assets.first?.localDateTime,
              let date = ImmichDate.parse(String(timestamp.prefix(10))) else { return String(localized: "On This Day") }
        return date.formatted(Date.FormatStyle(timeZone: .gmt).month(.abbreviated).day().year())
    }

    var body: some View {
        let cover = memory.assets.first { !session.services.hiddenAssetIDs.contains($0.id) }
        let photos = String(localized: "\(memory.assets.count) photos")
        VStack(alignment: .leading, spacing: 5) {
            RemoteThumbnail(pipeline: session.pipeline, assetID: cover?.id, size: rowWidth == nil ? .preview : .thumbnail,
                            placeholderSystemImage: "photo.on.rectangle")
                .aspectRatio(16.0 / 9, contentMode: .fit)
                .mimichHoverCover(in: .rect(cornerRadius: 7), selected: isSelected)
                .contentShape(.rect(cornerRadius: 7))
                .timelineSelection(isSelected, corner: 7)
                .opacity(anchors.movingID == memory.id ? 0 : 1)
                .onGeometryChange(for: CGRect.self) { $0.browseFrame } action: { anchors.frames[memory.id] = $0 }
                .onDisappear { anchors.frames[memory.id] = nil }
            Group {
                Text(heading).font(.callout.weight(.medium))
                Text(verbatim: "\(memory.yearsAgo) · \(photos)").font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .allowsHitTesting(false)
        }
        .frame(width: rowWidth, alignment: .leading)
        .mimichMediaTarget(enabled: anchors.movingID == nil)
        .traceMimichElement(.libraryCard)
    }
}

struct MimichMemoriesRow: View {
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation
    @Environment(\.browsePreview) private var browsePreview
    @Environment(\.mimichBackdropRoute) private var backdropRoute
    @Environment(\.mimichTimelineColumns) private var timelineColumns
    var timeline: AssetGridModel?
    var topInset: CGFloat = 0
    @State private var libraryMemories: [ExploreMemory] = []
    @State private var day = MemoryScope.calendarDay()
    @State private var nextPage: Int?
    @State private var loading = true
    @State private var duration = 5
    @State private var anchors = MimichBrowseAnchors()
    @FocusState private var focusedID: String?

    private var memories: [ExploreMemory] {
        guard let timeline else { return libraryMemories }
        guard let row = timeline.timelineMemories, row.day == day else { return [] }
        return row.cards
    }

    private struct Request: Equatable {
        let day: String
        let enabled: Bool?
        let publication: Int?
    }

    private var selectedCoverID: String? {
        guard let timeline, let id = timeline.selectedMemoryID,
              timeline.viewerID == nil, browsePreview?.wrappedValue == nil else { return nil }
        return memories.first { $0.id == id }?.assets.first?.id
    }

    var body: some View {
        Group {
            if timeline == nil {
                MimichBrowseRow(title: "Memories", symbol: "sparkles.rectangle.stack",
                                 open: { navigation.select(.explore(.memories)) }, ids: memories.map(\.id), returnTarget: anchors.target,
                                 measureViewport: { anchors.viewport = $0 }) {
                    cards
                    if let nextPage {
                        Button("Load More") { Task { await load(page: nextPage) } }.disabled(loading)
                    }
                }
            } else if !memories.isEmpty {
                MimichBrowseRail(title: "Memories", indicators: .hidden, returnTarget: anchors.target,
                                  measureViewport: { anchors.viewport = $0 }, onBackgroundTap: clearSelection) { cards }
                    // Let cards scroll under the date rail while the grid below keeps its inset.
                    .padding(.trailing, -(timelineColumns?.reservedWidth ?? 0))
                    .mimichBackdropSelection(selectedCoverID, in: backdropRoute)
                    .padding(.vertical, MimichChromeMetrics.dateRowInset)
                    .padding(.top, topInset)
                    .transition(.opacity)
            }
        }
        .reserveBrowseHeight(loading: loading)
        .task(id: Request(day: day, enabled: timeline == nil ? nil : session.preferences?.memories?.enabled,
                          publication: session.services.libraryIndex?.background.publication)) {
            if let timeline {
                if let cached = timeline.timelineMemories, cached.day != day { timeline.timelineMemories = nil }
                if session.preferences?.memories?.enabled == false {
                    timeline.timelineMemories = nil
                    return
                }
            }
            await load(page: 1)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            let today = MemoryScope.calendarDay()
            guard let timeline, day != today else { return }
            timeline.timelineMemories = nil
            day = today
        }
        .onChange(of: anchors.focusID) { _, id in if let id { focusedID = id } }
    }

    private func load(page: Int) async {
        guard page == 1 || (page == nextPage && !loading) else { return }
        let requestedDay = day
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        if page == 1 {
            if session.services.explorePreferences?.memories?.enabled == true,
               let library = session.services.catalogReader {
                let cached = await library.memoryPreviews(saved: false, hidden: session.services.hiddenAssetIDs,
                                                          limit: MemoryScope.pageSize, day: timeline == nil ? nil : day)
                guard !Task.isCancelled, day == requestedDay else { return }
                if !cached.isEmpty {
                    duration = session.services.explorePreferences?.memories?.duration ?? 5
                    if let timeline {
                        let cards = cached.filter { $0.isAnniversary(on: day) }.sorted { $0.data.year > $1.data.year }
                        timeline.timelineMemories = .init(day: day, duration: duration, cards: cards)
                    } else if libraryMemories.isEmpty {
                        libraryMemories = cached
                    }
                    loading = false
                }
            }
            // A failed refresh leaves today's row intact. A confirmed opt-out removes it.
            if session.services.deferringCatalogRefresh { return }
            guard let preferences = try? await session.client.explorePreferences(),
                  !Task.isCancelled, day == requestedDay else { return }
            guard preferences.memories?.enabled == true else {
                timeline?.timelineMemories = nil
                return
            }
            duration = preferences.memories?.duration ?? 5
        }
        let scope: MemoryScope = timeline == nil ? .all : .onThisDay(day)
        guard let batch = try? await session.client.exploreMemories(page: page, scope: scope),
              !Task.isCancelled, day == requestedDay else { return }
        let visible = batch.compactMap { $0.visible(excluding: session.services.hiddenAssetIDs) }
        if let timeline {
            let cards = visible.filter { $0.isAnniversary(on: day) }.sorted { $0.data.year > $1.data.year }
            timeline.timelineMemories = .init(day: day, duration: duration, cards: cards)
        } else {
            if page == 1 { libraryMemories = visible } else { libraryMemories += visible }
            nextPage = batch.count == MemoryScope.pageSize ? page + 1 : nil
        }
    }

    private var cards: some View {
        ForEach(memories) { memory in
            Group {
                if let timeline {
                    let selected = timeline.selectedMemoryID == memory.id
                    MimichMemoryCard(memory: memory, anchors: anchors, isTimeline: true, isSelected: selected)
                        .timelineClicks {
                            timeline.selectMemory(memory.id)
                            focusedID = memory.id
                        } open: {
                            // A caption tap can clear the first click while SwiftUI still tracks the double-click.
                            guard timeline.selectedMemoryID == memory.id else { return }
                            play(memory)
                        }
                        .focusable()
                        .focusEffectDisabled(selected)
                        .onKeyPress(keys: [.return, .space], phases: .down) { _ in
                            play(memory)
                            return .handled
                        }
                        .onKeyPress(.escape) {
                            guard selected else { return .ignored }
                            clearSelection()
                            return .handled
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                        .accessibilityAction { play(memory) }
                } else {
                    Button { play(memory) } label: { MimichMemoryCard(memory: memory, anchors: anchors) }
                        .buttonStyle(.plain)
                }
            }
            .browseItem(memory.id)
            .focused($focusedID, equals: memory.id)
        }
    }

    private func clearSelection() {
        timeline?.endSelection()
        focusedID = nil
    }

    private func play(_ memory: ExploreMemory) {
        let binding = timeline.map { grid in
            Binding(get: { grid.timelineMemories?.cards ?? [] }, set: { grid.timelineMemories?.cards = $0 })
        } ?? $libraryMemories
        let seconds = timeline?.timelineMemories?.duration ?? duration
        if let preview = MimichBrowsePreview.memory(memory, duration: seconds, session: session, anchors: anchors, cards: binding) {
            // Tab and accessibility actions can activate a card without a preceding click.
            if let timeline, timeline.selectedMemoryID != memory.id { timeline.selectMemory(memory.id) }
            browsePreview?.wrappedValue = preview
        }
    }
}
