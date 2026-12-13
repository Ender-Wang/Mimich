import SwiftUI

extension EnvironmentValues {
    @Entry var mimmichTimelineLeadingControl: AnyView?
}

struct TimelineViewport: Equatable {
    /// Nil represents the top edge. Other values use the scroll view's document coordinates.
    let offset: CGFloat?
    let width: CGFloat
    let thumbnailSize: Double
}

enum GridMetrics {
    static let defaultSize = 150.0
    static let minimumSize = 56.0
    static let maximumSize = 420.0
    static let tileInset = MimmichChromeMetrics.catalogSideInset
    static let tileSpacing: CGFloat = 4
    static let thumbnailSizeKey = "gridThumbnailSize"
    /// Square photos (false) or the Aspect Ratio grid (true), as Photos' toggle.
    static let aspectRatioKey = "gridAspectRatio"
    private static let steps = [minimumSize, 72, 96, 120, defaultSize, 190, 240, 320, maximumSize]

    static func zoomIn(_ size: Double) -> Double { steps.first { $0 > size + 1 } ?? steps.last! }
    static func zoomOut(_ size: Double) -> Double { steps.last { $0 < size - 1 } ?? steps.first! }

    static func tileColumn(size: CGFloat) -> GridItem {
        GridItem(.adaptive(minimum: size, maximum: size * 1.8), spacing: tileSpacing)
    }

    struct ColumnZoom {
        enum Step { case zoomIn, zoomOut }

        let viewportWidth: CGFloat

        private var gridWidth: CGFloat { max(0, viewportWidth - tileInset * 2) }

        var columnRange: ClosedRange<Int> { columns(at: maximumSize)...columns(at: minimumSize) }

        func columns(at size: Double) -> Int {
            layout(at: size).count
        }

        func layout(at size: Double) -> GridColumns {
            GridColumns(width: gridWidth, size: size, spacing: tileSpacing)
        }

        func size(forColumns count: Int) -> Double {
            // Use the middle of the column's range to stay clear of the layout's rounding boundaries.
            let size = (gridWidth + tileSpacing) / (CGFloat(count) + 0.5) - tileSpacing
            return min(maximumSize, max(minimumSize, size))
        }

        func steppedSize(_ step: Step, from size: Double) -> Double {
            let current = columns(at: size)
            let range = columnRange
            let columnDelta = step == .zoomIn ? -1 : 1
            let next = min(range.upperBound, max(range.lowerBound, current + columnDelta))
            return next == current ? size : self.size(forColumns: next)
        }
    }
}

/// Resolves the grid model for a source and hosts the grid, the viewer, toolbar and inspector.
struct AssetGridContainer<Header: View>: View {
    @Environment(LibrarySession.self) private var session
    let source: GridSource
    let title: Text
    let header: Header
    /// The header scrolls away with the photos, as an album's or a person's title does, instead of staying above them.
    var headerScrolls = false

    init(source: GridSource, title: Text, headerScrolls: Bool = false, @ViewBuilder header: () -> Header) {
        self.source = source
        self.title = title
        self.headerScrolls = headerScrolls
        self.header = header()
    }

    var body: some View {
        AssetGridHost(model: session.gridModel(for: source), title: title, header: header, headerScrolls: headerScrolls)
            .id(source)
    }
}

extension AssetGridContainer where Header == EmptyView {
    init(source: GridSource, title: Text) {
        self.init(source: source, title: title) { EmptyView() }
    }
}

struct AssetGridHost<Header: View>: View {
    @Environment(\.mimmichCardDetailInteractive) private var cardInteractive
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation: PageNavigation?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mimmichBackdropRoute) private var backdropRoute
    @Environment(\.mimmichPrimaryChromeHeight) private var primaryChromeHeight
    @Environment(\.mimmichTimelineGroupingOffset) private var timelineGroupingOffset
    @Environment(\.mimmichTimelineChromeTop) private var timelineChromeTop
    @Environment(\.mimmichWindowToolbarInset) private var windowToolbarInset
    @Environment(\.mimmichTimelineLeadingControl) private var timelineLeadingControl
    @Environment(\.mimmichNativePrimaryToolbar) private var usesNativeToolbar
    @Environment(\.mimmichWindowWidth) private var windowWidth
    @Bindable var model: AssetGridModel
    let title: Text
    let header: Header
    var headerScrolls = false
    var externalTileFrames: [String: CGRect]?
    var prepareExternalReturn: ((String) async -> Void)?
    var externalFlightDidChange: ((String?) -> Void)?
    var previewClosed: (() -> Void)?

    @AppStorage("showInspector") private var showInspector = false
    /// Follows `showInspector`, which menu commands also change, so the panel slides in and out as Photos' Info does.
    @State private var inspectorShown = UserDefaults.standard.bool(forKey: "showInspector")
    @AppStorage(GridMetrics.thumbnailSizeKey) private var thumbnailSize = GridMetrics.defaultSize
    @AppStorage(GridMetrics.aspectRatioKey) private var aspectRatio = false
    @State private var pendingDelete: [String]?
    @State private var pendingRemoval: [String]?
    @State private var photoZoom: PhotoZoomRequest?
    @State private var showingFaceList = false
    @State private var photoFaces = PhotoFaces()
    @AppStorage(PhotoFaces.shownKey) private var faceNamesShown = false
    @State private var tagRequest: ExploreTagRequest?
    @State private var playLive = false
    @State private var utilities = AssetsUtilities()
    @State private var viewerFrames: ViewerFrames?
    @State private var presentedAssetID: String?
    @State private var flight: ViewerFlight?
    @State private var flightFitted = false
    @State private var flightAnimation = UUID()
    @State private var preparingReturn: Task<Void, Never>?
    @State private var timelineRail = MimmichTimelineRailLayout()
    @State private var contentOpacity = 1.0
    @State private var viewportWidth: CGFloat = 0

    private var columnZoom: GridMetrics.ColumnZoom { .init(viewportWidth: viewportWidth) }

    private var overview: LibraryMode? {
        model.source.supportsDateGrouping && model.timelineMode != .days ? model.timelineMode : nil
    }

    private var viewerItem: AssetItem? {
        model.viewerID.flatMap { id in model.item(id) ?? (session.metadata.viewerSnapshot?.id == id ? session.metadata.viewerSnapshot : nil) }
    }

    private var inspectedID: String? {
        model.viewerID ?? (model.selection.count == 1 ? model.selection.first : nil)
    }

    private var hasSearchHeader: Bool {
        if case .filteredSearch = model.source { return true }
        return false
    }

    private var usesInlineToolbar: Bool {
        model.source == .library || model.source == .videos || hasSearchHeader || externalTileFrames != nil
    }

    private var usesTitlebarTimelineControls: Bool {
        usesNativeToolbar && timelineChromeTop != nil
    }

    private var usesAlbumToolbar: Bool { usesNativeToolbar && model.source.albumID != nil }
    private var usesToolbarViewOptions: Bool { usesTitlebarTimelineControls || usesAlbumToolbar }

    private var supportsDateAdded: Bool { GridArrangement.supportsDateAdded(session.version) }

    private var timelineControlsTop: CGFloat? { timelineChromeTop.map { $0 + primaryChromeHeight } }

    private var viewerTopInset: CGFloat { timelineChromeTop ?? ((windowToolbarInset ?? 0) - primaryChromeHeight) }

    private var timelineContentMargin: CGFloat {
        timelineControlsTop.map { $0 + MimmichChromeMetrics.secondaryRowHeight } ?? 0
    }

    private var timelineDateMargin: CGFloat {
        guard usesTitlebarTimelineControls, let timelineControlsTop else { return timelineContentMargin }
        return timelineControlsTop + MimmichChromeMetrics.secondaryPillTopInset - MimmichChromeMetrics.dateRowInset
    }

    private var backdropSelection: [MimmichBackdropSelection] {
        guard let backdropRoute, model.source != .locked, model.source != .trash,
              model.viewerID == nil, model.selection.count == 1, let id = model.selection.first else { return [] }
        return [MimmichBackdropSelection(route: backdropRoute, assetID: id)]
    }

    private var stage: some View {
        ZStack {
            Group {
                if externalTileFrames != nil {
                    Color.clear
                } else if let overview {
                    LibraryOverviewView(model: model, mode: overview, startMonth: model.overviewStart,
                                        openYear: { changeMode(.months, section: $0.months.first) },
                                        openPeriod: { changeMode($0, section: $1, date: $2) },
                                        onDelete: requestDelete, onTags: requestTagChange, viewportWidth: viewportWidth,
                                        topContentMargin: timelineContentMargin,
                                        dateControlMargin: timelineDateMargin, timelineRail: timelineRail)
                } else {
                    AssetGridView(model: model, onDelete: requestDelete, onTags: requestTagChange,
                                  onRemove: requestRemoval, scrollHeader: scrollingHeader,
                                  zoomBeyondGrid: model.source.supportsDateGrouping ? { changeMode(.weeks) } : nil,
                                  topContentMargin: timelineDateMargin,
                                  timelineRail: model.showsSectionHeaders ? timelineRail : nil,
                                  timelineViewportWidth: usesTitlebarTimelineControls ? windowWidth : nil)
                }
            }
            .id(overview ?? .days)
            .transition(.identity)
            .opacity(model.viewerID == nil ? contentOpacity : 0)
            .allowsHitTesting(model.viewerID == nil)
            .environment(\.movingViewerAsset, flight?.assetID)
            if let item = viewerItem {
                AssetViewer(model: model, item: item, playLive: $playLive, onDelete: requestDelete, onTags: requestTagChange,
                            onRemove: requestRemoval, zoomRequest: photoZoom, onZoom: zoomPhoto,
                            faces: faceNamesShown ? photoFaces.boxes(for: item.id) : [],
                            closeAction: closeInlineViewer, manageFaces: canShowFaces ? { showingFaceList = true } : nil)
                    .opacity(presentedAssetID == nil || flight?.returning == false ? 0 : 1)
                    .padding(.top, viewerTopInset)
                    .ignoresSafeArea(.container, edges: windowToolbarInset == nil ? [] : .top)
                    .traceMimmichFrame("viewer")
                    .transition(.identity)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { viewportWidth = $0 }
        .overlayPreferenceValue(ViewerFrameAnchors.self) { anchors in
            GeometryReader { proxy in
                let id = model.viewerID
                let origin = proxy.frame(in: .global).origin
                let externalTile = id.flatMap { externalTileFrames?[$0] }?.offsetBy(dx: -origin.x, dy: -origin.y)
                let frames = ViewerFrames(assetID: id,
                                          tile: externalTile ?? id.flatMap { anchors[$0] }.map { proxy[$0] },
                                          stage: anchors[ViewerFrameAnchors.stageKey].map { proxy[$0] })
                ZStack {
                    Color.clear
                    if let flight { ViewerFlightImage(flight: flight, fitted: flightFitted) }
                }
                .allowsHitTesting(false)
                .onChange(of: frames, initial: true) { _, frames in updateViewerFrames(frames) }
            }
        }
        .overlay(alignment: .topLeading) {
            if model.viewerID == nil, let overview, let title = overviewDateTitle(overview) {
                TimelineDateChip(title: title)
                    .padding(.leading, MimmichChromeMetrics.windowSideInset)
                    .padding(.top, timelineDateMargin)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .mimmichSlidingPageContent(timelineChromeTop != nil || hasSearchHeader)
        .overlay(alignment: .trailing) {
            if model.viewerID == nil, model.showsSectionHeaders {
                MimmichDateRail(sections: model.sections, current: model.visibleSectionID,
                                layout: timelineRail, dateControlMargin: timelineDateMargin) { stop in
                    model.timelineJump = .init(section: stop.section, atStart: stop.isStart)
                }
                .mimmichPageControlsHandoff()
            }
        }
        .modifier(MimmichNavigationInset(overlayTop: timelineControlsTop, fadesControls: !usesTitlebarTimelineControls) {
            if model.viewerID == nil, model.source != .locked, !hasSearchHeader, externalTileFrames == nil,
               !usesToolbarViewOptions || model.source.supportsDateGrouping {
                timelineControls
            }
        })
    }

    private var timelineControls: some View {
        ZStack {
            if model.source.supportsDateGrouping {
                MimmichTimelineGrouping(current: model.timelineMode, usesPageCapsule: usesTitlebarTimelineControls,
                                         select: { changeMode($0) })
                    .dockMimmichSecondaryBar(titlebarOffset: timelineGroupingOffset)
                    .traceMimmichFrame("timelineGrouping", duringPush: true)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: MimmichChromeMetrics.compactPillHeight)
        .overlay(alignment: .leading) {
            if model.source == .library && !usesTitlebarTimelineControls {
                MimmichPhotosScope(supportsDateAdded: supportsDateAdded, height: MimmichChromeMetrics.compactPillHeight)
            }
        }
        .overlay(alignment: .trailing) {
            if !usesToolbarViewOptions { timelineOptions(height: MimmichChromeMetrics.compactPillHeight) }
        }
        .padding(.horizontal, MimmichChromeMetrics.windowSideInset)
        .frame(height: MimmichChromeMetrics.secondaryRowHeight)
    }

    private func timelineOptions(height: CGFloat, width: CGFloat? = nil) -> some View {
        MimmichTimelineViewOptions(model: model, supportsDateAdded: supportsDateAdded,
                                   showsUtilities: usesTitlebarTimelineControls, utilities: utilities,
                                   onDelete: requestDelete, onTags: requestTagChange,
                                   height: height, width: width, columnZoom: columnZoom)
    }

    private func requestTagChange(_ ids: [String], _ removing: Bool) {
        guard model.canMutate(ids) else { return }
        tagRequest = ExploreTagRequest(ids: ids, removing: removing)
    }

    @ViewBuilder private var stageWithWindowToolbar: some View {
        if usesInlineToolbar || usesTitlebarTimelineControls {
            stage
                .mimmichPageToolbar(enabled: usesTitlebarTimelineControls,
                                    showsLeading: model.source != .videos,
                                    actionAppearance: model.source.supportsDateGrouping
                                        && !model.selection.isEmpty ? nil : .timelineOptions) {
                    if model.source == .library {
                        MimmichPhotosScope(supportsDateAdded: supportsDateAdded, height: MimmichChromeMetrics.primaryPillHeight,
                                           labelWidth: MimmichPrimaryPlacement.photosScopeWidth(windowWidth: windowWidth))
                    } else {
                        timelineSelectionTools
                            .traceMimmichFrame("timelineSelection", duringPush: true)
                    }
                } actions: {
                    timelineOptions(height: MimmichChromeMetrics.primaryPillHeight)
                        .id(model.source)
                }
        } else if usesAlbumToolbar {
            stage.mimmichPageToolbar {
                timelineSelectionTools
            }
        } else {
            stage
                .navigationTitle(viewerItem?.date.map { Text(ImmichDate.day($0)) } ?? (headerNamesPage ? Text(verbatim: "") : title))
                .navigationSubtitle(headerNamesPage && viewerItem == nil ? "" : subtitle)
                .toolbar(id: "assetGrid") { toolbar }
        }
    }

    private var timelineSelectionTools: some View {
        let ids = Array(model.selection)
        let compactAlbumTools = usesAlbumToolbar && MimmichChromeMetrics.usesCompactPageActions(windowWidth: windowWidth)
        let controlWidth = compactAlbumTools ? MimmichChromeMetrics.compactPageActionControlWidth : MimmichChromeMetrics.primaryControlHeight
        return HStack(spacing: compactAlbumTools ? 0 : 2) {
            if let timelineLeadingControl { timelineLeadingControl }
            if model.source == .trash {
                restoreButton(ids, compact: true)
            } else if !model.source.isPartner {
                rotateButton(ids, compact: true, controlWidth: controlWidth)
            }
            if model.source == .geolocation { assignLocationButton(ids, compact: true) }
            downloadButton(ids, compact: true, controlWidth: controlWidth)
            if model.source == .trash { deleteButton(ids, compact: true) }
            if usesAlbumToolbar { timelineOptions(height: MimmichChromeMetrics.primaryControlHeight, width: controlWidth) }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, compactAlbumTools ? 0 : 3)
        .frame(height: MimmichChromeMetrics.primaryPillHeight)
    }

    private var configuredStage: some View {
        stageWithWindowToolbar
        .preference(key: MimmichBackdropSelections.self, value: backdropSelection)
        .preference(key: MimmichViewerRoutes.self, value: Set([viewerItem == nil ? nil : backdropRoute].compactMap { $0 }))
        .modifier(MetadataHost(model: model)) // Metadata
        // An open photo has its own Back, to the photos; the page's Back returns with them.
        .navigationBarBackButtonHidden(model.viewerID != nil)
        .sheet(item: $tagRequest) { request in
            ExploreTagPicker(tags: session.exploreTags, removing: request.removing) { tag in
                do {
                    try await session.client.exploreTagAssets(request.ids, tag: tag.id, remove: request.removing)
                } catch {
                    session.handle(error)
                    session.invalidateGrids()
                    await model.reload()
                    throw error
                }
                session.invalidateGrids()
                await model.reload()
            }
        }
        .sharingPresentation() // Sharing
        .modifier(AssetsGridUtilities(model: model, utilities: utilities))
        .gridHeader(header, shown: !headerScrolls && viewerItem == nil)
        // The inspector uses a separate layout host. Apply the toolbar clearance inside that host.
        .safeAreaPadding(.top, windowToolbarInset ?? 0)
        .ignoresSafeArea(.container, edges: windowToolbarInset != nil || (cardInteractive != nil && timelineChromeTop == 0) ? .top : [])
        .inspector(isPresented: Binding(get: { inspectorShown && viewerItem == nil }, set: { showInspector = $0 })) {
            AssetInspector(assetID: inspectedID)
                .safeAreaPadding(.top, usesNativeToolbar ? windowToolbarInset ?? timelineControlsTop ?? 0 : 0)
                .inspectorColumnWidth(min: 260, ideal: 300, max: 420)
        }
        .task(id: session.macGridRevision) {
            if externalTileFrames == nil, model.source.gridPage == nil { await model.loadIfNeeded() }
        }
        .gridViewOptionsReloader(model, contentOpacity: $contentOpacity, enabled: externalTileFrames == nil)
    }

    var body: some View {
        configuredStage
        .onChange(of: session.upload.revision) {
            if externalTileFrames == nil { Task { await model.reload() } } // Upload
        }
        .focusedSceneValue(\.gridModel, model)
        .focusedSceneValue(\.gridColumnZoom, viewportWidth > 0 && externalTileFrames == nil ? columnZoom : nil)
        .focusedSceneValue(\.faceNamesAvailable, canShowFaces ? true : nil)
        .focusedSceneValue(\.photoZoom, viewerItem?.isVideo == false ? PhotoZoomAction(zoom: zoomPhoto) : nil)
        // The open photo's faces, while its face names are shown.
        .task(id: canShowFaces && faceNamesShown ? viewerItem?.id : nil) {
            if canShowFaces && faceNamesShown, let id = viewerItem?.id { await photoFaces.load(id, session: session) }
        }
        .modifier(PhotoFacesSheets(faces: photoFaces, assetID: canShowFaces ? viewerItem?.id : nil, showingList: $showingFaceList))
        .focusedSceneValue(\.libraryMode, model.source.supportsDateGrouping
            ? Binding(get: { model.timelineMode }, set: { changeMode($0) }) : nil)
        .selectAllTarget(model, enabled: overview == nil)
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
            Button(model.source == .trash || model.source == .locked ? "Delete Permanently" : "Delete", role: .destructive) {
                let ids = pendingDelete ?? []
                Task { await model.delete(ids, permanently: deletesPermanently) }
            }
        } message: {
            Text(deletesPermanently
                 ? "This can't be undone."
                 : "Items are moved to Recently Deleted.")
        }
        // Photos undoes a removal with ⌘Z; without undo, ⌫ asks first. An alert, not a destructive confirmation, so
        // Return accepts, as in Photos, and ⌫ then Return works without the pointer.
        .alert(removalTitle, isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })) {
            Button("Remove from Album") {
                let ids = pendingRemoval ?? []
                guard let id = model.source.albumID else { return }
                session.albumActions.perform(session: session, albumID: id) { try await model.removeFromAlbum(ids) }
            }
            .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The photos remain in your library.")
        }
        .alert("Something Went Wrong", isPresented: Binding(get: { model.lastError != nil }, set: { if !$0 { model.lastError = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.lastError ?? "")
        }
        .onChange(of: model.viewerID) { _, id in
            MimmichLayoutLog.event("viewer presented=\(id != nil)")
            MimmichUITrace.state(.viewer, "presented", id != nil)
            playLive = false
            inspectorShown = false
            if id == nil {
                preparingReturn?.cancel()
                preparingReturn = nil
                showInspector = false
                presentedAssetID = nil
                if flight == nil { previewClosed?() }
            }
            if let flight, id != flight.assetID, !(id == nil && flight.returning) {
                flightAnimation = UUID()
                self.flight = nil
            }
        }
        .onChange(of: flight?.assetID) { _, id in externalFlightDidChange?(id) }
        .onDisappear { showInspector = false; preparingReturn?.cancel(); externalFlightDidChange?(nil) }
        .onChange(of: showInspector) { _, shown in
            // In the viewer, Info controls a popover. Keep the grid inspector closed until the grid owns Info again.
            guard model.viewerID == nil, inspectorShown != shown else { return }
            withAnimation(.smooth(duration: 0.3)) { inspectorShown = shown }
        }
        .modifier(ViewerIntegration(model: model))
    }

    private var scrollingHeader: AnyView? {
        if model.source == .library, model.arrangement?.show != .favorites,
           model.arrangement?.sortBy != .dateAdded {
            return AnyView(MimmichMemoriesRow(showHeading: false))
        }
        return headerScrolls ? AnyView(header) : nil
    }

    private func overviewDateTitle(_ mode: LibraryMode) -> String? {
        let section = model.sections.first(where: { $0.id == model.visibleSectionID }) ?? model.sections.first
        let date = model.timelineDate ?? section.flatMap { ImmichDate.parse(String($0.id.prefix(10))) }
        switch mode {
        case .years: return section.map { String($0.id.prefix(4)) }
        case .months: return section?.title
        case .days: return nil
        case .weeks:
            guard let date, let end = Calendar.current.date(byAdding: .day, value: 6, to: date) else { return section?.title }
            return (date..<end).formatted(Date.IntervalFormatStyle(timeZone: .gmt).month(.abbreviated).day())
        }
    }

    private func changeMode(_ mode: LibraryMode, section: String? = nil, date: Date? = nil) {
        guard mode != model.timelineMode else { return }
        MimmichUITrace.action(.timelineGrouping, "change")
        model.changeTimelineMode(mode, section: section, date: date)
    }

    private func updateViewerFrames(_ frames: ViewerFrames) {
        viewerFrames = frames
        guard let id = frames.assetID, let stage = frames.stage, stage.width > 0, stage.height > 0 else { return }
        let opening = presentedAssetID == nil
        presentedAssetID = id
        if opening, let flight = makeFlight(id: id, frames: frames, returning: false) {
            beginFlight(flight)
        }
    }

    private func closeInlineViewer() {
        guard let id = model.viewerID else { return }
        if let prepareExternalReturn, !reduceMotion {
            guard preparingReturn == nil else { return }
            preparingReturn = Task {
                await prepareExternalReturn(id)
                preparingReturn = nil
                guard !Task.isCancelled, model.viewerID == id else { return }
                finishInlineReturn(id)
            }
        } else {
            finishInlineReturn(id)
        }
    }

    private func finishInlineReturn(_ id: String) {
        if var opening = flight, opening.assetID == id, !opening.returning {
            opening.returning = true
            flight = opening
            animateFlight(fitted: false)
        } else if let viewerFrames, let returning = makeFlight(id: id, frames: viewerFrames, returning: true) {
            beginFlight(returning)
        }
        model.viewerID = nil
    }

    private func makeFlight(id: String, frames: ViewerFrames, returning: Bool) -> ViewerFlight? {
        guard !reduceMotion, frames.assetID == id, model.item(id) != nil, let tile = frames.tile,
              let stage = frames.stage, tile.width > 0, tile.height > 0, tile.intersects(stage),
              let image = session.pipeline.cachedThumbnail(id, size: .preview) ?? session.pipeline.cachedDisplayThumbnailForTransition(id)
                ?? session.pipeline.cachedThumbnail(id, size: .thumbnail) else {
            return nil
        }
        return ViewerFlight(assetID: id, image: image, tile: tile, stage: stage, returning: returning)
    }

    private func beginFlight(_ next: ViewerFlight) {
        flightFitted = next.returning
        flight = next
        Task { @MainActor in
            await Task.yield()
            guard flight?.id == next.id, flight?.returning == next.returning else { return }
            animateFlight(fitted: !next.returning)
        }
    }

    private func animateFlight(fitted: Bool) {
        let animationID = UUID()
        flightAnimation = animationID
        withAnimation(.smooth(duration: fitted ? 0.30 : 0.24)) {
            flightFitted = fitted
        } completion: {
            guard flightAnimation == animationID else { return }
            flight = nil
            if model.viewerID == nil { previewClosed?() }
        }
    }

    /// The page's header shows its name while it is in view, so the toolbar leaves it out until it scrolls away.
    private var headerNamesPage: Bool { headerScrolls && model.headerInView && model.viewerID == nil && overview == nil }

    private var subtitle: String {
        if let item = viewerItem { return item.date.map(ImmichDate.time) ?? "" }
        let count = model.totalCount
        guard model.state == .loaded, count > 0 else { return "" }
        if model.checkingLocations, model.selection.isEmpty { return String(localized: "Looking for items without a location…") }
        if !model.selection.isEmpty { return String(localized: "\(model.selection.count) of \(count) selected") }
        return model.visibleMonths ?? String(localized: "\(count) items")
    }

    /// Locked items skip Recently Deleted, as in Immich.
    private var deletesPermanently: Bool {
        model.source == .trash || model.source == .locked || !session.features.trash
    }

    private var deleteTitle: String {
        let n = pendingDelete?.count ?? 0
        return model.source == .trash || model.source == .locked
            ? String(localized: "Permanently delete \(n) items?")
            : String(localized: "Delete \(n) items?")
    }

    private func requestDelete(_ ids: [String]) {
        guard model.canDelete(ids) else { return }
        pendingDelete = ids
    }

    /// Face names and Manage Faces, for an open photo, as Photos has them.
    private var canShowFaces: Bool {
        viewerItem?.isVideo == false && session.features.facialRecognition && photoFaces.supported
    }

    private var removalTitle: String {
        String(localized: "Remove \(pendingRemoval?.count ?? 0) items from the album?")
    }

    private func requestRemoval(_ ids: [String]) {
        guard let id = model.source.albumID, session.albumActions.details[id]?.canEdit(session.user?.id) == true else { return }
        pendingRemoval = ids
    }

    /// Photos' toggle between square photos and whole photos in their own shape.
    private var aspectRatioButton: some View {
        Button { aspectRatio.toggle() } label: {
            Label(aspectRatio ? "Show Square Photos" : "Show Aspect Ratio", systemImage: "rectangle.arrowtriangle.2.inward")
        }
        .help(aspectRatio ? "Show Square Photos" : "Show Aspect Ratio")
    }

    private func zoomPhoto(_ zoom: PhotoZoomRequest.Zoom) {
        photoZoom = PhotoZoomRequest(zoom: zoom, generation: (photoZoom?.generation ?? 0) + 1)
    }

    private var zoomOutButton: some View {
        Button { thumbnailSize = columnZoom.steppedSize(.zoomOut, from: thumbnailSize) } label: {
            Label("Zoom Out", systemImage: "minus")
        }
    }

    private var zoomInButton: some View {
        Button { thumbnailSize = columnZoom.steppedSize(.zoomIn, from: thumbnailSize) } label: {
            Label("Zoom In", systemImage: "plus")
        }
    }

    /// Grouped as Photos groups its toolbar: the grid's size, then its shape and what it shows, then what to do with
    /// the selection. Customize Toolbar… rearranges it; Delete is there to add, and otherwise ⌘⌫ and the context menu.
    /// Every toolbar in the window must be customizable, or none of it is.
    @ToolbarContentBuilder
    private var toolbar: some CustomizableToolbarContent {
        let ids = model.viewerID.map { [$0] } ?? Array(model.selection)
        // Years and Months show the library, not photos to act on. Their items stay, disabled, rather than come and
        // go: the toolbar keeps its layout, and the Years, Months and All Photos control stays under the pointer.
        let grid = overview == nil

        if model.viewerID == nil {
            if model.source == .locked {
                ToolbarItem(id: "zoomOut") { zoomOutButton }
                ToolbarItem(id: "zoomIn") { zoomInButton }
                ToolbarItem(id: "aspectRatio") { aspectRatioButton }
            }
            if AssetsUtilitiesMenu.hasItems(for: model.source) {
                ToolbarItem(id: "utilities") { AssetsUtilitiesMenu(model: model, utilities: utilities).disabled(!grid) }
            }
        }
        if #available(macOS 26, *) { ToolbarSpacer(.fixed) }

        if model.source == .trash {
            ToolbarItem(id: "restore") {
                restoreButton(ids)
            }
        } else if !model.source.isPartner {
            ToolbarItem(id: "rotate") { rotateButton(ids).disabled(!grid) }
        }
        if model.source == .geolocation {
            // The page is for this, so the button is always there.
            ToolbarItem(id: "assignLocationPage") { assignLocationButton(ids).disabled(!grid) }
                .customizationBehavior(.disabled)
        } else if AssetsUtilitiesMenu.supportsLocation(model.source) {
            ToolbarItem(id: "assignLocation", showsByDefault: false) { assignLocationButton(ids).disabled(!grid) }
        }
        ToolbarItem(id: "download") {
            downloadButton(ids).disabled(!grid)
        }
        if !model.source.isPartner {
            // Recently Deleted keeps its button: there it deletes for good.
            ToolbarItem(id: model.source == .trash ? "deletePermanently" : "delete", showsByDefault: model.source == .trash) {
                deleteButton(ids).disabled(!grid)
            }
        }
        SearchToolbarItem()
    }

    /// Assign Location… for the selection, as in the Image menu and the More menu.
    private func assignLocationButton(_ ids: [String], compact: Bool = false) -> some View {
        Button { session.metadata.present(.location, ids: ids.sorted()) } label: {
            toolbarActionLabel("Assign Location…", symbol: "mappin.and.ellipse", compact: compact)
        }
        .disabled(ids.isEmpty || !model.canMutate(ids))
        .help("Assign Location…")
    }

    private func restoreButton(_ ids: [String], compact: Bool = false) -> some View {
        Button { Task { await model.restore(ids) } } label: {
            toolbarActionLabel("Restore", symbol: "arrow.uturn.backward", compact: compact)
        }
        .disabled(!model.canDelete(ids))
        .help("Restore")
    }

    private func deleteButton(_ ids: [String], compact: Bool = false) -> some View {
        Button { requestDelete(ids) } label: {
            toolbarActionLabel("Delete", symbol: "trash", compact: compact)
        }
        .disabled(!model.canDelete(ids))
        .help("Delete")
    }

    /// Photos' Rotate: to the left, or to the right with Option.
    private func downloadButton(_ ids: [String], compact: Bool = false,
                                controlWidth: CGFloat = MimmichChromeMetrics.primaryControlHeight) -> some View {
        Button { Exporter.exportOriginals(ids, session: session) } label: {
            toolbarActionLabel("Download", symbol: "arrow.down.to.line", compact: compact, controlWidth: controlWidth)
        }
        .disabled(ids.isEmpty)
        .help("Export Unmodified Original…")
    }

    private func rotateButton(_ ids: [String], compact: Bool = false,
                              controlWidth: CGFloat = MimmichChromeMetrics.primaryControlHeight) -> some View {
        let id = ids.count == 1 ? ids.first : nil
        let canRotate = id.map { session.metadata.imageEligibility[$0] == true } == true
            && !session.metadata.unavailableEdits && session.version?.supportsMetadataEdits == true && model.canMutate(ids)
        return Button {
            guard let id else { return }
            let clockwise = NSEvent.modifierFlags.contains(.option)
            Task { await session.metadata.rotate(id, clockwise: clockwise, session: session) }
        } label: {
            toolbarActionLabel("Rotate", symbol: "rotate.left", compact: compact, controlWidth: controlWidth)
        }
        .disabled(!canRotate)
        .help("Rotate left, or right with Option")
    }

    @ViewBuilder private func toolbarActionLabel(_ title: LocalizedStringKey, symbol: String, compact: Bool,
                                                 controlWidth: CGFloat = MimmichChromeMetrics.primaryControlHeight) -> some View {
        if compact {
            Label(title, systemImage: symbol).labelStyle(.iconOnly)
                .frame(width: controlWidth, height: MimmichChromeMetrics.primaryControlHeight)
                .contentShape(Circle())
        } else {
            Label(title, systemImage: symbol)
        }
    }
}

struct AssetGridView: View {
    @Environment(\.mimmichCardDetailInteractive) private var cardInteractive
    @Environment(LibrarySession.self) private var session
    @Environment(\.displayScale) private var displayScale
    @Environment(PageNavigation.self) private var navigation: PageNavigation?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.mimmichBackdropRoute) private var backdropRoute
    @Environment(\.mimmichSearchFieldExpanded) private var searchFieldExpanded
    @Environment(\.mimmichPagePushInProgress) private var pagePushInProgress
    @Bindable var model: AssetGridModel
    let onDelete: ([String]) -> Void
    let onTags: ([String], Bool) -> Void
    /// ⌫ in an album: takes the photos out of it.
    var onRemove: ([String]) -> Void = { _ in }
    /// Above the photos, scrolling with them.
    var scrollHeader: AnyView?
    var zoomBeyondGrid: (() -> Void)?
    var topContentMargin: CGFloat = 0
    var timelineRail: MimmichTimelineRailLayout?
    let timelineViewportWidth: CGFloat?
    /// A quieter message for a page whose header already holds what there is, such as a folder of subfolders.
    @Environment(\.gridEmptyNote) private var emptyNote

    @AppStorage(GridMetrics.thumbnailSizeKey) private var thumbnailSize = GridMetrics.defaultSize
    @State private var zoomBase: Double?
    @State private var gridWidth: CGFloat = 0
    @State private var gridHeight: CGFloat = 0
    /// Whole photos in their own shape, rather than cropped to squares, as Photos' Aspect Ratio grid.
    @AppStorage(GridMetrics.aspectRatioKey) private var aspectRatio = false
    /// The size and shape the grid shows, which follow the saved ones with Photos' transition.
    @State private var shownSize = UserDefaults.standard.object(forKey: GridMetrics.thumbnailSizeKey) as? Double ?? GridMetrics.defaultSize
    @State private var shownFit = UserDefaults.standard.bool(forKey: GridMetrics.aspectRatioKey)
    @State private var visibleCells = VisibleCells()
    @State private var viewportPrefetch = ViewportThumbnailPrefetch()
    @State private var scrollPosition: ScrollPosition
    @State private var restoresAnchorByPosition: Bool
    @State private var emptyHeaderHeight: CGFloat = 0
    @FocusState private var gridFocused: Bool

    init(model: AssetGridModel, onDelete: @escaping ([String]) -> Void, onTags: @escaping ([String], Bool) -> Void,
         onRemove: @escaping ([String]) -> Void, scrollHeader: AnyView?, zoomBeyondGrid: (() -> Void)?,
         topContentMargin: CGFloat, timelineRail: MimmichTimelineRailLayout?, timelineViewportWidth: CGFloat?) {
        self.model = model
        self.onDelete = onDelete
        self.onTags = onTags
        self.onRemove = onRemove
        self.scrollHeader = scrollHeader
        self.zoomBeyondGrid = zoomBeyondGrid
        self.topContentMargin = topContentMargin
        self.timelineRail = timelineRail
        self.timelineViewportWidth = timelineViewportWidth

        var position = ScrollPosition()
        var restoresPosition = false
        if let width = timelineViewportWidth, let saved = model.timelineViewport {
            let size = UserDefaults.standard.object(forKey: GridMetrics.thumbnailSizeKey) as? Double ?? GridMetrics.defaultSize
            if saved.offset == nil || (abs(saved.width - width) < 1 && saved.thumbnailSize == size) {
                restoresPosition = true
                if let offset = saved.offset, model.viewerScrollTarget == nil, model.timelineJump == nil {
                    position.scrollTo(point: CGPoint(x: 0, y: offset))
                }
            }
        }
        _scrollPosition = State(initialValue: position)
        _restoresAnchorByPosition = State(initialValue: restoresPosition)
    }

    var body: some View {
        Group {
            // Months a filter emptied still count as empty (Assign Location).
            if model.sections.allSatisfy({ model.shownCount($0) == 0 }) {
                if let scrollHeader {
                    // The header stays at the top and scrolls when it is taller than the window (a folder with many
                    // subfolders); the message fills the space left below it.
                    ScrollView {
                        VStack(spacing: 0) {
                            scrollHeader
                                .onScrollVisibilityChange(threshold: 0.25) { model.headerInView = $0 }
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { emptyHeaderHeight = $0 }
                            emptyContent.containerRelativeFrame(.vertical) { height, _ in max(160, height - emptyHeaderHeight) }
                        }
                    }
                } else {
                    emptyContent.padding(.top, topContentMargin)
                }
            } else {
                grid
            }
        }
    }

    /// Loading, a failure or why there are no photos, filling the space it is given.
    private var emptyContent: some View {
        Group {
                switch model.state {
                case .idle, .loading:
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.large)
                        if model.searchResultsLoaded > 0 {
                            Text("Loaded \(model.searchResultsLoaded) search results")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed(let message):
                    ContentUnavailableView {
                        Label("Couldn't Load Photos", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Try Again") { Task { await model.reload() } }
                    }
                case .loaded where model.checkingLocations:
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.large)
                        Text("Looking for items without a location…").font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                case .loaded where model.uncheckedLocationMonths > 0:
                    // Months that failed weren't checked, so this can't say every item has a location.
                    ContentUnavailableView {
                        Label("Couldn't Check Every Month", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text("\(model.uncheckedLocationMonths) months couldn't be loaded, so items without a location may be missing.")
                    } actions: {
                        Button("Try Again") { model.retryLocationCheck() }
                    }
                case .loaded:
                    if let page = model.source.gridPage, model.arrangement?.hidesLocated == true {
                        ContentUnavailableView {
                            Label("All Items Have a Location", systemImage: "mappin.circle")
                        } description: {
                            Text("Every photo and video you own has GPS coordinates, so it shows on the map.")
                        } actions: {
                            Button("Show All Items") { page.showAllItems() }
                        }
                    } else if let page = model.source.gridPage, model.arrangement?.isFiltered == true {
                        ContentUnavailableView {
                            Label("No Matching Photos", systemImage: "line.3.horizontal.decrease.circle")
                        } description: {
                            Text("No photos match the selected view options.")
                        } actions: {
                            Button("Show All Items") { page.showAllItems() }
                        }
                    } else {
                        emptyState
                    }
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var emptyState: some View {
        if let note = emptyNote {
            Text(note).foregroundStyle(.secondary).padding()
        } else {
            defaultEmptyState
        }
    }

    private var defaultEmptyState: some View {
        let (title, symbol): (LocalizedStringKey, String) = switch model.source {
        case .favorites: ("No Favorites", "heart")
        case .videos: ("No Videos", "video")
        case .archive: ("Archive Is Empty", "archivebox")
        case .trash: ("No Recently Deleted Items", "trash")
        case .locked: ("Locked Folder Is Empty", "lock")
        case .search, .filteredSearch: ("No Results", "magnifyingglass")
        case .partner: ("No Partner Photos", "person.2")
        case .largeFiles: ("No Large Files", "externaldrive")
        case .geolocation: ("No Photos to Locate", "mappin.and.ellipse")
        case .explore(.folder): ("No Photos", "folder")
        case .explore: ("No Photos to Explore", "globe")
        default: ("No Photos", "photo.on.rectangle")
        }
        return ContentUnavailableView(title, systemImage: symbol)
    }

    private func thumbnailRendition(for asset: AssetItem?) -> DisplayThumbnail {
        let surface: DisplayThumbnail.Surface = model.source == .library || model.source == .videos ? .timeline : .grid
        return gridColumns.thumbnailRendition(for: asset, size: shownSize, fit: shownFit, scale: displayScale, surface: surface)
    }

    private var canDockNavigation: Bool {
        guard model.viewerID == nil else { return false }
        if model.source.supportsDateGrouping { return true }
        if case .filteredSearch = model.source { return backdropRoute == .search && !searchFieldExpanded }
        return false
    }

    private var gridRows: some View {
        VStack {
            if let scrollHeader {
                scrollHeader.onScrollVisibilityChange(threshold: 0.25) { model.headerInView = $0 }
                    .id(GridTop.id)
            }
            LazyVGrid(
                columns: [GridMetrics.tileColumn(size: shownSize)],
                spacing: GridMetrics.tileSpacing,
                pinnedViews: model.showsSectionHeaders ? [.sectionHeaders] : []
            ) {
                ForEach(Array(model.sections.enumerated()), id: \.element.id) { s, section in
                    ForEach(model.dateGroups(in: section), id: \.indices.lowerBound) { group in
                        gridDateGroup(group, section: section, index: s)
                    }
                }
            }
            .backgroundPreferenceValue(MimmichGridWashAnchors.self) { anchors in
                GeometryReader { proxy in
                    ForEach(Array(anchors.keys), id: \.self) { key in
                        if let wash = anchors[key] {
                            let tile = proxy[wash.bounds]
                            let width = proxy.size.width - tile.maxX - GridMetrics.tileSpacing
                            if width >= tile.width * 0.5 {
                                MimmichGridWash(hash: wash.hash, opacity: shownFit ? 0.28 : 0.22)
                                    .frame(width: width, height: tile.height)
                                    .offset(x: tile.maxX + GridMetrics.tileSpacing, y: tile.minY)
                            }
                        }
                    }
                }
                .allowsHitTesting(false)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: showsGridWash)
            }
            .padding(.horizontal, GridMetrics.tileInset)
            .padding(.bottom, 20)
            .readTimelineScroller(timelineRail)
            .scrollTargetLayout()
            .animation(.smooth(duration: 0.3), value: model.removals)
            .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: gridColumns.count)
        }
    }

    private var gridContent: some View {
        AssetSelectionCanvas(model: model) { gridRows }
    }

    private var grid: some View {
        ScrollViewReader { proxy in
        ScrollView { gridContent }
        .contentMargins(.top, topContentMargin, for: .scrollContent)
        .insetTimelineScrollbar(below: topContentMargin, rail: timelineRail)
        .scrollPosition($scrollPosition)
        .onScrollGeometryChange(for: TimelineViewport?.self) { geometry in
            guard let width = timelineViewportWidth, geometry.containerSize.width >= width - 1 else { return nil }
            let offset = geometry.contentOffset.y
            return TimelineViewport(offset: offset + geometry.contentInsets.top > 0.5 ? offset : nil,
                                    width: width, thumbnailSize: shownSize)
        } action: { _, viewport in
            visibleCells.timelineViewport = viewport
            // The restored position is a one-time request. Let the native scroll view own subsequent input.
            if let point = scrollPosition.point, let offset = viewport?.offset, abs(point.y - offset) < 1 {
                scrollPosition = ScrollPosition()
            }
            saveTimelineViewport()
        }
        .traceMimmichFrame("timelineViewport")
        .trackMimmichNavigationScroll(canDockNavigation)
        .onScrollTargetVisibilityChange(idType: CellKey.self, threshold: 0.3) { keys in
            let work = model.source == .library ? MimmichPerformanceTrace.startPhotosWork(in: session.macWindow) : nil
            defer { MimmichPerformanceTrace.photosWorkFinished(work, .visibility, items: keys.count) }
            visibleCells.keys = keys
            model.showing(sections: keys.map(\.section))
            if model.viewerID == nil, let key = visibleCells.first(in: model.sections) {
                updateViewportPrefetch(first: key, keys: keys)
                if !pagePushInProgress, isActiveRoute { model.viewportAnchor = (key.asset, key.section, key.index) }
            } else {
                viewportPrefetch.cancel()
            }
        }
        // Zooming keeps the first photo in view where it was, and animates the photos to their new places, as
        // Photos does; a pinch follows the fingers, then settles on the nearest zoom level.
        .onChange(of: thumbnailSize) { _, size in
            viewportPrefetch.cancel()
            let anchor = visibleCells.first(in: model.sections)
            withAnimation(zoomBase == nil ? .smooth(duration: 0.35) : .interactiveSpring(duration: 0.25)) {
                shownSize = size
                if let anchor { proxy.scrollTo(anchor, anchor: .topLeading) }
            }
        }
        .onChange(of: aspectRatio) { _, fit in
            withAnimation(.smooth(duration: 0.35)) { shownFit = fit }
        }
        // The grid's columns, for moving up and down a row: an adaptive grid fits as many minimum-width items
        // as the width holds. Its rows in view, for moving a page.
        .onGeometryChange(for: CGSize.self) { $0.size } action: { gridWidth = $0.width; gridHeight = $0.height }
        .onChange(of: gridColumns, initial: true) { _, columns in
            model.columns = columns.count
        }
        .onChange(of: gridColumns.page(height: gridHeight), initial: true) { _, page in
            model.page = page
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            // Assign Location: the list leaves out months whose check failed.
            if model.uncheckedLocationMonths > 0 {
                HStack {
                    Label("\(model.uncheckedLocationMonths) months couldn't be loaded, so items without a location may be missing.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Try Again") { model.retryLocationCheck() }
                }
                .font(.callout)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(.bar)
            }
        }
        .onAppear {
            if model.viewerScrollTarget != nil {
                scrollToViewerTarget(proxy)
            } else if let jump = model.timelineJump {
                jumpToSection(jump, proxy: proxy)
                model.timelineJump = nil
            } else if !restoresAnchorByPosition, let anchor = model.viewportAnchor {
                proxy.scrollTo(CellKey(section: anchor.section, index: anchor.item, asset: anchor.asset),
                               anchor: timelineViewportWidth == nil ? .topLeading : .top)
            }
        }
        .onChange(of: model.timelineJump) { _, jump in
            if let jump {
                jumpToSection(jump, proxy: proxy)
                model.timelineJump = nil
            }
        }
        .onChange(of: model.viewerScrollTarget) { scrollToViewerTarget(proxy) }
        .onChange(of: model.viewerID) { old, current in
            if current != nil { viewportPrefetch.cancel() }
            guard current == nil, let old else { return }
            if let position = model.position(of: old),
               !visibleCells.keys.contains(where: { $0.asset == old }) {
                proxy.scrollTo(CellKey(section: position.section, index: position.item, asset: old), anchor: .center)
            }
            gridFocused = true
        }
        .onChange(of: model.keyboardScrollTarget) { _, id in
            // Only as far as needed to show it, as Finder and Photos scroll with the arrow keys.
            guard let id, let position = model.position(of: id) else { return }
            if scrollHeader != nil, model.isFirst(id) {
                // The first item: back to the top, with the page's header, as Home does.
                proxy.scrollTo(GridTop.id, anchor: .top)
            } else {
                proxy.scrollTo(CellKey(section: position.section, index: position.item, asset: id))
            }
            model.keyboardScrollTarget = nil
        }
        .onChange(of: model.selection) {
            MacQuickLook.shared.follow(model.macOrderedSelection, ahead: model.quickLookAhead)
        }
        .onChange(of: navigation?.displayedItem) { if navigation?.displayedItem != backdropRoute { viewportPrefetch.cancel() } }
        .onChange(of: pagePushInProgress) { _, pushing in
            if pushing { viewportPrefetch.cancel() }
            else if model.viewerID == nil, let first = visibleCells.first(in: model.sections) {
                updateViewportPrefetch(first: first, keys: visibleCells.keys)
                model.viewportAnchor = (first.asset, first.section, first.index)
                saveTimelineViewport()
            }
        }
        .onChange(of: session.services.hiddenAssetIDs) { viewportPrefetch.cancel() }
        .onDisappear { viewportPrefetch.cancel() }
        }
        .macOriginalDragContainer(model: model, client: session.client)
        .fastWheelScrolling(cardInteractive != false)
        .gesture(
            MagnifyGesture()
                .onChanged { value in
                    let base = zoomBase ?? thumbnailSize
                    zoomBase = base
                    thumbnailSize = min(GridMetrics.maximumSize, max(GridMetrics.minimumSize, base * value.magnification))
                }
                .onEnded { value in
                    // As Photos does, the pinch settles on the nearest zoom level.
                    let raw = (zoomBase ?? thumbnailSize) * value.magnification
                    zoomBase = nil
                    let zoom = GridMetrics.ColumnZoom(viewportWidth: gridWidth)
                    thumbnailSize = zoom.size(forColumns: zoom.columns(at: thumbnailSize))
                    if raw < GridMetrics.minimumSize * 0.78 { zoomBeyondGrid?() }
                }
        )
        .focusable()
        .focused($gridFocused)
        .focusEffectDisabled()
        .onKeyPress(action: handleKey)
        // ⌫ is the key of the Edit menu's Delete, which takes it before the grid sees it.
        .onDeleteCommand { delete(Array(model.selection), command: false) }
    }

    private func gridDateGroup(_ group: GridDateGroup, section: GridSection, index: Int) -> some View {
        Section {
            // Keep the month and item IDs for paging, selection, and viewer scroll targets.
            ForEach(group.indices.map { CellKey(section: section.id, index: $0, asset: section.assets?[$0].id) }, id: \.self) { key in
                cell(index, key.index)
                    .anchorPreference(key: MimmichGridWashAnchors.self, value: .bounds) { anchor in
                        guard showsGridWash, key.index == group.indices.upperBound - 1,
                              let asset = model.asset(index, key.index), !session.services.hiddenAssetIDs.contains(asset.id),
                              let hash = asset.thumbhash else { return [:] }
                        return ["\(section.id)/\(group.indices.lowerBound)": .init(hash: hash, bounds: anchor)]
                    }
            }
        } header: {
            if model.showsSectionHeaders, let title = group.title {
                TimelineDateChip(title: title)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func updateViewportPrefetch(first: CellKey, keys: [CellKey]) {
        guard ViewportThumbnailPrefetch.enabled,
              model.source == .library || model.source == .videos,
              !pagePushInProgress,
              navigation?.displayedItem == backdropRoute,
              let leading = model.sections.firstIndex(where: { $0.id == first.section }) else { return }
        if let previous = model.viewportAnchor,
           let previousSection = model.sections.firstIndex(where: { $0.id == previous.section }),
           previousSection != leading || previous.item != first.index {
            visibleCells.prefetchBackwards = (leading, first.index) < (previousSection, previous.item)
        }
        let backwards = visibleCells.prefetchBackwards
        let sections = Set(keys.map(\.section))
        let edge = backwards ? leading : model.sections.lastIndex { sections.contains($0.id) } ?? leading
        let item = backwards ? first.index : keys.filter { $0.section == model.sections[edge].id }.map(\.index).max() ?? first.index
        let ids = ViewportThumbnailPrefetch.candidates(section: edge, item: item, backwards: backwards, columns: gridColumns.count) {
            model.sections.indices.contains($0) ? model.sections[$0].assets?.count : nil
        } asset: { section, item in
            guard let asset = model.asset(section, item), !session.services.hiddenAssetIDs.contains(asset.id) else { return nil }
            return asset.id
        }
        let targets = ids.map { ViewportThumbnailPrefetch.Target(id: $0, rendition: thumbnailRendition(for: model.item($0))) }
        viewportPrefetch.update(targets, pipeline: session.pipeline) { [weak session = self.session] in
            MimmichPerformanceTrace.prefetchDelivered(in: session?.macWindow)
        }
    }

    private func saveTimelineViewport() {
        guard !pagePushInProgress, isActiveRoute, model.viewerID == nil,
              let viewport = visibleCells.timelineViewport else { return }
        model.timelineViewport = viewport
    }

    private var isActiveRoute: Bool { backdropRoute == nil || navigation?.displayedItem == backdropRoute }

    private var gridColumns: GridColumns {
        GridMetrics.ColumnZoom(viewportWidth: gridWidth).layout(at: shownSize)
    }

    private var showsGridWash: Bool {
        !reduceTransparency && model.selection.isEmpty && model.viewerID == nil && model.source != .locked && model.source != .trash
    }

    /// As in Photos: ⌘⌫ deletes; ⌫ takes the photos out of an album, and deletes them elsewhere.
    private func delete(_ ids: [String], command: Bool) {
        guard !ids.isEmpty else { return }
        if command || model.source.albumID == nil { onDelete(ids) } else { onRemove(ids) }
    }

    private func scrollToViewerTarget(_ proxy: ScrollViewProxy) {
        guard let id = model.viewerScrollTarget else { return }
        for section in model.sections {
            if let index = section.assets?.firstIndex(where: { $0.id == id }) {
                proxy.scrollTo(CellKey(section: section.id, index: index, asset: id), anchor: .center)
                model.viewerScrollTarget = nil
                return
            }
        }
    }

    private func jumpToSection(_ jump: AssetGridModel.TimelineJump, proxy: ScrollViewProxy) {
        let id = jump.section
        guard let index = model.sections.firstIndex(where: { $0.id == id }) else { return }
        let section = model.sections[index]
        guard model.shownCount(section) > 0 else { return }
        withAnimation(!jump.animated || reduceMotion ? nil : .smooth(duration: 0.28)) {
            if jump.atStart, scrollHeader != nil, model.sections.first?.id == id {
                proxy.scrollTo(GridTop.id, anchor: .top)
            } else {
                proxy.scrollTo(CellKey(section: id, index: 0, asset: section.assets?.first?.id), anchor: .top)
            }
        }
    }

    private func cell(_ s: Int, _ i: Int) -> some View {
        let asset = model.asset(s, i)
        return gridCell {
            AssetGridTile(model: model, asset: asset, rendition: thumbnailRendition(for: asset), fit: shownFit,
                          onDelete: onDelete, onTags: onTags)
        }
        .onAppear { model.cellAppeared(section: s, item: i) }
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        let ids = Array(model.selection)
        switch press.key {
        case .space:
            guard !ids.isEmpty else { return .ignored }
            MacQuickLook.shared.toggle(model.macOrderedSelection, ahead: model.quickLookAhead, session: session,
                                       onError: { model.lastError = $0 }, onArrow: quickLookArrow)
        case .return:
            guard let first = model.selectedItems.first else { return .ignored }
            model.open(first.id)
        case .delete, .deleteForward:
            guard !ids.isEmpty, press.modifiers.isDisjoint(with: [.shift, .option, .control]) else { return .ignored }
            delete(ids, command: press.modifiers.contains(.command))
        case .leftArrow, .rightArrow, .upArrow, .downArrow, .home, .end, .pageUp, .pageDown:
            guard let direction = Self.move(for: press.key, modifiers: press.modifiers) else { return .ignored }
            let extending = press.modifiers.contains(.shift)
            Task { await model.move(direction, extending: extending) }
        case .escape:
            model.selection = []
        default:
            if press.characters == "." && !ids.isEmpty {
                Task { await model.toggleFavorite(ids) }
            } else {
                return .ignored
            }
        }
        return .handled
    }
}

extension AssetGridView {
    /// The arrow keys move an item or a row; with Option, or Page Up and Page Down, a page; with Command, or Home
    /// and End, to the first or last item, as in Finder's lists. Command with left and right is left to the menus
    /// and the system.
    static func move(for key: KeyEquivalent, modifiers: EventModifiers) -> AssetGridModel.Move? {
        let command = modifiers.contains(.command), option = modifiers.contains(.option)
        // Control with these keys belongs to the system (Mission Control, Spaces).
        guard !modifiers.contains(.control), !(command && option) else { return nil }
        switch key {
        case .leftArrow: return command ? nil : .left
        case .rightArrow: return command ? nil : .right
        case .upArrow: return command ? .first : option ? .pageUp : .up
        case .downArrow: return command ? .last : option ? .pageDown : .down
        case .home: return .first
        case .end: return .last
        case .pageUp: return .pageUp
        case .pageDown: return .pageDown
        default: return nil
        }
    }

    /// Quick Look: an arrow key pressed in the panel moves the grid, which the panel then follows.
    private func quickLookArrow(_ event: NSEvent) -> Bool {
        let key: KeyEquivalent
        switch event.keyCode {
        case 123: key = .leftArrow
        case 124: key = .rightArrow
        case 125: key = .downArrow
        case 126: key = .upArrow
        case 115: key = .home
        case 119: key = .end
        case 116: key = .pageUp
        case 121: key = .pageDown
        default: return false
        }
        var modifiers: EventModifiers = []
        if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
        if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
        if event.modifierFlags.contains(.control) { modifiers.insert(.control) }
        guard let direction = Self.move(for: key, modifiers: modifiers) else { return false }
        let extending = event.modifierFlags.contains(.shift)
        Task { await model.move(direction, extending: extending) }
        return true
    }
}

/// An adaptive grid's column count: as many minimum-width items, with their spacing, as the width holds.
struct GridColumns: Equatable {
    let count: Int
    let width: CGFloat
    let spacing: CGFloat
    init(width: CGFloat, size: Double, spacing: CGFloat = 2) {
        count = max(1, Int((width + spacing) / (CGFloat(size) + spacing)))
        self.width = width
        self.spacing = spacing
    }

    /// A height and the heights of a row of square cells, which grow to share the width, and of a month header
    /// (`SectionHeader`: a headline in a capsule, about 47 points with their padding).
    var tileSide: CGFloat { max(0, (width - spacing * CGFloat(count - 1)) / CGFloat(count)) }

    func thumbnailRendition(for asset: AssetItem?, size: CGFloat, fit: Bool, scale: CGFloat,
                            surface: DisplayThumbnail.Surface) -> DisplayThumbnail {
        let width = tileSide > 0 ? min(tileSide, size * 1.8) : size
        let edge = max(1, width - (fit ? 10 : 0)) * scale
        return DisplayThumbnail(size: edge > 320 ? .preview : .thumbnail, pixelWidth: edge, pixelHeight: edge,
                                cropRatio: fit ? nil : asset?.ratio, surface: surface)
    }

    func page(height: CGFloat) -> AssetGridModel.PageMetrics {
        .init(height: height, row: tileSide + spacing, header: 47)
    }
}

/// The top of the grid's scroll view, for scrolling back to the page's header.
private enum GridTop { static let id = "grid-top" }

/// A cell: its photo once its month has loaded, so removing photos moves the others to their new places, as Photos
/// does; until then its place.
private struct CellKey: Hashable {
    let section: String
    let index: Int
    let asset: String?

    static func == (a: Self, b: Self) -> Bool {
        if let asset = a.asset { return asset == b.asset }
        return b.asset == nil && a.section == b.section && a.index == b.index
    }

    func hash(into hasher: inout Hasher) {
        if let asset { hasher.combine(asset) } else { hasher.combine(section); hasher.combine(index) }
    }
}

/// The cells in view, kept without redrawing the grid as it scrolls.
private final class VisibleCells {
    var keys: [CellKey] = []
    var prefetchBackwards = false
    var timelineViewport: TimelineViewport?

    /// The first cell in the grid's order.
    func first(in sections: [GridSection]) -> CellKey? {
        let shown = Set(keys.map(\.section))
        guard let section = sections.first(where: { shown.contains($0.id) }) else { return nil }
        return keys.filter { $0.section == section.id }.min { $0.index < $1.index }
    }
}

struct TimelineDateChip: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String

    var body: some View {
        TimelineDatePill(title: title, isCurrent: true)
            .traceMimmichFrame("timelineDate")
            .scaleEffect(reduceMotion ? 1 : TimelineDatePill.highlightedScale, anchor: .leading)
            .frame(height: MimmichChromeMetrics.compactPillHeight)
            .padding(.vertical, MimmichChromeMetrics.dateRowInset)
            .traceMimmichFrame("timelineDate.pinned", duringPush: true)
    }
}

struct SectionHeader: View {
    /// Albums: a chevron for groups that collapse.
    enum Disclosure { case expanded, collapsed }

    let title: String
    var disclosure: Disclosure?
    /// Albums and Places: how many items the group holds.
    var count: Int?

    var body: some View {
        HStack {
            HStack(spacing: 6) {
                if let disclosure {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(disclosure == .expanded ? 90 : 0))
                        .foregroundStyle(.secondary)
                }
                Text(title)
                if let count { Text(count, format: .number).foregroundStyle(.secondary).monospacedDigit() }
            }
                .font(.headline)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .adaptiveGlass(in: .capsule)
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}

struct AssetSelectionCanvas<Content: View>: View {
    let model: AssetGridModel
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear.containerRelativeFrame(.vertical).allowsHitTesting(false)
            content()
        }
        .frame(maxWidth: .infinity)
        .background {
            Color.clear.contentShape(Rectangle()).onTapGesture { model.selection = [] }
        }
    }
}

struct AssetGridTile: View {
    @Environment(LibrarySession.self) private var session
    let model: AssetGridModel
    let asset: AssetItem?
    let rendition: DisplayThumbnail
    let fit: Bool
    let onDelete: ([String]) -> Void
    let onTags: ([String], Bool) -> Void

    var body: some View {
        ThumbnailCell(asset: asset, isSelected: asset.map { model.selection.contains($0.id) } ?? false,
                      size: rendition.size, rendition: rendition, fit: fit, toggleFavorite: toggleFavorite,
                      interaction: GridThumbnailInteraction(asset: asset, model: model, client: session.client, menu: contextMenu(for:)))
            .overlay(alignment: .topLeading) {
                Group {
                    AssetsLargeFileBadge(asset: asset, source: model.source)
                    AssetsLocationBadge(asset: asset, source: model.source, arrangement: model.arrangement)
                }
                .allowsHitTesting(false)
            }
    }

    private var toggleFavorite: (() -> Void)? {
        guard let asset, model.canMutate([asset.id]) else { return nil }
        return {
            MimmichUITrace.action(.favorite, "toggle")
            Task { await model.toggleFavorite([asset.id]) }
        }
    }

    private func contextMenu(for asset: AssetItem) -> some View {
        let ids = model.selection.contains(asset.id) ? Array(model.selection) : [asset.id]
        return AssetActionsMenu(model: model, asset: asset, ids: ids, onDelete: onDelete, onTags: onTags)
    }
}

private struct GridThumbnailInteraction<MenuItems: View>: ViewModifier {
    let asset: AssetItem?
    let model: AssetGridModel
    let client: ImmichClient
    @ViewBuilder let menu: (AssetItem) -> MenuItems

    func body(content: Content) -> some View {
        if let asset {
            dragSource(content, for: asset)
                .accessibilityLabel(asset.date.map(ImmichDate.long) ?? String(localized: "Asset"))
                .traceMimmichElement(.thumbnail)
                .onTapGesture {
                    MimmichUITrace.action(.thumbnail, "select")
                    model.click(asset.id)
                }
                .simultaneousGesture(TapGesture(count: 2).onEnded {
                    MimmichUITrace.action(.thumbnail, "open")
                    model.open(asset.id)
                })
                .deferredContextMenu { menu(asset) }
        } else {
            content.allowsHitTesting(false)
        }
    }

    @ViewBuilder private func dragSource(_ content: Content, for asset: AssetItem) -> some View {
        if #available(macOS 26, *) {
            content.macOriginalContainerItem(model.macOriginalTransfer(asset.id, isVideo: asset.isVideo, client: client))
        } else {
            // Locked items can still be dragged out as files.
            let ids = model.selection.contains(asset.id) ? Array(model.selection) : [asset.id]
            let albumIDs = model.source == .locked ? nil : AlbumAssetTransfer(ids: ids)
            content.legacyAssetDrag(albumIDs: albumIDs, original: OriginalTransfer(id: asset.id, isVideo: asset.isVideo, client: client))
        }
    }
}

struct ThumbnailCell<Interaction: ViewModifier>: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.displayScale) private var displayScale
    @Environment(\.movingViewerAsset) private var movingAsset
    @Environment(\.mimmichBackdropRoute) private var backdropRoute
    let asset: AssetItem?
    let isSelected: Bool
    let size: ImmichClient.ThumbnailSize
    var rendition: DisplayThumbnail?
    /// The whole photo in its own shape, inside its square, instead of the square filled.
    var fit = false
    var toggleFavorite: (() -> Void)?
    let interaction: Interaction

    @AuditedBitmap(.grid) private var image: CGImage?
    @AuditedBitmap(.placeholder) private var placeholder: CGImage?
    @State private var imageID: String?
    @State private var failed = false
    @State private var isVisible = false
    @State private var hovering = false
    @State private var measuredRendition: DisplayThumbnail?

    /// One structure for both shapes, so switching between them animates: the photo's frame and crop change shape.
    var body: some View {
        let rendition = self.rendition ?? measuredRendition
        let needsMeasurement = self.rendition == nil
        let cropRatio = fit ? nil : asset?.ratio
        let corner: CGFloat = fit ? 6 : 0
        let sourceSize = size
        let scale = displayScale
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                // As Photos' Aspect Ratio grid: the photo fitted inside its square, with room around it.
                picture(corner: corner)
                    .aspectRatio(fit ? max(0.2, min(5, asset?.ratio ?? 1)) : 1, contentMode: .fit)
                    .contentShape(.rect(cornerRadius: corner))
                    .onHover { hovering = $0 }
                    .modifier(interaction)
                    .anchorPreference(key: ViewerFrameAnchors.self, value: .bounds) { anchor in
                        asset.map { [$0.id: anchor] } ?? [:]
                    }
                    .opacity(movingAsset != nil && movingAsset == asset?.id ? 0 : 1)
                    .padding(fit ? 5 : 0)
            }
            .onScrollVisibilityChange(threshold: 0.01) { isVisible = $0 }
            .onGeometryChange(for: DisplayThumbnail?.self) { geometry in
                guard needsMeasurement, geometry.size.width > 0, geometry.size.height > 0 else { return nil }
                return DisplayThumbnail(size: sourceSize, pixelWidth: geometry.size.width * scale,
                                        pixelHeight: geometry.size.height * scale, cropRatio: cropRatio)
            } action: { measuredRendition = $0 }
            .task(id: TaskKey(id: asset?.id, rendition: rendition, revision: session.metadata.imageRevision, visible: isVisible)) {
                await load(rendition)
            }
            .onDisappear { image = nil; placeholder = nil }
            .traceMimmichHeldImage(image, as: .grid)
    }

    /// The photo with its badges and selection, cropped to the shape it is given.
    private func picture(corner: CGFloat) -> some View {
        Rectangle()
            .fill(.quaternary.opacity(0.5))
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else if let placeholder {
                    Image(decorative: placeholder, scale: 1).resizable().scaledToFill()
                } else if failed {
                    Image(systemName: asset?.isVideo == true ? "video.slash" : "photo")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                }
            }
            .overlay(alignment: .topLeading) { favoriteBadge }
            .overlay(alignment: .topTrailing) { stackBadge }
            .overlay(alignment: .bottomLeading) { liveBadge }
            .overlay(alignment: .bottomTrailing) { videoBadge }
            .clipShape(.rect(cornerRadius: corner))
            .overlay {
                Group {
                    if isSelected {
                        // Fitted photos get Photos' ring just outside them; squares a frame and a tint.
                        RoundedRectangle(cornerRadius: fit ? corner + 3 : 0)
                            .strokeBorder(Color.accentColor, lineWidth: 3)
                            .padding(fit ? -4 : 0)
                        Color.accentColor.opacity(fit ? 0 : 0.12)
                    }
                }
                .allowsHitTesting(false)
            }
    }

    private struct TaskKey: Equatable {
        let id: String?
        let rendition: DisplayThumbnail?
        let revision: Int
        let visible: Bool
    }

    private func load(_ rendition: DisplayThumbnail?) async {
        failed = false
        if imageID != asset?.id {
            image = nil
            placeholder = nil
            imageID = asset?.id
        }
        guard isVisible, !Task.isCancelled, let id = asset?.id, let rendition else { return }
        let pipeline = session.pipeline
        let work = MimmichPerformanceTrace.startThumbnail(in: session.macWindow)
        if let cached = pipeline.cachedDisplayThumbnail(id, rendition: rendition) {
            let photos = backdropRoute == .library ? MimmichPerformanceTrace.startPhotosWork(in: session.macWindow) : nil
            image = cached
            MimmichPerformanceTrace.photosWorkFinished(photos, .imagePublish)
            MimmichPerformanceTrace.thumbnailDelivered(work, fromMemory: true)
            return
        }
        image = image ?? pipeline.cachedDisplayThumbnailForTransition(id) ?? pipeline.cachedThumbnail(id, size: .thumbnail)
        if image == nil, let hash = asset?.thumbhash {
            placeholder = ThumbHash.cachedImage(base64: hash)
            if placeholder == nil {
                let decoded = await ThumbHash.placeholder(base64: hash)
                guard !Task.isCancelled else { return }
                placeholder = decoded
            }
        }
        let loaded = await pipeline.displayThumbnail(id, rendition: rendition)
        guard !Task.isCancelled else { return }
        // Fades in over its placeholder when it arrives; from the cache it is just there.
        if let loaded {
            let photos = backdropRoute == .library ? MimmichPerformanceTrace.startPhotosWork(in: session.macWindow) : nil
            let animation: Animation? = backdropRoute == .library && MimmichPerformanceTrace.skipsPhotosImageFade ? nil : .easeOut(duration: 0.2)
            withAnimation(animation) { image = loaded; placeholder = nil }
            MimmichPerformanceTrace.photosWorkFinished(photos, .imagePublish)
            MimmichPerformanceTrace.thumbnailDelivered(work, fromMemory: false)
        } else if image == nil {
            failed = true
        }
    }

    @ViewBuilder
    private var favoriteBadge: some View {
        if let asset, asset.isFavorite || (hovering && toggleFavorite != nil) {
            if let toggleFavorite {
                Button(action: toggleFavorite) {
                    badgeIcon(asset.isFavorite ? "heart.fill" : "heart")
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(asset.isFavorite ? "Remove from Favorites" : "Add to Favorites")
                .padding(2)
            } else {
                badgeIcon("heart.fill").padding(8).allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder private var stackBadge: some View {
        if let count = asset?.stackCount {
            HStack(spacing: 4) {
                Text(count.formatted()).monospacedDigit()
                badgeIcon("square.stack.3d.up.fill")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.8), radius: 2)
            .padding(8)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder private var liveBadge: some View {
        if asset?.livePhotoVideoID != nil {
            badgeIcon("livephoto").padding(8).allowsHitTesting(false)
        }
    }

    @ViewBuilder private var videoBadge: some View {
        if let asset, asset.isVideo {
            HStack(spacing: 4) {
                badgeIcon("play.fill")
                if let duration = asset.durationMS {
                    Text(Duration.formatMilliseconds(duration)).monospacedDigit()
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.8), radius: 2)
            .padding(8)
            .allowsHitTesting(false)
        }
    }

    private func badgeIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.8), radius: 2)
    }
}

extension ThumbnailCell where Interaction == EmptyModifier {
    init(asset: AssetItem?, isSelected: Bool, size: ImmichClient.ThumbnailSize, rendition: DisplayThumbnail? = nil) {
        self.init(asset: asset, isSelected: isSelected, size: size, rendition: rendition, interaction: EmptyModifier())
    }
}

/// Shared by the grid and the opened photo; callers choose the target IDs.
struct AssetActionsMenu: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.viewerContext) private var viewer
    @AppStorage("showInspector") private var showInspector = false
    @AppStorage(CrosslinkSettings.webLinksKey) private var webLinks = true
    let model: AssetGridModel
    let asset: AssetItem
    let ids: [String]
    let onDelete: ([String]) -> Void
    let onTags: ([String], Bool) -> Void
    var includesQuickActions = true

    var body: some View {
        if includesQuickActions {
            quickActions
            Divider()
        }
        organizeActions
        if (model.source == .trash && !model.isTrashPreview) || model.canMutate(ids) {
            Divider()
            moveActions
        }
    }

    private var link: Crosslink.Item { .asset(asset.id, model.source.crosslinkContext) }

    @ViewBuilder private var quickActions: some View {
        Button {
            if model.viewerID == nil { model.selection = [asset.id] }
            showInspector = true
        } label: { Label("Info", systemImage: "info.circle") }
        if model.canMutate(ids), model.source != .trash {
            Button { Task { await model.setFavorite(ids, !asset.isFavorite) } } label: {
                Label(asset.isFavorite ? "Unfavorite" : "Favorite", systemImage: asset.isFavorite ? "heart.slash" : "heart")
            }
        }
        if ids.count == 1, let viewer {
            Menu {
                if !asset.isVideo {
                    Button("Copy Image") { viewer.copy(assetID: asset.id) }
                    Button("Copy Original Image") { viewer.copy(assetID: asset.id, original: true) }
                }
                Button("Copy as File") { viewer.copy(assetID: asset.id, asFile: true) }
                if webLinks, model.source != .locked, model.source != .trash {
                    Button("Copy Immich Link") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Crosslink.webAddress(link, server: session.client.serverURL.absoluteString), forType: .string)
                    }
                }
            } label: { Label("Copy", systemImage: "document.on.document") }
        }
        if model.source != .locked, model.source != .trash {
            SharingMenu(assetIDs: ids, allowPublicLinks: model.canMutate(ids))
        }
    }

    @ViewBuilder private var organizeActions: some View {
        if includesQuickActions, model.viewerID == nil, ids.count == 1 {
            Button { model.open(asset.id) } label: { Label("Open", systemImage: "arrow.up.left.and.arrow.down.right") }
        }
        if model.source != .locked, model.source != .trash, ids.count == 1 {
            Menu {
                ViewerContextMenu(model: model, asset: asset)
                CrosslinkMenuItems(item: link, includeCopy: false)
            } label: { Label("Show In", systemImage: "arrow.up.right.square") }
        }
        if model.source != .trash {
            if model.canMutate(ids) {
                if model.source != .locked {
                    AlbumSelectionMenu(session: session, model: model, ids: ids)
                    ExploreTagsMenu(onTags: { onTags(ids, $0) })
                }
                Menu {
                    MetadataMenuItems(ids: ids, canEditImage: !asset.isVideo && asset.livePhotoVideoID == nil)
                    AssetsContextMenu(model: model, ids: [asset.id] + ids.filter { $0 != asset.id })
                } label: { Label("Edit", systemImage: "slider.horizontal.3") }
                .disabled(session.metadata.busy)
            }
            Button {
                MacQuickLook.shared.toggle(ids, session: session, onError: { model.lastError = $0 })
            } label: { Label("Quick Look", systemImage: "eye") }
            AssetsExportMenu(ids: ids)
        }
    }

    @ViewBuilder private var moveActions: some View {
        if model.source == .locked {
            Button { Task { await model.removeFromLockedFolder(ids) } } label: { Label("Remove from Locked Folder", systemImage: "lock.open") }
            Button(role: .destructive) { onDelete(ids) } label: { Label("Delete Permanently…", systemImage: "trash") }
        } else if model.source == .trash {
            Button { Task { await model.restore(ids) } } label: { Label("Restore", systemImage: "arrow.uturn.backward") }
                .disabled(!model.canDelete(ids))
            Button(role: .destructive) { onDelete(ids) } label: { Label("Delete Permanently…", systemImage: "trash") }
                .disabled(!model.canDelete(ids))
        } else {
            let archived = model.source == .archive
            Button { Task { await model.setArchived(ids, !archived) } } label: {
                Label(archived ? "Unarchive" : "Archive", systemImage: "archivebox")
            }
            Button { Task { await model.moveToLockedFolder(ids) } } label: { Label("Move to Locked Folder", systemImage: "lock") }
            Button(role: .destructive) { onDelete(ids) } label: {
                Label(session.features.trash ? "Move to Trash…" : "Delete Permanently…", systemImage: "trash")
            }
        }
    }
}
