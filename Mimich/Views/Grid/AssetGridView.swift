import SwiftUI

extension EnvironmentValues {
    @Entry var mimichTimelineLeadingControl: AnyView?
    @Entry var mimichTimelineColumns: GridColumns?
}

enum GridMetrics {
    static let defaultSize = 150.0
    static let minimumSize = 56.0
    static let maximumSize = 420.0
    static let tileInset = MimichChromeMetrics.catalogSideInset
    static let tileSpacing: CGFloat = 6
    static let thumbnailSizeKey = "gridThumbnailSize"
    /// Square photos (false) or the Aspect Ratio grid (true), as Photos' toggle.
    static let aspectRatioKey = "gridAspectRatio"
    static func tileColumn(size: CGFloat, spacing: CGFloat = tileSpacing) -> GridItem {
        GridItem(.adaptive(minimum: size, maximum: size * 1.8), spacing: spacing)
    }

    struct ColumnZoom {
        enum Step { case zoomIn, zoomOut }

        let viewportWidth: CGFloat
        var spacing: CGFloat = tileSpacing

        private var gridWidth: CGFloat { max(0, viewportWidth - tileInset * 2) }

        var columnRange: ClosedRange<Int> { columns(at: maximumSize)...columns(at: minimumSize) }

        func columns(at size: Double) -> Int {
            layout(at: size).count
        }

        func layout(at size: Double, withRail: Bool = false) -> GridColumns {
            // The rail includes the grid's existing trailing margin.
            let extra = withRail ? TimelineRailStops.extraWidth(beyond: tileInset) : 0
            return GridColumns(width: gridWidth, size: size, spacing: spacing, reserving: extra)
        }

        func size(forColumns count: Int) -> Double {
            // Use the middle of the column's range to stay clear of the layout's rounding boundaries.
            let size = (gridWidth + spacing) / (CGFloat(count) + 0.5) - spacing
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

/// Resolves the grid model for a source and hosts the grid, viewer and toolbar.
struct AssetGridContainer<Header: View>: View {
    @Environment(LibrarySession.self) private var session
    let source: GridSource
    let title: String
    let header: Header
    /// The header scrolls away with the photos, as an album's or a person's title does, instead of staying above them.
    var headerScrolls = false

    init(source: GridSource, title: String, headerScrolls: Bool = false, @ViewBuilder header: () -> Header) {
        self.source = source
        self.title = title
        self.headerScrolls = headerScrolls
        self.header = header()
    }

    // The route fixes the geographic area. Clearing filters in Map Photos
    // updates this grid and the map underneath it without pushing a new page.
    private var currentSource: GridSource {
        guard case .explore(.map(let area)) = source else { return source }
        return .explore(.map(ExploreMapFilters.forWindow(session).query(bbox: area.bbox)))
    }

    var body: some View {
        let current = currentSource
        AssetGridHost(model: session.gridModel(for: current), title: title, header: header, headerScrolls: headerScrolls)
            .id(current)
    }
}

extension AssetGridContainer where Header == EmptyView {
    init(source: GridSource, title: String) {
        self.init(source: source, title: title) { EmptyView() }
    }
}

struct AssetGridHost<Header: View>: View {
    @Environment(\.browsePreview) private var browsePreview
    @Environment(\.mimichCardDetailInteractive) private var cardInteractive
    @Environment(LibrarySession.self) private var session
    @Environment(PageNavigation.self) private var navigation: PageNavigation?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mimichBackdropRoute) private var backdropRoute
    @Environment(\.mimichPrimaryChromeHeight) private var primaryChromeHeight
    @Environment(\.mimichTimelineChromeTop) private var timelineChromeTop
    @Environment(\.mimichWindowToolbarInset) private var windowToolbarInset
    @Environment(\.mimichTimelineLeadingControl) private var timelineLeadingControl
    @Environment(\.mimichNativePrimaryToolbar) private var usesNativeToolbar
    @Environment(\.mimichWindowWidth) private var windowWidth
    @Environment(\.toolbarCompact) private var toolbarCompact
    @Bindable var model: AssetGridModel
    let title: String
    let header: Header
    var headerScrolls = false
    var hasSearchHeader = false
    var externalTileFrames: [String: CGRect]?
    var externalPull: Binding<ViewerPull>?
    var prepareExternalReturn: ((String) async -> Void)?
    var externalFlightDidChange: ((String?) -> Void)?
    var previewClosed: (() -> Void)?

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
    @State private var sphereID: String?
    @State private var utilities = AssetsUtilities()
    @State private var viewerFrames: ViewerFrames?
    @State private var previewID: String?
    @State private var previewOrigin: CGRect?
    @State private var localPull = ViewerPull()
    private var pull: Binding<ViewerPull> { externalPull ?? $localPull }
    @State private var presentedAssetID: String?
    @State private var flight: ViewerFlight?
    @State private var flightFitted = false
    @State private var flightAnimation = UUID()
    @State private var preparingReturn: Task<Void, Never>?
    @State private var timelineRail = MimichTimelineRailLayout()
    @State private var contentOpacity = 1.0
    @State private var viewportWidth: CGFloat = 0

    private var columnZoom: GridMetrics.ColumnZoom { .init(viewportWidth: viewportWidth) }

    // The source grid stays mounted for the return flight. Only the front grid owns commands and sheets.
    private var coveredByPreview: Bool { browsePreview?.wrappedValue != nil }

    private var viewerItem: AssetItem? {
        model.viewerID.flatMap { id in model.item(id) ?? (session.metadata.viewerSnapshot?.id == id ? session.metadata.viewerSnapshot : nil) }
    }

    // Keep the source hidden while a pull reveals the grid and through the return flight.
    private var movingAssetID: String? { flight?.assetID ?? model.viewerID ?? previewID }

    // Keep the same filmstrip mounted for the return, without keeping the viewer open.
    private var returningItem: AssetItem? {
        guard model.viewerID == nil, let flight, flight.returning else { return nil }
        return model.item(flight.assetID)
    }

    // Search keeps a single, stationary header above its landing page and results.
    private var gridToolbarInset: CGFloat? { hasSearchHeader ? nil : windowToolbarInset }

    private var usesInlineToolbar: Bool {
        model.source == .library || model.source == .videos || hasSearchHeader || externalTileFrames != nil
    }

    private var usesTitlebarTimelineControls: Bool {
        usesNativeToolbar && timelineChromeTop != nil
    }

    // Library pages start with a fixed title. A timeline opened as a window
    // detail or from a place card still carries its heading up as it scrolls.
    private var fixedToolbarTitle: CatalogTitle? {
        guard usesTitlebarTimelineControls, !usesInlineToolbar, !headerScrolls,
              backdropRoute?.isWindowPageDetail != true, cardInteractive == nil else { return nil }
        return CatalogTitle(name: title, expandedSearchWidth: nil)
    }

    private var usesAlbumToolbar: Bool { usesNativeToolbar && model.source.albumID != nil }
    private var usesToolbarViewOptions: Bool { usesTitlebarTimelineControls || usesAlbumToolbar }

    private var supportsDateAdded: Bool { session.services.catalog != nil || GridArrangement.supportsDateAdded(session.version) }

    private var timelineControlsTop: CGFloat? { timelineChromeTop.map { $0 + primaryChromeHeight } }

    private var viewerTopInset: CGFloat { timelineChromeTop ?? ((windowToolbarInset ?? 0) - primaryChromeHeight) }

    private var timelineContentMargin: CGFloat {
        timelineControlsTop.map { $0 + MimichChromeMetrics.secondaryRowHeight } ?? 0
    }

    private var timelineDateMargin: CGFloat {
        guard usesTitlebarTimelineControls, let timelineControlsTop else { return timelineContentMargin }
        if fixedToolbarTitle != nil, !model.showsSectionHeaders {
            return timelineControlsTop + MimichChromeMetrics.catalogTopInset
        }
        return timelineControlsTop + MimichChromeMetrics.secondaryPillTopInset - MimichChromeMetrics.dateRowInset
    }

    private var stage: some View {
        // Keep the return target in place while the viewer temporarily hides the rail.
        let railSections = model.timelineRailSections
        let hasRail = externalTileFrames == nil && model.showsSectionHeaders && railSections.contains {
            TimelineRailStops.sectionDate($0.id, count: $0.count) != nil
        }
        return ZStack {
            GeometryReader { viewport in
                Group {
                    if externalTileFrames != nil {
                        Color.clear
                    } else {
                        // The album activity panel can narrow the grid independently of the window.
                        let albumWidth = usesAlbumToolbar ? viewport.size.width : nil
                        AssetGridView(model: model, onDelete: requestDelete, onTags: requestTagChange,
                                      onRemove: requestRemoval, scrollHeader: scrollingHeader,
                                      viewport: viewport.size, topContentMargin: timelineDateMargin,
                                      timelineRail: hasRail ? timelineRail : nil,
                                      timelineViewportWidth: usesTitlebarTimelineControls ? windowWidth : albumWidth)
                            .timelineTitleOverlay(title, showsHelp: model.viewerID == nil && cardInteractive != false)
                    }
                }
                .mimichSecondaryPage(model.timelineMode, enabled: model.source.supportsDateGrouping)
            }
            .opacity(pull.wrappedValue.sourceOpacity(covered: model.viewerID != nil, resting: contentOpacity))
            .allowsHitTesting(model.viewerID == nil && previewID == nil)
            .accessibilityHidden(model.viewerID != nil || previewID != nil)
            .environment(\.gridAssetPreview, $previewID)
            .environment(\.movingViewerAsset, movingAssetID)
            .transformEnvironment(\.mimichHoverSuppressed) { $0 = $0 || movingAssetID != nil }
            if let item = viewerItem ?? returningItem {
                AssetViewer(model: model, item: item, playLive: $playLive, sphereID: $sphereID, onDelete: requestDelete, onTags: requestTagChange,
                            onRemove: requestRemoval, zoomRequest: photoZoom, onZoom: zoomPhoto,
                            faces: faceNamesShown ? photoFaces.boxes(for: item.id) : [],
                            closeAction: closeInlineViewer, manageFaces: canShowFaces ? { showingFaceList = true } : nil,
                            pull: pull,
                            showsMedia: presentedAssetID != nil && flight == nil,
                            flyingSphere: flight?.sphereTile != nil,
                            showsControls: flight == nil ? presentedAssetID != nil : flightFitted)
                    .environment(\.sphereFlightTile, flightFitted ? nil : flight?.sphereTile)
                    .padding(.top, viewerTopInset)
                    .ignoresSafeArea(.container, edges: windowToolbarInset == nil ? [] : .top)
                    .traceMimichFrame("viewer")
                    .transition(.identity)
            }
        }
        .simultaneousGesture(MagnifyGesture().onEnded { changeDetail($0.magnification) },
                             isEnabled: model.source.supportsDateGrouping && model.viewerID == nil && externalTileFrames == nil)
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
                    if let flight {
                        let thumbnail = flight.fromPreview || externalTileFrames != nil ? nil :
                            model.item(flight.assetID).map { transitionThumbnail($0, fallback: flight.image) }
                        ViewerFlightImage(flight: flight, fitted: flightFitted, thumbnail: thumbnail)
                    }
                }
                .allowsHitTesting(false)
                .onChange(of: frames, initial: true) { _, frames in updateViewerFrames(frames) }
            }
        }
        .mimichSlidingPageContent(timelineChromeTop != nil || hasSearchHeader)
        .overlay(alignment: .trailing) {
            if model.viewerID == nil, hasRail {
                MimichDateRail(sections: railSections,
                                current: model.visibleSectionID,
                                layout: timelineRail, dateControlMargin: timelineDateMargin) { stop in
                    model.timelineJump = .init(section: stop.section, atStart: stop.isStart)
                }
                .mimichPageControlsHandoff()
            }
        }
        .modifier(MimichNavigationInset(overlayTop: timelineControlsTop, fadesControls: !usesTitlebarTimelineControls) {
            if model.viewerID == nil, model.source != .locked, !hasSearchHeader, externalTileFrames == nil,
               !usesToolbarViewOptions || model.source.supportsDateGrouping {
                timelineControls
            }
        })
        .overlayPreferenceValue(ViewerFrameAnchors.self) { anchors in
            if let id = previewID, let asset = model.item(id), let anchor = anchors[id] {
                GeometryReader { proxy in
                    GridAssetPreview(asset: asset, tile: proxy[anchor], thumbnail: transitionThumbnail(asset),
                                     topInset: max(0, timelineControlsTop ?? windowToolbarInset ?? 0)) { frame in
                        previewOrigin = frame
                        model.open(id)
                    } dismiss: {
                        if previewID == id { clearPreview() }
                    }
                    .id(id)
                }
            } else if let id = previewID {
                // A reload or a layout change can remove the source while the popup is open.
                Color.clear.allowsHitTesting(false).task(id: id) {
                    if previewID == id { clearPreview() }
                }
            }
        }
        .onChange(of: navigation?.displayedItem) { clearPreview() }
    }

    private func clearPreview() {
        previewID = nil
        previewOrigin = nil
    }

    private func transitionThumbnail(_ asset: AssetItem, fallback: CGImage? = nil) -> ThumbnailPicture {
        ThumbnailPicture.transition(asset, model: model, pipeline: session.pipeline, fit: aspectRatio, fallback: fallback)
    }

    private var timelineControls: some View {
        ZStack {
            if model.source.supportsDateGrouping {
                MimichTimelineGrouping(current: model.timelineMode, usesPageCapsule: usesTitlebarTimelineControls,
                                         select: { changeMode($0) })
                    .dockMimichSecondaryBar()
                    .traceMimichFrame("timelineGrouping", duringPush: true)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: MimichChromeMetrics.compactPillHeight)
        .overlay(alignment: .leading) {
            if model.source == .library && !usesTitlebarTimelineControls {
                MimichPhotosScope(height: MimichChromeMetrics.compactPillHeight, supportsDateAdded: supportsDateAdded,
                                  browsing: session.browsing)
            }
        }
        .overlay(alignment: .trailing) {
            if !usesToolbarViewOptions { timelineOptions(height: MimichChromeMetrics.compactPillHeight) }
        }
        .padding(.horizontal, MimichChromeMetrics.windowSideInset)
        .frame(height: MimichChromeMetrics.secondaryRowHeight)
    }

    private func timelineOptions(height: CGFloat, width: CGFloat? = nil) -> some View {
        let available = MimichChromeMetrics.pageActionWidth(windowWidth: windowWidth)
        let selected = model.source.supportsDateGrouping && !model.selection.isEmpty
        let buttonWidth = width ?? (selected ? min(height, floor((available - 2 * MimichChromeMetrics.toolbarButtonSpacing) / 3)) : height)
        return MimichTimelineViewOptions(model: model, scope: .timeline(model, in: session), supportsDateAdded: supportsDateAdded,
                                   showsUtilities: usesTitlebarTimelineControls && session.services.catalog == nil, utilities: utilities,
                                   onDelete: requestDelete, onTags: requestTagChange,
                                   height: height, width: buttonWidth, columnZoom: columnZoom)
            .modifier(GridInfoTool(model: model, width: buttonWidth, height: height))
    }

    private func requestTagChange(_ ids: [String], _ removing: Bool) {
        guard model.canMutate(ids) else { return }
        tagRequest = ExploreTagRequest(ids: ids, removing: removing)
    }

    @ViewBuilder private var stageWithWindowToolbar: some View {
        if usesInlineToolbar || usesTitlebarTimelineControls {
            let showsSelectionActions = model.source.supportsDateGrouping && !model.selection.isEmpty
            stage
                .mimichPageToolbar(enabled: usesTitlebarTimelineControls && externalTileFrames == nil,
                                    showsLeading: model.source != .videos,
                                    actionAppearance: showsSelectionActions || model.currentAssetID != nil ? nil : .timelineOptions,
                                    catalogTitle: fixedToolbarTitle) {
                    if model.source == .library {
                        MimichPhotosScope(height: MimichChromeMetrics.primaryPillHeight, supportsDateAdded: supportsDateAdded,
                                          browsing: session.browsing)
                    } else {
                        timelineSelectionTools
                            .traceMimichFrame("timelineSelection", duringPush: true)
                    }
                } actions: {
                    timelineOptions(height: MimichChromeMetrics.primaryPillHeight)
                        .id(model.source)
                }
        } else if usesAlbumToolbar {
            stage.mimichPageToolbar {
                timelineSelectionTools
            }
        } else {
            stage
                .navigationTitle(viewerItem?.date.map { Text(ImmichDate.day($0)) } ?? Text(verbatim: headerNamesPage ? "" : title))
                .navigationSubtitle(headerNamesPage && viewerItem == nil ? "" : subtitle)
                .toolbar(id: mimichWindowToolbarID) { toolbar }
        }
    }

    private var selectionControlWidth: CGFloat {
        if usesAlbumToolbar || (toolbarCompact && fixedToolbarTitle != nil) {
            return MimichChromeMetrics.albumControlWidth(windowWidth: windowWidth)
        }
        return MimichChromeMetrics.primaryControlHeight
    }

    private var timelineSelectionTools: some View {
        let ids = Array(model.selection)
        return MimichToolbarButtonGroup {
            if let timelineLeadingControl { timelineLeadingControl }
            if model.source == .trash {
                restoreButton(ids, compact: true)
            } else if !model.source.isPartner {
                rotateButton(ids, compact: true)
            }
            if model.source == .geolocation { assignLocationButton(ids, compact: true) }
            downloadButton(ids, compact: true)
            if model.source == .trash { deleteButton(ids, compact: true) }
            if usesAlbumToolbar { timelineOptions(height: MimichChromeMetrics.primaryControlHeight, width: selectionControlWidth) }
        }
    }

    private var configuredStage: some View {
        stageWithWindowToolbar
        .mimichBackdropSelection(model.backdropAssetID, in: backdropRoute)
        .preference(key: MimichViewerRoutes.self, value: Set([viewerItem == nil ? nil : backdropRoute].compactMap { $0 }))
        .modifier(MetadataHost(model: model, presentsSheets: !coveredByPreview)) // Metadata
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
        .sharingPresentation(enabled: !coveredByPreview) // Sharing
        .modifier(AssetsGridUtilities(model: model, utilities: utilities))
        .gridHeader(header, shown: !headerScrolls && viewerItem == nil)
        .safeAreaPadding(.top, gridToolbarInset ?? 0)
        .ignoresSafeArea(.container, edges: gridToolbarInset != nil || (cardInteractive != nil && timelineChromeTop == 0) ? .top : [])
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
        .focusedSceneValue(\.gridModel, coveredByPreview || previewID != nil ? nil : model)
        .focusedSceneValue(\.gridColumnZoom, viewportWidth > 0 && externalTileFrames == nil ? columnZoom : nil)
        .focusedSceneValue(\.faceNamesAvailable, canShowFaces ? true : nil)
        .focusedSceneValue(\.photoZoom, viewerItem?.isVideo == false ? PhotoZoomAction(zoom: zoomPhoto) : nil)
        // The open photo's faces, while its face names are shown.
        .task(id: canShowFaces && faceNamesShown ? viewerItem?.id : nil) {
            if canShowFaces && faceNamesShown, let id = viewerItem?.id { await photoFaces.load(id, session: session) }
        }
        .modifier(PhotoFacesSheets(faces: photoFaces, assetID: canShowFaces ? viewerItem?.id : nil, showingList: $showingFaceList))
        .focusedSceneValue(\.libraryMode, model.source.supportsDateGrouping && externalTileFrames == nil
            ? Binding(get: { model.timelineMode }, set: { changeMode($0) }) : nil)
        .selectAllTarget(model)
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
            // The live camera stays mounted until the returning thumbnail covers it.
            if id != nil || flight?.sphereTile == nil { sphereID = nil }
            MimichLayoutLog.event("viewer presented=\(id != nil)")
            MimichUITrace.state(.viewer, "presented", id != nil)
            playLive = false
            if id != nil || flight == nil { pull.wrappedValue = ViewerPull() }
            if let flight, id != flight.assetID, !(id == nil && flight.returning) {
                flightAnimation = UUID()
                self.flight = nil
            }
            if id == nil {
                preparingReturn?.cancel()
                preparingReturn = nil
                presentedAssetID = nil
                if flight == nil { previewClosed?() }
            }
        }
        .onChange(of: movingAssetID, initial: true) { _, id in externalFlightDidChange?(id) }
        .onChange(of: flight != nil) { _, moving in model.indexTransition = moving }
        .onDisappear { model.indexTransition = false }
        .onDisappear { clearPreview(); model.infoAnchor = nil; preparingReturn?.cancel(); externalFlightDidChange?(nil) }
        .modifier(ViewerIntegration(model: model, active: !coveredByPreview))
    }

    private var scrollingHeader: AnyView? {
        if model.source == .library, model.arrangement?.show != .favorites,
           model.arrangement?.sortBy != .dateAdded {
            // The date chip shares the controls row. Only a populated Memories strip needs to clear it.
            return AnyView(MimichMemoriesRow(timeline: model, topInset: timelineContentMargin - timelineDateMargin))
        }
        if headerScrolls { return AnyView(header) }
        guard usesTitlebarTimelineControls, !usesInlineToolbar, fixedToolbarTitle == nil else { return nil }
        return AnyView(TimelineHeading(title: title).padding(.top, 16))
    }

    private func changeMode(_ mode: LibraryMode) {
        guard mode != model.timelineMode else { return }
        MimichUITrace.action(.timelineGrouping, "change")
        model.changeTimelineMode(mode)
    }

    private func changeDetail(_ magnification: CGFloat) {
        let modes = LibraryMode.allCases
        guard magnification > 1.24 || magnification < 0.78,
              let index = modes.firstIndex(of: model.timelineMode) else { return }
        let next = index + (magnification > 1 ? -1 : 1)
        guard modes.indices.contains(next) else { return }
        changeMode(modes[next])
    }

    private func updateViewerFrames(_ frames: ViewerFrames) {
        viewerFrames = frames
        guard let id = frames.assetID, let stage = frames.stage, stage.width > 0, stage.height > 0 else { return }
        // Give AVKit a visible destination before it animates the video back from PiP.
        // A simultaneous flight from the grid would show a second copy of the asset.
        if let pip = session.pictureInPicture, pip.restoring, pip.assetID == id {
            guard presentedAssetID != id else { return }
            flightAnimation = UUID()
            flight = nil
            clearPreview()
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) {
                presentedAssetID = id
            } completion: {
                pip.viewerDidAppear()
            }
            return
        }
        let opening = presentedAssetID == nil
        presentedAssetID = id
        if opening {
            if let flight = makeFlight(id: id, frames: frames, returning: false) { beginFlight(flight) }
            clearPreview()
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
        guard !reduceMotion, frames.assetID == id, let item = model.item(id), let tile = frames.tile,
              let stage = frames.stage, tile.width > 0, tile.height > 0, tile.intersects(stage) else { return nil }
        let source = returning ? pull.wrappedValue.frame(in: stage) : stage
        let sphere = returning ? sphereID == id : item.projection.isCandidate
        let globe = sphere && item.showsGlobe && previewID != id
            ? session.pipeline.cachedDisplayThumbnailForTransition(id, surface: .globe) : nil
        guard let image = globe ?? session.pipeline.viewerPreview(id) else { return nil }
        return ViewerFlight(assetID: id, image: image, tile: tile, stage: source, returning: returning,
                            sphereStageOrigin: sphere ? stage.origin : nil,
                            previewOrigin: previewID == id ? previewOrigin : nil)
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
        withAnimation(.thumbnailFlight(duration: fitted ? 0.30 : 0.24), completionCriteria: .removed) {
            if !fitted { pull.wrappedValue = ViewerPull() }
            flightFitted = fitted
        } completion: {
            guard flightAnimation == animationID else { return }
            flight = nil
            if model.viewerID == nil {
                sphereID = nil
                previewClosed?()
            }
        }
    }

    /// The page's header shows its name while it is in view, so the toolbar leaves it out until it scrolls away.
    private var headerNamesPage: Bool { headerScrolls && model.headerInView && model.viewerID == nil }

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
        session.services.catalog == nil && viewerItem?.isVideo == false && session.features.facialRecognition && photoFaces.supported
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
        .disabled(columnZoom.steppedSize(.zoomOut, from: thumbnailSize) == thumbnailSize)
    }

    private var zoomInButton: some View {
        Button { thumbnailSize = columnZoom.steppedSize(.zoomIn, from: thumbnailSize) } label: {
            Label("Zoom In", systemImage: "plus")
        }
        .disabled(columnZoom.steppedSize(.zoomIn, from: thumbnailSize) == thumbnailSize)
    }

    /// Grouped as Photos groups its toolbar: the grid's size, then its shape and what it shows, then what to do with
    /// the selection. Customize Toolbar… rearranges it; Delete is there to add, and otherwise ⌘⌫ and the context menu.
    /// Every toolbar in the window must be customizable, or none of it is.
    @ToolbarContentBuilder
    private var toolbar: some CustomizableToolbarContent {
        let ids = model.viewerID.map { [$0] } ?? Array(model.selection)
        if model.viewerID == nil {
            if model.source == .locked {
                if model.currentAssetID != nil {
                    ToolbarItem(id: "assetInfo") { AssetInfoButton(model: model) }
                        .customizationBehavior(.disabled)
                }
                ToolbarItem(id: "zoomOut") { zoomOutButton }
                ToolbarItem(id: "zoomIn") { zoomInButton }
                ToolbarItem(id: "aspectRatio") { aspectRatioButton }
            }
            if AssetsUtilitiesMenu.hasItems(for: model.source) {
                ToolbarItem(id: "utilities") { AssetsUtilitiesMenu(model: model, utilities: utilities) }
            }
        }
        if #available(macOS 26, *) { ToolbarSpacer(.fixed) }

        if model.source == .trash {
            ToolbarItem(id: "restore") {
                restoreButton(ids)
            }
        } else if !model.source.isPartner {
            ToolbarItem(id: "rotate") { rotateButton(ids) }
        }
        if model.source == .geolocation {
            // The page is for this, so the button is always there.
            ToolbarItem(id: "assignLocationPage") { assignLocationButton(ids) }
                .customizationBehavior(.disabled)
        } else if AssetsUtilitiesMenu.supportsLocation(model.source) {
            ToolbarItem(id: "assignLocation", showsByDefault: false) { assignLocationButton(ids) }
        }
        ToolbarItem(id: "download") {
            downloadButton(ids)
        }
        if !model.source.isPartner {
            // Recently Deleted keeps its button: there it deletes for good.
            ToolbarItem(id: model.source == .trash ? "deletePermanently" : "delete", showsByDefault: model.source == .trash) {
                deleteButton(ids)
            }
        }
        SearchToolbarItem()
    }

    /// Assign Location… for the selection, as in the Image menu and the More menu.
    private func assignLocationButton(_ ids: [String], compact: Bool = false) -> some View {
        Button { session.metadata.present(.location, ids: ids.sorted()) } label: {
            toolbarActionLabel("Assign Location…", symbol: MimichSymbol.location, compact: compact)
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

    private func downloadButton(_ ids: [String], compact: Bool = false) -> some View {
        let original = model.source == .locked || model.source == .trash
        return Button {
            if original { Exporter.exportOriginals(ids, from: model, session: session) }
            else { DownloadOptions.download(ids.compactMap(model.item), from: model, session: session) }
        } label: {
            toolbarActionLabel("Download", symbol: "arrow.down.to.line", compact: compact)
        }
        .disabled(ids.isEmpty || session.services.catalog != nil)
        .help(original ? "Export Unmodified Original…" : "Download using the settings in Storage")
    }

    /// Photos' Rotate: to the left, or to the right with Option.
    private func rotateButton(_ ids: [String], compact: Bool = false) -> some View {
        let id = ids.count == 1 ? ids.first : nil
        let canRotate = id.map { session.metadata.imageEligibility[$0] == true } == true
            && !session.metadata.unavailableEdits && session.version?.supportsMetadataEdits == true && model.canMutate(ids)
        return Button {
            guard let id else { return }
            let clockwise = NSEvent.modifierFlags.contains(.option)
            Task { await session.metadata.rotate(id, clockwise: clockwise, session: session) }
        } label: {
            toolbarActionLabel("Rotate", symbol: "rotate.left", compact: compact)
        }
        .disabled(!canRotate)
        .help("Rotate left, or right with Option")
    }

    @ViewBuilder private func toolbarActionLabel(_ title: LocalizedStringKey, symbol: String, compact: Bool) -> some View {
        if compact {
            Label(title, systemImage: symbol).labelStyle(.iconOnly).mimichIcon(.toolbar)
                .frame(width: selectionControlWidth, height: MimichChromeMetrics.primaryControlHeight)
                .contentShape(Circle())
        } else {
            Label(title, systemImage: symbol)
        }
    }
}

struct AssetGridView: View {
    @Environment(\.gridAssetPreview) private var gridPreview
    @Environment(\.mimichCardDetailInteractive) private var cardInteractive
    @Environment(LibrarySession.self) private var session
    @Environment(\.displayScale) private var displayScale
    @Environment(PageNavigation.self) private var navigation: PageNavigation?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.mimichBackdropRoute) private var backdropRoute
    @Environment(\.mimichSearchFieldExpanded) private var searchFieldExpanded
    @Environment(\.mimichPagePushInProgress) private var pagePushInProgress
    @Bindable var model: AssetGridModel
    let onDelete: ([String]) -> Void
    let onTags: ([String], Bool) -> Void
    /// ⌫ in an album: takes the photos out of it.
    var onRemove: ([String]) -> Void = { _ in }
    /// Above the photos, scrolling with them.
    var scrollHeader: AnyView?
    let viewport: CGSize
    var topContentMargin: CGFloat = 0
    var timelineRail: MimichTimelineRailLayout?
    let timelineViewportWidth: CGFloat?
    // During a push the outgoing grid retains its original grouping.
    let mode: LibraryMode
    private var isCurrentMode: Bool { mode == model.timelineMode }
    /// A quieter message for a page whose header already holds what there is, such as a folder of subfolders.
    @Environment(\.gridEmptyNote) private var emptyNote

    @AppStorage(GridMetrics.thumbnailSizeKey) private var thumbnailSize = GridMetrics.defaultSize
    /// Whole photos in their own shape, rather than cropped to squares, as Photos' Aspect Ratio grid.
    @AppStorage(GridMetrics.aspectRatioKey) private var aspectRatio = false
    /// The size and shape the grid shows, which follow the saved ones with Photos' transition.
    @State private var shownSize = UserDefaults.standard.object(forKey: GridMetrics.thumbnailSizeKey) as? Double ?? GridMetrics.defaultSize
    @State private var shownFit = UserDefaults.standard.bool(forKey: GridMetrics.aspectRatioKey)
    @State private var reflowAnchor: GridCellKey?
    @State private var activeReflow: GridReflow?
    @State private var movingFrames = GridFrames<CGRect>()
    @State private var visibleCells = VisibleCells()
    @State private var viewportPrefetch = ViewportThumbnailPrefetch()
    @State private var scrollPosition: ScrollPosition
    @State private var restoresAnchorByPosition: Bool
    @State private var pendingHeaderOffset: CGFloat?
    @State private var preparedJump: AssetGridModel.TimelineJump?
    @State private var emptyHeaderHeight: CGFloat = 0
    @FocusState private var gridFocused: Bool

    init(model: AssetGridModel, onDelete: @escaping ([String]) -> Void, onTags: @escaping ([String], Bool) -> Void,
         onRemove: @escaping ([String]) -> Void, scrollHeader: AnyView?,
         viewport: CGSize, topContentMargin: CGFloat, timelineRail: MimichTimelineRailLayout?, timelineViewportWidth: CGFloat?) {
        self.model = model
        self.onDelete = onDelete
        self.onTags = onTags
        self.onRemove = onRemove
        self.scrollHeader = scrollHeader
        self.viewport = viewport
        self.topContentMargin = topContentMargin
        self.timelineRail = timelineRail
        self.timelineViewportWidth = timelineViewportWidth
        mode = model.timelineMode

        var position = ScrollPosition()
        var restoresPosition = false
        var headerOffset: CGFloat?
        if let width = timelineViewportWidth, let saved = model.timelineViewport {
            let size = UserDefaults.standard.object(forKey: GridMetrics.thumbnailSizeKey) as? Double ?? GridMetrics.defaultSize
            let fit = UserDefaults.standard.bool(forKey: GridMetrics.aspectRatioKey)
            if saved.offset == nil || (abs(saved.width - width) < 1 && saved.thumbnailSize == size && saved.naturalAspect == fit) {
                restoresPosition = true
                if let offset = saved.offset, model.viewerScrollTarget == nil, model.timelineJump == nil {
                    // Before a populated header is laid out, SwiftUI adds its height to the initial point.
                    if model.source.albumID != nil || (scrollHeader != nil && model.hasTimelineMemories) {
                        headerOffset = offset
                    } else {
                        position.scrollTo(point: CGPoint(x: 0, y: offset))
                    }
                }
            }
        }
        _scrollPosition = State(initialValue: position)
        _restoresAnchorByPosition = State(initialValue: restoresPosition)
        _pendingHeaderOffset = State(initialValue: headerOffset)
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
                    .contentMargins(.top, topContentMargin, for: .scrollContent)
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
                        TimelineLoadingView(withRail: timelineRail != nil)
                            .padding(.top, model.source.supportsDateGrouping ? MimichChromeMetrics.secondaryRowHeight : 0)
                            .transition(reduceMotion ? .identity : .opacity.animation(.easeOut(duration: 0.18)))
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
                    if model.source.gridPage != nil, model.arrangement?.hidesLocated == true {
                        ContentUnavailableView {
                            Label("All Items Have a Location", systemImage: "mappin.circle")
                        } description: {
                            Text("Every photo and video you own has GPS coordinates, so it shows on the map.")
                        } actions: {
                            Button("Show All Items") { session.browsing[model.source].showAllItems() }
                        }
                    } else if let clear = ViewOptionsScope.timeline(model, in: session).clear {
                        ContentUnavailableView {
                            Label("No Matching Items", systemImage: "line.3.horizontal.decrease.circle")
                        } description: {
                            Text("No items match the selected filters.")
                        } actions: {
                            Button("Show All Items", action: clear)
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
        case .videos: ("No Videos", "play.rectangle")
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

    private func thumbnailRendition(for asset: AssetItem?, frame: CGRect? = nil) -> DisplayThumbnail {
        let surface: DisplayThumbnail.Surface = model.source == .library || model.source == .videos ? .timeline : .grid
        return gridColumns.thumbnailRendition(for: asset, size: shownSize, fit: shownFit, scale: displayScale, surface: surface, frame: frame)
    }

    private var canDockNavigation: Bool {
        guard model.viewerID == nil else { return false }
        if model.source.supportsDateGrouping { return isCurrentMode }
        if case .filteredSearch = model.source { return backdropRoute == .search && !searchFieldExpanded }
        return false
    }

    private var gridRows: some View {
        let layout = gallery
        let hasMemories = scrollHeader != nil && model.hasTimelineMemories
        let pastHeader = visibleCells.timelineViewport?.offsetBelowHeader(visibleCells.headerHeight) != nil
        return VStack {
            if let scrollHeader {
                scrollHeader
                    .environment(\.mimichTimelineColumns, gridColumns)
                    .onScrollVisibilityChange(threshold: 0.25) { model.headerInView = $0 }
                    .id(GridTop.id)
            }
            LazyVGrid(
                columns: layout == nil ? gridColumns.items : [GridItem(.flexible(minimum: 0))],
                spacing: GridMetrics.tileSpacing,
                pinnedViews: model.showsSectionHeaders ? [.sectionHeaders] : []
            ) {
                let sections = model.sections
                ForEach(model.dateGroups(for: mode, columns: gridColumns.count, gallery: layout)) { group in
                    gridDateGroup(group, sections: sections, gallery: layout)
                }
            }
            // Two scopes can both start at section 0, item 0 but have different tiles.
            // Replace the lazy rows at the swap, keeping the scroll view and its anchor alive.
            .id(GridContentID(arrangement: model.arrangement, naturalAspect: shownFit))
            .backgroundPreferenceValue(MimichGridWashAnchors.self) { anchors in
                GeometryReader { proxy in
                    ForEach(Array(anchors.keys), id: \.self) { key in
                        if let wash = anchors[key] {
                            let tile = proxy[wash.bounds]
                            let width = proxy.size.width - tile.maxX - GridMetrics.tileSpacing
                            if width >= tile.width * 0.5 {
                                MimichGridWash(hash: wash.hash, opacity: shownFit ? 0.28 : 0.22)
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
            .animation(reduceMotion || activeReflow != nil ? nil : .smooth(duration: 0.24), value: gridColumns.count)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(GridTop.id)).minY } action: { old, new in
                guard model.source == .library else { return }
                visibleCells.headerHeight = new
                // Preserve the visible photo when Memories changes entirely above the viewport.
                // Measure the grid origin so the stack's spacing is included in both directions.
                guard (old == 0) != (new == 0), pendingHeaderOffset == nil, activeReflow == nil, isCurrentMode,
                      let offset = visibleCells.timelineViewport?.offsetBelowHeader(old) else { return }
                withAnimation(nil) { scrollPosition.scrollTo(y: offset + new) }
            }
        }
        .coordinateSpace(name: GridTop.id)
        .animation(reduceMotion || pastHeader ? nil : .easeInOut(duration: 0.3), value: hasMemories)
        .padding(.trailing, gridColumns.reservedWidth)
    }

    private var gridContent: some View {
        AssetSelectionCanvas(model: model) { gridRows }
    }

    private var grid: some View {
        ScrollViewReader { proxy in
        ScrollView { gridContent.reportMimichScrollDistance() }
        .timelineScrollMargins(top: topContentMargin, rail: timelineRail)
        .scrollPosition($scrollPosition)
        .traceMimichFrame("timelineViewport")
        .trackMimichNavigationScroll(canDockNavigation, onScroll: updateTimelineViewport)
        .onVisibleGridCells { keys in
            guard isCurrentMode else { return }
            let work = model.source == .library ? MimichPerformanceTrace.startPhotosWork(in: session.macWindow) : nil
            defer { MimichPerformanceTrace.photosWorkFinished(work, .visibility, items: keys.count) }
            visibleCells.keys = keys
            model.showing(sections: keys.map(\.section))
            if model.viewerID == nil, let key = visibleCells.first(in: model.sections) {
                updateViewportPrefetch(first: key, keys: keys)
                if !pagePushInProgress, isActiveRoute { model.viewportAnchor = (key.asset, key.section, key.index) }
            } else {
                viewportPrefetch.cancel()
            }
        }
        .backgroundPreferenceValue(ViewerFrameAnchors.self) { tiles in
            Color.clear.preference(key: GridReflowAnchors.self, value: .init(tiles: tiles))
        }
        .backgroundPreferenceValue(GridReflowAnchors.self) { anchors in
            GeometryReader { geometry in
                let updateLayout = {
                    guard shownSize != thumbnailSize || shownFit != aspectRatio else { return }
                    let top = visibleCells.topInset ?? topContentMargin
                    let viewport = CGRect(x: 0, y: top, width: geometry.size.width, height: max(0, geometry.size.height - top))
                    reflow(from: anchors.resolve(in: geometry), viewport: viewport)
                }
                Color.clear
                    .onChange(of: thumbnailSize, updateLayout)
                    .onChange(of: aspectRatio, updateLayout)
                if isCurrentMode, model.source.supportsDateGrouping {
                    let sample = visibleCells.first(in: model.sections)?.asset.flatMap { id in
                        anchors.tiles[id].map { AssetGridModel.AnchorSample(asset: id, frame: geometry[$0]) }
                    }
                    Color.clear
                        .onChange(of: sample, initial: true) { _, value in model.measuredAnchor = value }
                        .onChange(of: model.restoration) { _, request in
                            guard let request, let position = model.position(of: request.asset),
                                  isActiveRoute, !model.indexScrolling else { return }
                            let key = GridCellKey(section: position.section, index: position.item, asset: request.asset)
                            let top = visibleCells.topInset ?? topContentMargin
                            let viewport = CGRect(x: 0, y: top, width: geometry.size.width, height: max(0, geometry.size.height - top))
                            let change = GridReflow(origins: [request.asset: request.frame], viewport: viewport)
                            let point = change.alignment(for: key, rowHeight: galleryRow(for: key)?.height ?? gridColumns.tileSide)
                            withAnimation(nil) { proxy.scrollTo(scrollTarget(key), anchor: point) }
                        }
                }
                if let change = activeReflow, reflowAnchor == nil {
                    let frames = anchors.resolve(in: geometry)
                    // Sample again after each scroll, even if the offset was clamped.
                    GridLayoutSample(value: change.pass) { _ in
                        guard activeReflow === change else { return }
                        if !scrollPosition.isPositionedByUser, let key = visibleCells.referenceCell, let id = key.asset,
                           let point = change.correction(for: key, frame: frames.tiles[id], scale: displayScale,
                                                         estimatedHeight: galleryRow(for: key)?.height ?? gridColumns.tileSide) {
                            withAnimation(nil) { proxy.scrollTo(scrollTarget(key), anchor: point) }
                        } else {
                            animateReflow(change, to: frames)
                        }
                    }
                    .frame(width: 0, height: 0)
                    .id(ObjectIdentifier(change))
                }
            }
        }
        .overlay(alignment: .topLeading) {
            if let change = activeReflow, !reduceMotion {
                change.layer(frames: movingFrames.tiles) { id in
                    movingThumbnail(id)
                }
                .overlay(alignment: .topLeading) {
                    ForEach(movingFrames.dates.keys.sorted(), id: \.self) { id in
                        if let pill = movingFrames.dates[id] {
                            TimelineDateChip(title: pill.title)
                                .contentTransition(.opacity)
                                .frame(width: pill.bounds.width, alignment: .leading)
                                .position(x: pill.bounds.midX, y: pill.bounds.midY)
                                .transition(.opacity)
                        }
                    }
                }
                .clipped()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .onChange(of: scrollPosition.isPositionedByUser) { _, scrolling in
            if scrolling, activeReflow != nil { finishReflow() }
        }
        .onChange(of: reflowAnchor) { _, anchor in
            // The new lazy grid must register its row targets before we restore the visible asset.
            guard let anchor else { return }
            reflowAnchor = nil
            let row = galleryRow(for: anchor)
            let alignment = activeReflow?.alignment(for: anchor, rowHeight: row?.height ?? gridColumns.tileSide)
            withAnimation(nil) { scrollPosition.scrollTo(id: row?.scrollID ?? anchor.id, anchor: alignment ?? .topLeading) }
        }
        .onChange(of: gallery, initial: true) { _, layout in model.gallery = layout }
        .onChange(of: gridColumns.count, initial: true) { _, count in
            model.columns = count
        }
        .onChange(of: gridColumns.page(height: viewport.height), initial: true) { _, page in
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
            guard isCurrentMode else { return }
            if model.viewerScrollTarget != nil {
                scrollToViewerTarget(proxy)
            } else if model.timelineJump == nil, !restoresAnchorByPosition, let anchor = model.viewportAnchor {
                proxy.scrollTo(scrollTarget(GridCellKey(section: anchor.section, index: anchor.item, asset: anchor.asset)),
                               anchor: timelineViewportWidth == nil ? .topLeading : .top)
            }
        }
        .task(id: pendingJump) { [jump = pendingJump] in
            guard let jump else { return }
            await prepareJump(jump)
        }
        .onChange(of: preparedJump) { _, jump in
            guard let jump, pendingJump == jump else { return }
            model.timelineJump = nil
            jumpToSection(jump, proxy: proxy)
        }
        .onScrollPhaseChange { _, phase in
            if isCurrentMode { model.indexScrolling = phase != .idle }
            if phase == .interacting, pendingJump != nil { model.timelineJump = nil }
        }
        .onChange(of: model.viewerScrollTarget) { if isCurrentMode { scrollToViewerTarget(proxy) } }
        .onChange(of: model.viewerID) { old, current in
            if current != nil {
                viewportPrefetch.cancel()
                model.timelineJump = nil
            }
            guard current == nil, let old else { return }
            if model.position(of: old) != nil,
               !visibleCells.keys.contains(where: { $0.asset == old }) {
                proxy.scrollTo(scrollTarget(for: old), anchor: .center)
            }
            gridFocused = true
        }
        .onChange(of: model.keyboardScrollTarget) { _, id in
            // Only as far as needed to show it, as Finder and Photos scroll with the arrow keys.
            guard isCurrentMode, let id, model.position(of: id) != nil else { return }
            if scrollHeader != nil, model.isFirst(id) {
                // The first item: back to the top, with the page's header, as Home does.
                proxy.scrollTo(GridTop.id, anchor: .top)
            } else {
                proxy.scrollTo(scrollTarget(for: id))
            }
            model.keyboardScrollTarget = nil
        }
        .onChange(of: gridPreview?.wrappedValue) { previous, current in
            if previous != nil, current == nil, model.viewerID == nil { gridFocused = true }
        }
        .onChange(of: navigation?.displayedItem) { if navigation?.displayedItem != backdropRoute { viewportPrefetch.cancel() } }
        .onChange(of: pagePushInProgress) { _, pushing in
            if pushing { viewportPrefetch.cancel() }
            else if isCurrentMode, model.viewerID == nil, let first = visibleCells.first(in: model.sections) {
                updateViewportPrefetch(first: first, keys: visibleCells.keys)
                model.viewportAnchor = (first.asset, first.section, first.index)
                saveTimelineViewport()
            }
        }
        .onChange(of: session.services.hiddenAssetIDs) { viewportPrefetch.cancel() }
        .onDisappear {
            viewportPrefetch.cancel()
            if isCurrentMode {
                model.timelineJump = nil
                model.indexScrolling = false
                model.measuredAnchor = nil
            }
        }
        }
        .macOriginalDragContainer(model: model, client: session.client)
        .fastWheelScrolling(cardInteractive != false)
        .focusable(gridPreview?.wrappedValue == nil)
        .focused($gridFocused)
        .focusEffectDisabled()
        .onKeyPress(action: handleKey)
        // ⌫ is the key of the Edit menu's Delete, which takes it before the grid sees it.
        .onDeleteCommand { delete(Array(model.selection), command: false) }
    }

    private func gridDateGroup(_ group: TimelineGrouping.Group, sections: [GridSection], gallery: JustifiedGallery?) -> some View {
        let row = TimelineDayRow(days: group.days)
        return Section {
            if let gallery {
                ForEach(group.rows, id: \.scrollID) { line in
                    let tiles = gallery.tiles(in: line, days: group.days, ratio: model.aspectRatio)
                    let section = sections[line.section]
                    HStack(spacing: gallery.spacing) {
                        ForEach(tiles) { tile in
                            let key = GridCellKey(section: section.id, index: tile.index, asset: section.assets?[tile.index].id)
                            cell(line.section, key: key, group: group, frame: tile.frame)
                                .frame(width: tile.frame.width, height: line.height)
                                .padding(.leading, tile.leading)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                // One visual section can span several months. Retain the bucket indices for paging and rail jumps.
                ForEach(group.slices, id: \.section) { slice in
                    let section = sections[slice.section]
                    ForEach(slice.indices.map { GridCellKey(section: section.id, index: $0, asset: section.assets?[$0].id) }) { key in
                        cell(slice.section, key: key, group: group)
                            .padding(.horizontal, row.inset)
                            .offset(x: row.offset(column: key.index - slice.indices.lowerBound))
                    }
                }
            }
        } header: {
            if model.showsSectionHeaders, row.isShared {
                let tiles = group.rows.first.flatMap { gallery?.tiles(in: $0, days: group.days, ratio: model.aspectRatio) }
                row.header(columns: gridColumns, tiles: tiles)
                    .opacity(activeReflow != nil && !reduceMotion ? 0 : 1)
            } else if model.showsSectionHeaders, let title = group.title {
                TimelineDateChip(title: title, id: group.id, day: mode == .days ? group.date : nil)
                    .opacity(activeReflow != nil && !reduceMotion ? 0 : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func updateViewportPrefetch(first: GridCellKey, keys: [GridCellKey]) {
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
            MimichPerformanceTrace.prefetchDelivered(in: session?.macWindow)
        }
    }

    private func updateTimelineViewport(_ metrics: MimichScrollMetrics) {
        visibleCells.topInset = metrics.topInset
        // The first album layout can precede the toolbar's safe-area padding.
        guard let width = timelineViewportWidth, metrics.width >= width - 1,
              model.source.albumID == nil || metrics.topInset > 0 else {
            visibleCells.timelineViewport = nil
            return
        }
        let viewport = TimelineViewport(offset: metrics.offset, topInset: metrics.topInset,
                                        width: width, thumbnailSize: shownSize, source: model.source, naturalAspect: shownFit)
        visibleCells.timelineViewport = viewport
        if let pendingHeaderOffset {
            self.pendingHeaderOffset = nil
            withAnimation(nil) { scrollPosition.scrollTo(point: CGPoint(x: 0, y: pendingHeaderOffset)) }
            return
        }
        // The restored position is a one-time request. Let the native scroll view own subsequent input.
        if let point = scrollPosition.point, let offset = viewport.offset, abs(point.y - offset) < 1 {
            scrollPosition = ScrollPosition()
        }
        saveTimelineViewport()
    }

    private func saveTimelineViewport() {
        guard !pagePushInProgress, isActiveRoute, model.viewerID == nil,
              let viewport = visibleCells.timelineViewport else { return }
        model.timelineViewport = viewport
    }

    private var isActiveRoute: Bool {
        isCurrentMode && (backdropRoute == nil || navigation?.displayedItem == backdropRoute)
    }

    private var gridColumns: GridColumns {
        GridMetrics.ColumnZoom(viewportWidth: viewport.width)
            .layout(at: shownSize, withRail: timelineRail != nil)
    }

    private var gallery: JustifiedGallery? {
        let columns = gridColumns
        guard shownFit, columns.tileSide > 0 else { return nil }
        return JustifiedGallery(width: columns.width, target: columns.tileSide, spacing: columns.spacing)
    }

    private func reflow(from frames: GridFrames<CGRect>, viewport: CGRect) {
        viewportPrefetch.cancel()
        var anchor = visibleCells.first(in: model.sections)
        // A row break can put earlier photos before the reference photo. Switching
        // back without scrolling should keep the original photo, not walk backwards.
        if !scrollPosition.isPositionedByUser, let previous = visibleCells.referenceCell,
           visibleCells.keys.contains(previous) {
            anchor = previous
        }
        // When resizing at the top, keep the scrolling header in view.
        if shownFit == aspectRatio, scrollHeader != nil, model.headerInView { anchor = nil }
        visibleCells.referenceCell = anchor
        // A size or shape change can put the same asset in two lazy rows during
        // a transition. Only the viewport layer animates, once per asset ID.
        withAnimation(nil) {
            if activeReflow == nil, !reduceMotion { movingFrames = frames }
            activeReflow = GridReflow(origins: frames.tiles, viewport: viewport)
            shownSize = thumbnailSize
            shownFit = aspectRatio
            reflowAnchor = anchor
        }
    }

    private func animateReflow(_ change: GridReflow, to frames: GridFrames<CGRect>) {
        guard !reduceMotion, !frames.tiles.isEmpty || !frames.dates.isEmpty else {
            finishReflow()
            return
        }
        withAnimation(.easeInOut(duration: 0.35), completionCriteria: .removed) {
            movingFrames = frames
        } completion: {
            if activeReflow === change { finishReflow() }
        }
    }

    private func finishReflow() {
        activeReflow = nil
        movingFrames = GridFrames()
    }

    @ViewBuilder private func movingThumbnail(_ id: String) -> some View {
        if let asset = model.item(id) {
            ThumbnailPicture.transition(asset, model: model, pipeline: session.pipeline, fit: shownFit)
        }
    }

    // A lazy grid can find an offscreen row directly, even before its HStack has built the individual thumbnails.
    private func galleryRow(for key: GridCellKey) -> JustifiedGallery.Row? {
        guard let gallery, let section = model.sections.firstIndex(where: { $0.id == key.section }) else { return nil }
        return model.galleryRow(section: section, item: key.index, gallery: gallery)?.row
    }

    private func scrollTarget(_ key: GridCellKey) -> GridCellKey.ID {
        galleryRow(for: key)?.scrollID ?? key.id
    }

    private func scrollTarget(for id: String) -> GridCellKey.ID {
        guard let position = model.position(of: id) else { return GridCellKey.ID.asset(id) }
        return scrollTarget(GridCellKey(section: position.section, index: position.item, asset: id))
    }

    private var showsGridWash: Bool {
        !reduceTransparency && model.focusedID == nil && model.selection.isEmpty && model.selectedMemoryID == nil &&
            model.viewerID == nil && model.source != .locked && model.source != .trash
    }

    /// As in Photos: ⌘⌫ deletes; ⌫ takes the photos out of an album, and deletes them elsewhere.
    private func delete(_ ids: [String], command: Bool) {
        guard session.services.catalog == nil else { return }
        guard !ids.isEmpty else { return }
        if command || model.source.albumID == nil { onDelete(ids) } else { onRemove(ids) }
    }

    private func scrollToViewerTarget(_ proxy: ScrollViewProxy) {
        guard let id = model.viewerScrollTarget, model.position(of: id) != nil else { return }
        proxy.scrollTo(scrollTarget(for: id), anchor: .center)
        model.viewerScrollTarget = nil
    }

    private var pendingJump: AssetGridModel.TimelineJump? {
        isCurrentMode && model.viewerID == nil ? model.timelineJump : nil
    }

    private func prepareJump(_ jump: AssetGridModel.TimelineJump) async {
        await model.waitForRailDirectory()
        guard !Task.isCancelled, pendingJump == jump else { return }
        guard let index = model.sections.firstIndex(where: { $0.id == jump.section }) else {
            if pendingJump == jump { model.timelineJump = nil }
            return
        }
        let identity = model.sections[index].identity
        if !jump.atStart || scrollHeader == nil {
            // The lazy grid also lays out cells just above the target. Splitting that month
            // into days or weeks after scrolling would push the requested photo down.
            let loadPrevious = index > 0 && model.source.supportsDateGrouping && (mode == .days || mode == .weeks)
            if loadPrevious { model.ensureLoaded(index - 1) }
            await model.viewerLoadSection(index)
            guard !Task.isCancelled, pendingJump == jump else { return }
            if loadPrevious { await model.viewerLoadSection(index - 1) }
        }
        guard !Task.isCancelled, pendingJump == jump else { return }
        guard model.sections.indices.contains(index), model.sections[index].identity == identity else {
            model.timelineJump = nil
            return
        }
        // Issue the scroll on the update that renders the asset IDs in place of placeholders.
        preparedJump = jump
    }

    private func jumpToSection(_ jump: AssetGridModel.TimelineJump, proxy: ScrollViewProxy) {
        let animated = jump.animated && !reduceMotion
        if jump.atStart, scrollHeader != nil {
            let nearStart = visibleCells.keys.contains { $0.section == jump.section && $0.index == 0 }
            withAnimation(animated && nearStart ? .smooth(duration: 0.28) : nil) {
                proxy.scrollTo(GridTop.id, anchor: .top)
            }
            return
        }
        guard let index = model.sections.firstIndex(where: { $0.id == jump.section }) else { return }
        let item = min(jump.item, model.shownCount(model.sections[index]) - 1)
        guard let asset = model.asset(index, item) else { return }
        proxy.jumpToGridAsset(asset.id, target: scrollTarget(for: asset.id), visible: visibleCells.keys, animated: animated)
    }

    private func cell(_ s: Int, key: GridCellKey, group: TimelineGrouping.Group, frame: CGRect? = nil) -> some View {
        let i = key.index
        let asset = model.asset(s, i)
        return gridCell {
            if asset == nil, let ratio = model.aspectRatio(s, i) {
                TimelineTilePlaceholder()
                    .clipShape(.rect(cornerRadius: shownFit ? 6 : 0))
                    .aspectRatio(shownFit ? JustifiedGallery.aspect(ratio) : 1, contentMode: .fit)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else {
                AssetGridTile(model: model, asset: asset, rendition: thumbnailRendition(for: asset, frame: frame), fit: shownFit,
                              onDelete: onDelete, onTags: onTags)
            }
        }
        .opacity(activeReflow != nil && !reduceMotion && asset != nil ? 0 : 1)
        .modifier(GridCellVisibility(key: key))
        .anchorPreference(key: MimichGridWashAnchors.self, value: .bounds) { anchor in
            guard showsGridWash, s == group.slices.last?.section, i == group.slices.last?.indices.last,
                  let asset, !session.services.hiddenAssetIDs.contains(asset.id), let hash = asset.thumbhash else { return [:] }
            return [group.id: .init(hash: hash, bounds: anchor)]
        }
        .onAppear { model.cellAppeared(section: s, item: i) }
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        if press.key == .space {
            guard press.modifiers.isDisjoint(with: [.command, .control, .shift, .option]),
                  !(NSApp.keyWindow?.firstResponder is NSText) else { return .ignored }
            // Focus moves between the grid and viewer while the key can still be held.
            guard press.phase == .down else { return .handled }
        }
        let ids = Array(model.selection)
        switch press.key {
        case .space, .return:
            guard let id = model.focusedID ?? model.selectedItems.first?.id else { return .ignored }
            model.open(id)
        case .delete, .deleteForward:
            guard !ids.isEmpty, press.modifiers.isDisjoint(with: [.shift, .option, .control]) else { return .ignored }
            delete(ids, command: press.modifiers.contains(.command))
        case .leftArrow, .rightArrow, .upArrow, .downArrow, .home, .end, .pageUp, .pageDown:
            guard let direction = Self.move(for: press.key, modifiers: press.modifiers) else { return .ignored }
            let extending = press.modifiers.contains(.shift)
            Task { await model.move(direction, extending: extending) }
        case .escape:
            if model.infoAnchor == .grid { model.infoAnchor = nil }
            else { model.endSelection() }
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
}

extension GridColumns {
    func thumbnailRendition(for asset: AssetItem?, size: CGFloat, fit: Bool, scale: CGFloat,
                            surface: DisplayThumbnail.Surface, frame: CGRect? = nil) -> DisplayThumbnail {
        let width = tileSide > 0 ? tileSide : size
        let estimated = fit ? min(self.width, width * max(1, JustifiedGallery.aspect(asset?.gridRatio))) : width
        let edge = max(1, frame.map { max($0.width, $0.height) } ?? estimated) * scale
        let sourceEdge = asset?.showsGlobe == true ? edge * 2 : edge
        return DisplayThumbnail(size: sourceEdge > 320 ? .preview : .thumbnail, pixelWidth: edge, pixelHeight: edge,
                                cropRatio: fit ? nil : asset?.ratio, surface: asset?.showsGlobe == true ? .globe : surface)
    }

    func page(height: CGFloat) -> AssetGridModel.PageMetrics {
        .init(height: height, row: tileSide + spacing, header: 47)
    }
}

/// The top of the grid's scroll view, for scrolling back to the page's header.
private enum GridTop { static let id = "grid-top" }

/// The cells in view, kept without redrawing the grid as it scrolls.
private final class VisibleCells {
    var headerHeight: CGFloat = 0
    var keys: [GridCellKey] = []
    var referenceCell: GridCellKey?
    var topInset: CGFloat?
    var prefetchBackwards = false
    var timelineViewport: TimelineViewport?

    /// The first cell in the grid's order.
    func first(in sections: [GridSection]) -> GridCellKey? {
        let shown = Set(keys.map(\.section))
        guard let section = sections.first(where: { shown.contains($0.id) }) else { return nil }
        return keys.filter { $0.section == section.id }.min { $0.index < $1.index }
    }
}

/// Resolve both kinds of bounds in the same viewport, including pinned headers.
private struct GridFrames<Bounds> {
    struct Pill {
        let title: String
        let bounds: Bounds
    }
    var tiles: [String: Bounds] = [:]
    var dates: [String: Pill] = [:]

    func resolve(in geometry: GeometryProxy) -> GridFrames<CGRect> where Bounds == Anchor<CGRect> {
        GridFrames<CGRect>(tiles: tiles.mapValues { geometry[$0] },
                           dates: dates.mapValues { .init(title: $0.title, bounds: geometry[$0.bounds]) })
    }
}

private enum GridReflowAnchors: PreferenceKey {
    static var defaultValue: GridFrames<Anchor<CGRect>> { .init() }

    static func reduce(value: inout GridFrames<Anchor<CGRect>>, nextValue: () -> GridFrames<Anchor<CGRect>>) {
        let next = nextValue()
        if !next.tiles.isEmpty { value.tiles = next.tiles }
        value.dates.merge(next.dates) { _, new in new }
    }
}

/// Keep the grid's column count and lazy scroll targets. Share the cost of the
/// extra gaps equally across all tiles so every thumbnail in a row stays square.
struct TimelineDayRow {
    let days: [TimelineGrouping.Day]
    private let gap = TimelineGrouping.Day.extraSpacing
    var isShared: Bool { days.count > 1 }

    var inset: CGFloat {
        guard isShared, let last = days.last else { return 0 }
        return gap * CGFloat(days.count - 1) / CGFloat(last.columns.upperBound) / 2
    }

    func offset(column: Int) -> CGFloat {
        guard isShared, let index = days.firstIndex(where: { $0.columns.contains(column) }) else { return 0 }
        return CGFloat(index) * gap - CGFloat(2 * column + 1) * inset
    }

    @MainActor func header(columns: GridColumns, tiles: [JustifiedGallery.Tile]? = nil) -> some View {
        HStack(spacing: columns.spacing + gap) {
            ForEach(days) { day in
                let pitch = columns.tileSide + columns.spacing - 2 * inset
                let width = tiles.map { $0[day.columns.upperBound - 1].frame.maxX - $0[day.columns.lowerBound].frame.minX + day.trailing }
                    ?? max(0, pitch * CGFloat(day.columns.count) - columns.spacing)
                TimelineDateChip(title: day.title, id: day.id, day: day.date)
                    .frame(width: width / TimelineDatePill.highlightedScale, alignment: .leading)
                    .frame(width: width, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TimelineDateChip: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    var id: String?
    var day: Date?

    var body: some View {
        if let day {
            // Keep the year as the group narrows, using the locale's date order.
            let format = Date.FormatStyle(timeZone: .gmt)
            let abbreviated = format.month(.abbreviated).day()
            let numeric = format.month(.defaultDigits).day()
            ViewThatFits(in: .horizontal) {
                pill(day.formatted(abbreviated.weekday(.abbreviated).year()))
                pill(day.formatted(abbreviated.year()))
                pill(day.formatted(numeric.year()))
                pill(day.formatted(numeric.year(.twoDigits)))
                pill(day.formatted(abbreviated))
                pill(day.formatted(format.day()))
            }
            .accessibilityLabel(title)
            .help(title)
        } else {
            pill(title)
        }
    }

    private func pill(_ title: String) -> some View {
        TimelineDatePill(title: title, isCurrent: true)
            .traceMimichFrame("timelineDate")
            .scaleEffect(reduceMotion ? 1 : TimelineDatePill.highlightedScale, anchor: .leading)
            .frame(height: MimichChromeMetrics.compactPillHeight)
            .padding(.vertical, MimichChromeMetrics.dateRowInset)
            .traceMimichFrame("timelineDate.pinned", duringPush: true)
            .anchorPreference(key: GridReflowAnchors.self, value: .bounds) { bounds in
                guard let id else { return .init() }
                return .init(dates: [id: .init(title: title, bounds: bounds)])
            }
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
        .padding(.vertical, 8)
    }
}

struct AssetSelectionCanvas<Content: View>: View {
    let model: AssetGridModel
    @ViewBuilder let content: () -> Content
    @GestureState private var dragging = false
    @State private var marquee: Marquee?

    private struct Marquee {
        let initial: Set<String>
        let initialFocus: String?
        let modifiers: NSEvent.ModifierFlags
        var rect = CGRect.zero

        func selection(hitting ids: Set<String>) -> Set<String> {
            if modifiers.contains(.command) { return initial.symmetricDifference(ids) }
            if modifiers.contains(.shift) { return initial.union(ids) }
            return ids
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear.containerRelativeFrame(.vertical).allowsHitTesting(false)
            content()
        }
        .frame(maxWidth: .infinity)
        // Start in the gaps so a drag on a photo still exports the original.
        .backgroundPreferenceValue(ViewerFrameAnchors.self) { tiles in
            GeometryReader { geometry in
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { model.endSelection() }
                    .gesture(DragGesture(minimumDistance: 3)
                        .updating($dragging) { _, active, _ in active = true }
                        .onChanged { drag in
                            var current = marquee ?? Marquee(initial: model.selection, initialFocus: model.focusedID,
                                                             modifiers: NSEvent.modifierFlags)
                            let start = drag.startLocation
                            let end = drag.location
                            current.rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                                                  width: max(1, abs(end.x - start.x)), height: max(1, abs(end.y - start.y)))
                            marquee = current
                            let hits = Set(tiles.compactMap { id, anchor in
                                current.rect.intersects(geometry[anchor]) ? id : nil
                            })
                            let selection = current.selection(hitting: hits)
                            if model.selection != selection { model.selection = selection }
                        }
                        .onEnded { _ in
                            model.finishMarquee()
                            marquee = nil
                        })
            }
        }
        .overlay(alignment: .topLeading) {
            if let rect = marquee?.rect {
                Rectangle().strokeBorder(Color.accentColor, lineWidth: 1)
                    .background(Color.accentColor.opacity(0.08))
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onChange(of: dragging) { _, active in
            // Interrupted gestures reset their GestureState without calling onEnded.
            if !active, let marquee {
                if let id = marquee.initialFocus { model.focus(id) }
                else { model.selection = marquee.initial }
                self.marquee = nil
            }
        }
    }
}

struct AssetGridTile: View {
    @Environment(LibrarySession.self) private var session
    @State private var forceClicked = false
    let model: AssetGridModel
    let asset: AssetItem?
    let rendition: DisplayThumbnail
    let fit: Bool
    let onDelete: ([String]) -> Void
    let onTags: ([String], Bool) -> Void

    var body: some View {
        let favorite = toggleFavorite
        let selected = asset.map { model.selection.contains($0.id) } ?? false
        ThumbnailCell(asset: asset, isSelected: selected,
                      size: rendition.size, rendition: rendition, fit: fit, toggleFavorite: favorite,
                      isFocused: asset.map { model.focusedID == $0.id } ?? false,
                      selectionActive: !model.selection.isEmpty,
                      toggleSelection: { if let asset { model.toggleSelection(asset.id) } },
                      interaction: GridThumbnailInteraction(forceClicked: $forceClicked, asset: asset, model: model,
                                                           client: session.client, favorite: favorite, menu: contextMenu(for:)))
            .overlay(alignment: .topLeading) {
                Group {
                    AssetsLargeFileBadge(asset: asset, source: model.source)
                    AssetsLocationBadge(asset: asset, source: model.source, arrangement: model.arrangement)
                }
                .padding(.top, 26)
                .allowsHitTesting(false)
            }
    }

    private var toggleFavorite: (() -> Void)? {
        guard let asset, model.canMutate([asset.id]) else { return nil }
        return {
            guard !forceClicked, model.selection.isEmpty else { return }
            MimichUITrace.action(.favorite, "toggle")
            Task { await model.toggleFavorite([asset.id]) }
        }
    }

    private func contextMenu(for asset: AssetItem) -> some View {
        let ids = model.selection.contains(asset.id) ? model.orderedSelection : [asset.id]
        return AssetActionsMenu(model: model, asset: asset, ids: ids, onDelete: onDelete, onTags: onTags)
    }
}

extension View {
    func timelineClicks(select: @escaping () -> Void, open: @escaping () -> Void) -> some View {
        onTapGesture(perform: select)
            .simultaneousGesture(TapGesture(count: 2).onEnded { open() })
    }

    func timelineSelection(_ selected: Bool, corner: CGFloat, fit: Bool = false) -> some View {
        overlay {
            ZStack {
                if selected {
                    TimelineSelectionRing(corner: fit ? corner + 2 : corner)
                        .padding(fit ? -2 : 0)
                        .transition(.opacity)
                }
            }
            .animation(.mimichHover(selected), value: selected)
            .allowsHitTesting(false)
        }
    }
}

private struct TimelineSelectionRing: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    let corner: CGFloat

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: corner)
        let contrast = scheme == .dark ? Color.black : Color.white
        outline.strokeBorder(Color(white: scheme == .dark ? 0.93 : 0.20), lineWidth: 3)
            .overlay {
                // Keep the boundary visible even when the photo matches the ring.
                outline.inset(by: 3).strokeBorder(contrast.opacity(0.65), lineWidth: 1 / displayScale)
            }
    }
}

private struct GridSelectionMark: View {
    let checked: Bool

    var body: some View {
        ZStack {
            Image(systemName: "circle.fill")
                .foregroundStyle(checked ? Color.accentColor : Color.black.opacity(0.30))
            Image(systemName: checked ? "checkmark.circle" : "circle")
                .foregroundStyle(.white)
                .contentTransition(.opacity)
        }
        .mimichIcon(.tab)
        .shadow(color: .black.opacity(0.8), radius: 2)
        .frame(width: 28, height: 28)
        .contentShape(Rectangle())
    }
}

private struct GridThumbnailInteraction<MenuItems: View>: ViewModifier {
    @Environment(\.gridAssetPreview) private var preview
    @Binding var forceClicked: Bool
    let asset: AssetItem?
    let model: AssetGridModel
    let client: ImmichClient
    let favorite: (() -> Void)?
    @ViewBuilder let menu: (AssetItem) -> MenuItems

    func body(content: Content) -> some View {
        if let asset {
            dragSource(content, for: asset)
                .accessibilityLabel(asset.date.map(ImmichDate.long) ?? String(localized: "Asset"))
                .accessibilityAction(named: model.selection.contains(asset.id) ? "Deselect" : "Select") {
                    model.toggleSelection(asset.id)
                }
                .traceMimichElement(.thumbnail)
                .timelineClicks {
                    guard !forceClicked, preview?.wrappedValue == nil else { return }
                    MimichUITrace.action(.thumbnail, "select")
                    model.click(asset.id)
                } open: {
                    guard !forceClicked, preview?.wrappedValue == nil else { return }
                    MimichUITrace.action(.thumbnail, "open")
                    model.open(asset.id)
                }
                .assetPressGestures(forceClicked: $forceClicked) {
                    guard let preview, preview.wrappedValue == nil, model.viewerID == nil else { return }
                    preview.wrappedValue = asset.id
                } favorite: {
                    guard preview?.wrappedValue == nil, model.viewerID == nil else { return }
                    favorite?()
                }
                .deferredContextMenu {
                    if let preview {
                        Button { preview.wrappedValue = asset.id } label: { Label("Preview", systemImage: "eye") }
                    }
                    if model.session?.services.catalog == nil {
                        menu(asset)
                    } else {
                        PlaceNameAction(model: model, ids: model.selection.contains(asset.id) ? Array(model.selection) : [asset.id])
                    }
                }
        } else {
            content.allowsHitTesting(false)
        }
    }

    @ViewBuilder private func dragSource(_ content: Content, for asset: AssetItem) -> some View {
        if model.session?.services.catalog != nil {
            content
        } else if #available(macOS 26, *) {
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.movingViewerAsset) private var movingAsset
    @Environment(\.mimichBackdropRoute) private var backdropRoute
    let asset: AssetItem?
    let isSelected: Bool
    let size: ImmichClient.ThumbnailSize
    var rendition: DisplayThumbnail?
    /// Natural Aspect receives a frame sized to the asset's proportions.
    var fit = false
    var toggleFavorite: (() -> Void)?
    var isFocused = false
    var selectionActive = false
    var toggleSelection: (() -> Void)?
    let interaction: Interaction

    @AuditedBitmap(.grid) private var image: CGImage?
    @AuditedBitmap(.placeholder) private var placeholder: CGImage?
    @State private var imageID: String?
    @State private var failed = false
    @State private var isVisible = false
    @State private var pendingHide: Task<Void, Never>?
    @State private var measuredRendition: DisplayThumbnail?

    var body: some View {
        let rendition = self.rendition ?? measuredRendition
        let key = TaskKey(id: asset?.id, rendition: rendition, revision: session.metadata.imageRevision, visible: isVisible)
        let needsMeasurement = self.rendition == nil
        let cropRatio = fit ? nil : asset?.ratio
        let surface: DisplayThumbnail.Surface = asset?.showsGlobe == true ? .globe : .grid
        let corner: CGFloat = fit ? 6 : 0
        let sourceSize = size
        let scale = displayScale
        Color.clear
            .aspectRatio(fit ? JustifiedGallery.aspect(asset?.gridRatio) : 1, contentMode: .fit)
            .overlay {
                picture(corner: corner)
                    .contentShape(.rect(cornerRadius: corner))
                    .modifier(interaction)
                    // Keep the button outside the tile's tap, preview and file-drag gestures.
                    .overlay(alignment: .topTrailing) {
                        if let asset, let toggleSelection {
                            let indicators = isVisible ? session.mediaIndicators : nil
                            GridStatusBadge(asset: asset, indicators: indicators, checked: isSelected,
                                            selectionActive: selectionActive, toggle: toggleSelection)
                                .id(asset.id)
                                .id(indicators.map(ObjectIdentifier.init))
                        }
                    }
                    .mimichMediaTarget(enabled: asset != nil)
                    .anchorPreference(key: ViewerFrameAnchors.self, value: .bounds) { anchor in
                        asset.map { [$0.id: anchor] } ?? [:]
                    }
                    .opacity(movingAsset != nil && movingAsset == asset?.id ? 0 : 1)
            }
            .onScrollVisibilityChange(threshold: 0.01) { updateVisibility($0) }
            .onGeometryChange(for: DisplayThumbnail?.self) { geometry in
                guard needsMeasurement, geometry.size.width > 0, geometry.size.height > 0 else { return nil }
                return DisplayThumbnail(size: sourceSize, pixelWidth: geometry.size.width * scale,
                                        pixelHeight: geometry.size.height * scale, cropRatio: cropRatio,
                                        surface: surface)
            } action: { measuredRendition = $0 }
            .task(id: key) {
                await load(rendition)
            }
            .onDisappear {
                pendingHide?.cancel()
                pendingHide = nil
                image = nil
                placeholder = nil
            }
            .traceMimichHeldImage(image, as: .grid)
    }

    // A layout pass can briefly move the same thumbnail across the visibility threshold.
    // Start immediately on entry and only cancel the load if the exit lasts a frame.
    private func updateVisibility(_ visible: Bool) {
        if visible {
            pendingHide?.cancel()
            pendingHide = nil
            isVisible = true
        } else if isVisible, pendingHide == nil {
            pendingHide = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
                guard !Task.isCancelled else { return }
                isVisible = false
                pendingHide = nil
            }
        }
    }

    private func picture(corner: CGFloat) -> some View {
        ThumbnailPicture(asset: asset, isSelected: isSelected, corner: corner, toggleFavorite: toggleFavorite,
                         image: image, placeholder: placeholder, failed: failed,
                         indicators: isVisible ? session.mediaIndicators : nil, isFocused: isFocused,
                         selectionActive: selectionActive, showsSelectionButton: toggleSelection != nil)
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
        let work = MimichPerformanceTrace.startThumbnail(in: session.macWindow)
        if let cached = pipeline.cachedDisplayThumbnail(id, rendition: rendition) {
            let photos = backdropRoute == .library ? MimichPerformanceTrace.startPhotosWork(in: session.macWindow) : nil
            image = cached
            if backdropRoute == .library { LaunchTrace.mark("first-thumbnail") }
            MimichPerformanceTrace.photosWorkFinished(photos, .imagePublish)
            MimichPerformanceTrace.thumbnailDelivered(work, fromMemory: true)
            return
        }
        if rendition.surface == .globe {
            image = image ?? pipeline.cachedDisplayThumbnailForTransition(id, surface: .globe)
        } else {
            image = image ?? pipeline.cachedDisplayThumbnailForTransition(id) ?? pipeline.cachedThumbnail(id, size: .thumbnail)
        }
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
        if let loaded {
            let photos = backdropRoute == .library ? MimichPerformanceTrace.startPhotosWork(in: session.macWindow) : nil
            // Crossfading a new resolution freezes the outgoing image mid-zoom. Fade only the first image.
            let skipFade = backdropRoute == .library && MimichPerformanceTrace.skipsPhotosImageFade
            let fadeIn = image == nil && !reduceMotion && !skipFade
            withAnimation(fadeIn ? .easeOut(duration: 0.2) : nil) { image = loaded; placeholder = nil }
            if backdropRoute == .library { LaunchTrace.mark("first-thumbnail") }
            MimichPerformanceTrace.photosWorkFinished(photos, .imagePublish)
            MimichPerformanceTrace.thumbnailDelivered(work, fromMemory: false)
        } else if image == nil {
            failed = true
        }
    }
}

/// A neutral first frame shared by account restore and an empty timeline. No cells,
/// image requests or invented dates. The real layout takes over as soon as it exists.
struct TimelineLoadingView: View {
    var withRail = true
    @AppStorage(GridMetrics.thumbnailSizeKey) private var thumbnailSize = GridMetrics.defaultSize
    @AppStorage(GridMetrics.aspectRatioKey) private var natural = false

    var body: some View {
        Canvas { context, size in
            let columns = GridMetrics.ColumnZoom(viewportWidth: size.width).layout(at: thumbnailSize, withRail: withRail)
            let side = columns.tileSide
            guard side > 0 else { return }
            let step = side + columns.spacing
            for row in 0..<min(4, Int(ceil(size.height / step))) {
                let widths: [CGFloat] = natural ? [0.8, 1.2, 1, 1.2, 0.8] : [1]
                var x = GridMetrics.tileInset
                for column in 0..<columns.count {
                    let factor = widths[(column + row) % widths.count]
                    let remaining = columns.width + GridMetrics.tileInset - x
                    let width = column == columns.count - 1 ? remaining : min(remaining, step * factor - columns.spacing)
                    guard width > 0 else { break }
                    let rect = CGRect(x: x, y: CGFloat(row) * step, width: width, height: side)
                    context.fill(Path(roundedRect: rect, cornerRadius: natural ? 6 : 0), with: .color(TimelineTilePlaceholder.tint))
                    x += width + columns.spacing
                }
            }
        }
        .mask(LinearGradient(colors: [.black, .black.opacity(0.65), .clear], startPoint: .top, endPoint: .bottom))
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading…")
    }
}

/// One corner for offline status and selection. Keep the cache subscription alive across hover changes.
private struct GridStatusBadge: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mediaHovered) private var hovered
    @State private var item: MediaIndicators.Item?
    let asset: AssetItem
    let indicators: MediaIndicators?
    let checked: Bool
    let selectionActive: Bool
    var toggle: (() -> Void)?

    var body: some View {
        let selecting = checked || (hovered && toggle != nil)
        let offlineLabel = selectionActive ? nil : item?.quality.map { quality in
            asset.isVideo ? Text("Available Offline · \(quality.label)") : Text("Cached · \(quality.label)")
        }
        ZStack {
            if selecting, let toggle {
                let action = checked ? Text("Deselect") : Text("Select")
                Button(action: toggle) {
                    GridSelectionMark(checked: checked)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(action)
                .accessibilityValue(offlineLabel ?? Text(""))
                .help(offlineLabel ?? action)
                .transition(.opacity)
            } else if checked {
                GridSelectionMark(checked: true)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            } else if let quality = item?.quality, let label = offlineLabel {
                badgeIcon(quality == .original ? "checkmark.circle.fill" : "checkmark.circle")
                    .accessibilityLabel(label)
                    .help(label)
                    .transition(.opacity)
            }
        }
        .frame(width: 28, height: 28)
        .padding(2)
        .animation(.mimichHover(selecting), value: selecting)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: checked)
        .animation(reduceMotion ? nil : .easeInOut(duration: selectionActive ? 0.16 : 0.19), value: selectionActive)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: item?.quality)
        .onAppear {
            if item == nil { item = indicators?.attach(asset.id) }
        }
        .onDisappear {
            if item != nil { indicators?.detach(asset.id) }
            item = nil
        }
    }
}

/// Keep the grid crop, selection and badges through reflow, previews and viewer transitions.
struct ThumbnailPicture: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let asset: AssetItem?
    let isSelected: Bool
    let corner: CGFloat
    let toggleFavorite: (() -> Void)?
    let image: CGImage?
    let placeholder: CGImage?
    let failed: Bool
    let indicators: MediaIndicators?
    var isFocused = false
    var selectionActive = false
    var showsSelectionButton = false

    static func transition(_ asset: AssetItem, model: AssetGridModel, pipeline: ImagePipeline, fit: Bool,
                           fallback: CGImage? = nil) -> Self {
        let image = pipeline.cachedDisplayThumbnailForTransition(asset.id, surface: asset.showsGlobe ? .globe : nil) ?? fallback
        let placeholder = image == nil ? asset.thumbhash.flatMap { ThumbHash.cachedImage(base64: $0) } : nil
        return Self(asset: asset, isSelected: model.selection.contains(asset.id), corner: fit ? 6 : 0,
                    toggleFavorite: nil, image: image, placeholder: placeholder, failed: false,
                    indicators: model.session?.mediaIndicators, isFocused: model.focusedID == asset.id,
                    selectionActive: !model.selection.isEmpty)
    }

    var body: some View {
        Group {
            if asset?.showsGlobe == true {
                artwork
                    .overlay(Circle().fill(.ellipticalGradient(colors: [.clear, .black.opacity(0.32)],
                                                            center: .center, startRadiusFraction: 0.28, endRadiusFraction: 0.5)))
                    .clipShape(Circle())
                    .accessibilityLabel("360° Photo")
            } else {
                artwork
            }
        }
        .clipShape(.rect(cornerRadius: corner))
        .scaleEffect(isSelected ? 0.93 : 1)
        .overlay(alignment: .topLeading) {
            favoriteBadge
                .animation(reduceMotion ? nil : .easeInOut(duration: selectionActive ? 0.16 : 0.19), value: selectionActive)
        }
        .overlay(alignment: .topTrailing) {
            stackBadge.padding(.top, 8).padding(.trailing, 32)
        }
        .overlay(alignment: .bottomLeading) { liveBadge }
        .overlay(alignment: .bottomTrailing) { mediaBadge }
        .timelineSelection(isFocused, corner: corner, fit: corner > 0)
        .overlay(alignment: .topTrailing) {
            if !showsSelectionButton, let asset {
                GridStatusBadge(asset: asset, indicators: indicators, checked: isSelected, selectionActive: selectionActive)
                    .id(asset.id)
                    .id(indicators.map(ObjectIdentifier.init))
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: isSelected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var artwork: some View {
        TimelineTilePlaceholder()
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else if let placeholder, !failed {
                    Image(decorative: placeholder, scale: 1).resizable().scaledToFill()
                } else if failed {
                    Image(systemName: asset?.isVideo == true ? "video.slash" : "photo")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                }
            }
            .mimichMediaZoom(selected: isSelected || isFocused)
    }

    @ViewBuilder
    private var favoriteBadge: some View {
        if let asset {
            if let toggleFavorite, !selectionActive {
                MimichHoverReveal(alwaysVisible: asset.isFavorite) {
                    Button(action: toggleFavorite) {
                        badgeIcon(asset.isFavorite ? "heart.fill" : "heart")
                            .symbolEffect(.bounce, options: .speed(1.6), value: reduceMotion ? false : asset.isFavorite)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(asset.isFavorite ? "Remove from Favorites" : "Add to Favorites")
                }
                .frame(width: 28, height: 28)
                .padding(2)
            } else if asset.isFavorite {
                badgeIcon("heart.fill")
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
                    // A tap on this read-only badge must not focus the tile and clear the batch.
                    .gesture(TapGesture())
                    .allowsHitTesting(selectionActive)
                    .accessibilityLabel("Favorite")
                    .padding(2)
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
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder private var liveBadge: some View {
        if asset?.livePhotoVideoID != nil {
            badgeIcon("livephoto").padding(8).allowsHitTesting(false)
        }
    }

    @ViewBuilder private var mediaBadge: some View {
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
        } else if let asset, !asset.showsGlobe, PanoramaFill.isWide(ratio: asset.ratio) {
            badgeIcon("pano")
                .padding(8)
                .accessibilityLabel("Panorama")
                .allowsHitTesting(false)
        }
    }
}

@MainActor private func badgeIcon(_ symbol: String) -> some View {
    Image(systemName: symbol)
        .mimichIcon(.tab)
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.8), radius: 2)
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
            if model.viewerID == nil, model.currentAssetID != asset.id { model.focus(asset.id) }
            model.infoAnchor = model.viewerID == nil ? .grid : .viewer
        } label: { Label("Info", systemImage: "info.circle") }
        if model.canMutate(ids), model.source != .trash {
            Button { Task { await model.setFavorite(ids, !asset.isFavorite) } } label: {
                Label(asset.isFavorite ? "Unfavorite" : "Favorite", systemImage: asset.isFavorite ? "heart.slash" : "heart")
            }
        }
        if ids.count == 1, let viewer {
            Menu {
                Group {
                    if !asset.isVideo {
                        Button("Copy Image", systemImage: "photo") { viewer.copy(assetID: asset.id) }
                        Button("Copy Original Image", systemImage: "photo.on.rectangle") { viewer.copy(assetID: asset.id, original: true) }
                    }
                    Button("Copy as File", systemImage: "doc") { viewer.copy(assetID: asset.id, asFile: true) }
                    if webLinks, model.source != .locked, model.source != .trash {
                        Button("Copy Immich Link", systemImage: "link") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(Crosslink.webAddress(link, server: session.client.serverURL.absoluteString), forType: .string)
                        }
                    }
                }
                .labelStyle(.titleAndIcon)
            } label: { Label("Copy", systemImage: "doc.on.doc") }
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
                ViewerContextMenu(model: model, asset: asset).labelStyle(.titleAndIcon)
                CrosslinkMenuItems(item: link, includeCopy: false).labelStyle(.titleAndIcon)
            } label: { Label("Show In", systemImage: "arrow.up.right.square") }
        }
        if model.source != .trash {
            if model.canMutate(ids) {
                if model.source != .locked {
                    AlbumSelectionMenu(session: session, model: model, ids: ids)
                    ExploreTagsMenu(onTags: { onTags(ids, $0) })
                }
                Menu {
                    Group {
                        MetadataActions(ids: ids, canEditImage: !asset.isVideo && asset.livePhotoVideoID == nil)
                        PlaceNameAction(model: model, ids: ids)
                        AssetsContextMenu(model: model, ids: [asset.id] + ids.filter { $0 != asset.id })
                    }
                    .labelStyle(.titleAndIcon)
                } label: { Label("Edit", systemImage: "slider.horizontal.3") }
                .disabled(session.metadata.busy)
            }
            AssetsExportMenu(ids: ids, model: model)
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
