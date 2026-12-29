import AVKit
import SwiftUI

private struct ViewerShareLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        // The share arrow extends above a low box. Align the artwork inside the same hit area.
        Label(configuration)
            .labelStyle(.iconOnly)
            .font(.system(size: 14.5, weight: .medium))
            .imageScale(.medium)
            .offset(y: -0.5)
            .frame(width: MimichChromeMetrics.primaryControlHeight, height: MimichChromeMetrics.primaryControlHeight)
            .contentShape(Rectangle())
    }
}

/// Single-asset viewer shown in place of the grid (like double-clicking in Photos).
struct AssetViewer: View {
    @Environment(\.mimichTimelineLeadingControl) private var timelineLeadingControl
    @Environment(\.mimichNativePrimaryToolbar) private var nativeToolbar
    @Environment(\.mimichWindowWidth) private var windowWidth
    @Environment(\.mimichPageRoute) private var page
    @Environment(\.mimichCardToolbarRoute) private var cardRoute
    @Environment(\.mimichPrimaryChromeHeight) private var primaryChromeHeight
    @Environment(LibrarySession.self) private var window
    private var session: LibrarySession? { catalog == nil ? window : nil }
    @Environment(PageNavigation.self) private var navigation: PageNavigation?
    let model: AssetGridModel
    private var grid: AssetGridModel? { catalog == nil ? model : nil }
    private var catalog: CatalogMedia? { window.services.catalog }
    @State private var resolvedVideo: (id: String, file: MediaDownload?)?
    @State private var originalID: String?
    @State private var rendition: ViewerRendition?
    private var videoCache: ManagedMediaSync? { catalog?.launch.mediaSync ?? window.services.mediaSync }
    private var localVideo: MediaDownload? { resolvedVideo?.id == item.id ? resolvedVideo?.file : nil }
    private var resolvingVideo: Bool {
        item.isVideo && videoCache.map { $0.selection.video != .poster } == true && resolvedVideo?.id != item.id
    }
    private var imageRevision: Int { session?.metadata.imageRevision ?? 0 }
    let item: AssetItem
    @Binding var playLive: Bool
    @Binding var sphereID: String?
    @State private var canvasHeight: CGFloat = 0
    let onDelete: ([String]) -> Void
    var onTags: ([String], Bool) -> Void = { _, _ in }
    /// ⌫ in an album: takes the photo out of it.
    var onRemove: ([String]) -> Void = { _ in }
    /// The toolbar's zoom buttons, ⌘+ and ⌘−.
    var zoomRequest: PhotoZoomRequest?
    /// Z, which the page turns into a zoom request.
    var onZoom: (PhotoZoomRequest.Zoom) -> Void = { _ in }
    /// The face boxes to draw, while the page shows face names.
    var faces: [PeopleFace] = []
    var closeAction: (() -> Void)?
    var manageFaces: (() -> Void)?
    var pull: Binding<ViewerPull> = .constant(ViewerPull())

    @Environment(\.viewerContext) private var viewer
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("mimich.autoplayVideo") private var autoplay = true
    @AppStorage("mimich.livePhotoSound") private var livePhotoSound = false
    @AppStorage(PhotoFaces.shownKey) private var faceNamesShown = false
    var isPresentation = false
    var showsMedia = true
    var flyingSphere = false
    var showsControls = true
    @FocusState private var isFocused: Bool
    private enum LiveHold { case keyboard, pointer }
    @State private var liveHold: LiveHold?
    @State private var videoToggle = false
    @State private var isZoomed = false
    @State private var pagePosition = ViewerPagePosition()
    @State private var pageSize = CGSize.zero
    @State private var pendingSteps: [Int] = []
    @State private var stepTask: Task<Void, Never>?
    private var pageFraction: CGFloat { pagePosition.fraction }
    @State private var turnID: UUID?
    @State private var landing: (id: String, outgoing: AssetItem, distance: Int, spring: ViewerPageSpring)?
    @State private var stackID: String?

    private var playback: MemoryPlayback? { isPresentation ? nil : model.memoryPlayback }
    private var returning: Bool { !isPresentation && model.viewerID == nil }

    private var memoryPlaying: Bool {
        guard !returning, let playback else { return false }
        return pageFraction == 0 && pull.wrappedValue.distance == 0 && model.infoSwipeProgress == 0 &&
            playback.status == .playing && !playback.editing && viewer?.window == nil &&
            window.sharing.presentation == nil && window.metadata.presentation == nil &&
            model.infoAnchor == nil && model.lastError == nil && !isZoomed && !playLive && stackID == nil
    }

    private var timedSlide: String? {
        guard memoryPlaying else { return nil }
        // Poster-only videos advance on the same timer as still images.
        if item.isVideo, catalog == nil || resolvingVideo || localVideo != nil { return nil }
        return item.id
    }

    private var controlsOpacity: Double { showsControls ? 1 - pull.wrappedValue.progress : 0 }

    var body: some View {
        let placeRequest = !isPresentation && viewer?.window == nil && model.viewerID == item.id ? grid?.placeRequest : nil
        media.anchorPreference(key: ViewerFrameAnchors.self, value: .bounds) { anchor in
            isPresentation ? [:] : [ViewerFrameAnchors.stageKey: anchor]
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if !isPresentation {
                if nativeToolbar { Color.clear.frame(height: primaryChromeHeight) }
                else { header.opacity(controlsOpacity) }
            }
        }
        .onPreferenceChange(ViewerRenditionKey.self) { rendition = $0 }
        .transformPreference(MimichPageToolbarKey.self) { toolbar in
            if !isPresentation, !returning, nativeToolbar, let route = cardRoute ?? page {
                toolbar.viewers[route] = viewerTools
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isPresentation {
                // Move the controls without changing the fitted image's available height.
                inlineFilmstrip
                    .opacity(controlsOpacity)
                    .offset(y: reduceMotion ? 0 : 12 * (1 - controlsOpacity))
            }
        }
        .clipped()
        .coordinateSpace(name: "photoCanvas")
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { canvasHeight = $0 }
        .deferredContextMenu {
            if !item.isVideo {
                Button(originalID == item.id ? "Show Current Version" : "Load Original", systemImage: "photo") {
                    originalID = originalID == item.id ? nil : item.id
                }
                Divider()
            }
            if isPresentation, let viewer {
                if !item.isVideo {
                    Button("Copy Image", systemImage: "photo") { viewer.copy() }
                    Button("Copy Original Image", systemImage: "photo.on.rectangle") { viewer.copy(original: true) }
                }
                Button("Copy as File", systemImage: "doc") { viewer.copy(asFile: true) }
                Divider()
            }
            if isPresentation, let model = grid {
                Button { model.infoAnchor = .fullScreen } label: { Label("Info", systemImage: "info.circle") }
                if model.source != .locked { Button("Show in All Photos", systemImage: "photo.on.rectangle.angled") { viewer?.showInLibrary() } }
                AssetsExportMenu(ids: [item.id], model: model)
                if model.canMutate([item.id]), model.source != .locked {
                    Button("Move to Locked Folder", systemImage: "lock") { Task { await model.moveToLockedFolder([item.id]) } }
                }
            } else if let model = grid {
                AssetActionsMenu(model: model, asset: item, ids: [item.id], onDelete: onDelete, onTags: onTags)
            }
        }
        .allowsHitTesting(showsMedia)
        .accessibilityHidden(!showsMedia)
        .focusable(!returning)
        .focused($isFocused)
        .focusEffectDisabled()
        .onAppear {
            isFocused = true
            if let session { MimichPerformanceTrace.memoryCheckpoint("viewerOpened", session: session) }
        }
        .onDisappear {
            endLiveHold()
            cancelSteps()
            resetSwipe()
            if let session { MimichPerformanceTrace.memoryCheckpoint("viewerClosed", session: session) }
        }
        .onChange(of: item.id) {
            originalID = nil
            endLiveHold()
            if let landing, landing.id == item.id { settleSwipe(landing.spring.animation) } else { resetSwipe() }
            isZoomed = false
            MimichUITrace.changed("viewer.asset")
            if let session { MimichPerformanceTrace.memoryCheckpoint("viewerAssetChanged", session: session) }
        }
        .onChange(of: swipeEnabled) { if !swipeEnabled && !returning { resetSwipe() } }
        .onChange(of: reduceMotion) { resetSwipe() }
        .onChange(of: isFocused) { if !isFocused { endLiveHold(.keyboard) } }
        .onChange(of: appearsActive) { if !appearsActive { endLiveHold() } }
        .onChange(of: isZoomed) { if isZoomed { endLiveHold(.pointer) } }
        .onKeyPress(phases: [.down, .repeat, .up], action: handleKey)
        // ⌫ is the key of the Edit menu's Delete, which takes it before the viewer sees it.
        .onDeleteCommand { delete(command: false) }
        .onExitCommand { dismissAsset() }
        .sheet(isPresented: Binding(get: { stackID != nil }, set: { if !$0 { stackID = nil } })) {
            if let stackID, let model = grid { AssetsStackBrowser(stackID: stackID, model: model) }
        }
        .task(id: item.id) { await prefetchNeighbours() }
        .task(id: "\(item.id)-\(videoCache?.selection.video.name ?? "")") {
            resolvedVideo = nil
            guard item.isVideo, let videoCache, videoCache.selection.video != .poster else { return }
            let file = await videoCache.reader.movie(item.id)
            guard !Task.isCancelled, catalog?.launch.lease.valid != false else { return }
            resolvedVideo = (item.id, file)
        }
        .task(id: timedSlide) {
            guard let id = timedSlide, let playback else { return }
            do {
                try await Task.sleep(for: .seconds(playback.duration))
                // Hold the current photo while a slow preview finishes loading.
                if let next = await model.neighbor(of: id, delta: 1), !next.isVideo {
                    _ = await window.pipeline.thumbnail(next.id, size: .preview)
                }
                try Task.checkCancellation()
                playback.advance(from: id, in: model)
            } catch {}
        }
        .task(id: placeRequest) {
            if let placeRequest { await grid?.resolveViewerPlace(placeRequest) }
        }
    }

    /// As in Photos: ⌘⌫ deletes; ⌫ takes the photo out of an album, and deletes it elsewhere.
    private func delete(command: Bool) {
        guard let model = grid else { return }
        if command || model.source.albumID == nil { onDelete([item.id]) } else { onRemove([item.id]) }
    }

    private var media: some View {
        ZStack {
            // Reserve the stage while the window material shows through around the media.
            if !isPresentation { Color.clear.ignoresSafeArea() }

            GeometryReader { geometry in
                let width = geometry.size.width
                let travel = ViewerPagePosition.travel(in: geometry.size)
                ViewerPageTrack(animatableData: pageFraction) { fraction in
                    let step = fraction < 0 ? -1 : 1
                    mediaItem
                        .id("\(item.id)-\(imageRevision)")
                        .transition(mediaTransition)
                        .frame(width: width, height: geometry.size.height)
                        .offset(x: -fraction * travel)
                    if fraction != 0, let neighbor = landing?.outgoing ?? neighbour(step) {
                        preview(neighbor)
                            .id(neighbor.id)
                            .frame(width: width, height: geometry.size.height)
                            .offset(x: (CGFloat(step) - fraction) * travel)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                            .transition(.identity)
                    }
                }
            }
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { pageSize = $0 }
            .scaleEffect(pull.wrappedValue.scale)
            .offset(y: pull.wrappedValue.distance)
            .opacity(showsMedia || flyingSphere ? 1 : 0)

            if !isPresentation {
                HStack {
                    navButton("chevron.left", delta: -1)
                    Spacer()
                    navButton("chevron.right", delta: 1)
                }
                .padding(.horizontal, 16)
                .opacity(controlsOpacity)
            }
        }
        .animation(reduceMotion || isPresentation ? nil : .easeInOut(duration: playback == nil ? 0.26 : 0.5), value: item.id)
        .background(ViewerSwipeNavigation(
            isEnabled: swipeEnabled,
            isCurrent: { [model, id = item.id] in model.viewerID == id },
            infoOpen: { [model] in model.infoAnchor != nil },
            onSwipe: handleSwipe)
            .id(item.id))
    }

    private var swipeEnabled: Bool {
        showsMedia && !isZoomed && (isPresentation || viewer?.window == nil) && stackID == nil
    }

    /// A peek uses a still, including for video. Only the committed asset owns playback and HDR work.
    @ViewBuilder private func preview(_ asset: AssetItem) -> some View {
        if let image = window.pipeline.viewerPreview(asset.id) {
            Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit()
        } else {
            RemoteThumbnail(pipeline: window.pipeline, assetID: asset.id)
                .aspectRatio(max(0.2, min(5, asset.ratio)), contentMode: .fit)
        }
    }

    private func neighbour(_ step: Int) -> AssetItem? {
        let items = model.filmstrip(around: item.id, radius: 1)
        guard let index = items.firstIndex(where: { $0.id == item.id }),
              items.indices.contains(index + step) else { return nil }
        return items[index + step]
    }

    private func handleSwipe(_ action: ViewerSwipeTracker.Action, viewport: CGSize) {
        if stepTask != nil { cancelSteps() }
        switch action {
        case .drag(let offset):
            endLiveHold()
            guard !reduceMotion, !isPresentation else { return }
            if turnID != nil || landing != nil || offset == .zero { resetSwipe() }
            if offset.width != 0 {
                let step = offset.width < 0 ? 1 : -1
                pagePosition.drag(offset.width, viewport: viewport, hasNeighbor: neighbour(step) != nil)
            } else if offset.height > 0 {
                pull.wrappedValue = ViewerPull(distance: offset.height, height: viewport.height)
            }
        case .dragInfo(let progress):
            guard !reduceMotion else { return }
            if turnID != nil || landing != nil { resetSwipe() }
            model.infoSwipeProgress = progress
        case .showInfo, .hideInfo:
            model.infoAnchor = action == .showInfo ? (isPresentation ? .fullScreen : .viewer) : nil
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { model.infoSwipeProgress = 0 }
        case .cancel(let velocity):
            if pageFraction == 0 { settleSwipe() }
            else { settleSwipe(pagePosition.release(velocity: velocity, viewport: viewport).animation) }
        case .dismiss: dismissAsset()
        case .navigate(let delta, let velocity):
            if isPresentation { viewer?.stepWithoutWrapping(delta); return }
            if reduceMotion { step(delta); return }
            if let next = neighbour(delta) {
                commitPage(to: next, step: delta, from: pagePosition, velocity: velocity, viewport: viewport)
            } else {
                // A swipe can beat the prefetch across a section or server page boundary.
                let token = UUID()
                turnID = token
                Task {
                    let next = await model.neighbor(of: item.id, delta: delta)
                    guard turnID == token, model.viewerID == item.id else { return }
                    // A delayed page or a resisted edge has no remaining flick momentum.
                    if let next { commitPage(to: next, step: delta, from: pagePosition, velocity: 0, viewport: viewport) }
                    else { settleSwipe(pagePosition.release(velocity: 0, viewport: viewport).animation) }
                }
            }
        }
    }

    private func commitPage(to next: AssetItem, step: Int, from start: ViewerPagePosition, velocity: CGFloat, viewport: CGSize) {
        // A burst of keys can skip several assets before a single frame is drawn.
        // Slide the actual outgoing page once and move the strip the full distance.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            turnID = nil
            var position = start
            position.advance(step.signum())
            pagePosition = position
            landing = (next.id, item, abs(step), position.release(velocity: velocity, viewport: viewport))
            model.viewerDirection = step.signum()
            model.open(next.id)
        }
    }

    private func settleSwipe(_ animation: Animation = .smooth(duration: 0.24)) {
        let token = UUID()
        turnID = token
        withAnimation(reduceMotion ? nil : animation, completionCriteria: .removed) {
            pagePosition = ViewerPagePosition()
            pull.wrappedValue = ViewerPull()
            model.infoSwipeProgress = 0
        } completion: {
            guard turnID == token, model.viewerID == item.id else { return }
            resetSwipe()
        }
    }

    private func resetSwipe() {
        turnID = nil
        landing = nil
        pagePosition = ViewerPagePosition()
        pull.wrappedValue = ViewerPull()
        model.infoSwipeProgress = 0
    }

    private var mediaTransition: AnyTransition {
        if reduceMotion || isPresentation { return .identity }
        if playback != nil { return .opacity }
        let forward = model.viewerDirection >= 0
        return .asymmetric(insertion: .move(edge: forward ? .trailing : .leading),
                           removal: .move(edge: forward ? .leading : .trailing))
    }

    @ViewBuilder private var mediaItem: some View {
        ZStack {
            if (returning && !flyingSphere) || (viewer?.window != nil && !isPresentation) {
                Color.clear
            } else if resolvingVideo {
                RemoteThumbnail(pipeline: window.pipeline, assetID: item.id, size: .thumbnail)
                    .aspectRatio(item.ratio, contentMode: .fit)
            } else if item.isVideo, localVideo != nil || catalog == nil {
                AssetVideoPlayer(client: window.client, assetID: item.id, localFile: localVideo,
                                sourceGrid: isPresentation ? nil : grid,
                                showsFullScreenToggle: !isPresentation,
                                playing: videoPlaying, videoToggle: videoToggle,
                                posterPipeline: window.pipeline, posterRatio: item.ratio,
                                fitsVideoFrame: !isPresentation,
                                onFinished: videoFinished,
                                onProgress: { viewer?.videoStalledElapsed = 0 },
                                onFailed: {
                                    if let playback { playback.advance(from: item.id, in: model) }
                                    else if viewer?.slideshow == true && viewer?.paused != true { viewer?.step(1) }
                                })
                    .id("\(item.id)-\(playback?.replay ?? viewer?.playbackGeneration ?? 0)")
                    .viewerVideoDrag(session, id: item.id)
            } else {
                ZoomableImage(item: item, model: grid, catalog: catalog, rotation: viewer?.rotation ?? 0, faces: faces,
                              canvasHeight: canvasHeight, settled: showsMedia && landing == nil && turnID == nil &&
                                pageFraction == 0 && pull.wrappedValue.distance == 0 && model.viewerID == item.id,
                              flyingSphere: flyingSphere, sphereID: $sphereID, isZoomed: $isZoomed,
                              zoomRequest: zoomRequest, originalID: $originalID) { pressed in
                    guard model.viewerID == item.id else { return }
                    if pressed { beginLiveHold(.pointer) } else { endLiveHold(.pointer) }
                }
                    .id(item.id)
                if playLive, let session, let videoID = item.livePhotoVideoID {
                    AssetVideoPlayer(
                        client: session.client, assetID: videoID,
                        showsControls: false, muteOverride: !livePhotoSound,
                        posterRatio: item.ratio, fitsVideoFrame: true,
                        onFinished: finishLivePhoto, onFailed: finishLivePhoto)
                        .id(videoID)
                        .allowsHitTesting(false)
                }
                if !item.isVideo, item.livePhotoVideoID != nil, !isZoomed, grid != nil {
                    let rotated = abs((viewer?.rotation ?? 0) % 180) == 90
                    Color.clear
                        .aspectRatio(rotated ? 1 / item.ratio : item.ratio, contentMode: .fit)
                        .allowsHitTesting(false)
                        .overlay(alignment: .bottomLeading) { livePhotoIndicator.padding(12) }
                        .opacity(isPresentation && viewer?.controlsVisible == false ? 0 : controlsOpacity)
                }
            }
        }
    }

    private var livePhotoIndicator: some View {
        Button { livePhotoSound.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: "livephoto")
                    .font(.system(size: 19, weight: .medium))
                    .symbolEffect(.pulse, isActive: playLive && !reduceMotion)
                Image(systemName: livePhotoSound ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 16)
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .contentShape(Capsule())
        }
        .buttonStyle(MimichControlStyle())
        .adaptiveGlass(in: .capsule, interactive: true)
        .accessibilityLabel("Play Live Photos with Sound")
        .accessibilityValue(livePhotoSound ? "Sound on" : "Muted")
        .help("Click to toggle sound. Press and hold the photo to play.")
    }

    private var header: some View {
        ZStack {
            HStack(spacing: MimichChromeMetrics.pillClusterInset) {
                viewerBack
                viewerLeading.adaptiveGlass(in: Capsule(), interactive: true)
                Spacer()
                viewerActions.adaptiveGlass(in: Capsule(), interactive: true)
            }
            viewerTitle.allowsHitTesting(false)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .traceMimichFrame("viewerControls")
    }

    private var viewerTools: MimichViewerTools {
        MimichViewerTools(item: item, place: playback?.memory.title ?? placeTitle, isPrivate: grid?.source == .locked,
                          back: AnyView(viewerBack),
                          leading: AnyView(viewerLeading),
                          title: item.date == nil && playback == nil && placeTitle == nil ? nil : AnyView(viewerTitle),
                          actions: AnyView(viewerActions.environment(window)))
    }

    private var viewerBack: some View {
        MimichBackButton(action: dismissAsset)
            .traceMimichElement(.viewerBack)
    }

    private var viewerLeading: some View {
        MimichToolbarButtonGroup {
            if !item.isVideo {
                zoomButton("Zoom Out", symbol: "minus", zoom: .zoomOut)
                zoomButton("Zoom In", symbol: "plus", zoom: .zoomIn)
            }
            ViewerQualityLabel(id: item.id, rendition: $rendition, videoOptionsEdge: item.isVideo ? .top : nil)
            if grid?.source == .locked, let timelineLeadingControl { timelineLeadingControl }
        }
        .traceMimichFrame("viewerLeading", duringPush: true)
    }

    @ViewBuilder private var viewerTitle: some View {
        if item.date != nil || playback != nil || placeTitle != nil {
            let place = grid?.isTrashPreview == true ? nil : placeTitle
            let dateOnly = place == nil && playback == nil
            let showsPin = place != nil && playback == nil
            VStack(spacing: 1) {
                if let playback {
                    Label(playback.memory.title, systemImage: "sparkles.rectangle.stack").labelStyle(MimichIconLabelStyle()).font(.headline)
                } else if let place {
                    viewerPlaceRow(place)
                }
                if let date = item.date {
                    Text("\(ImmichDate.day(date)) · \(ImmichDate.time(date))")
                        .font(dateOnly ? .headline : .caption)
                        .minimumScaleFactor(showsPin ? 0.9 : 1)
                        .contentTransition(.interpolate)
                        .id(dateOnly)
                        .transition(.opacity)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, showsPin ? 23 : 0)
            .frame(idealWidth: 180, maxWidth: 240)
            .overlay(alignment: .leading) {
                if showsPin {
                    Image(systemName: MimichSymbol.location).mimichIcon(.inline).accessibilityHidden(true)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: MimichChromeMetrics.primaryPillHeight)
            .adaptiveGlass(in: Capsule())
            .animation(.easeInOut(duration: 0.2), value: dateOnly)
            .traceMimichFrame("viewerTitle", duringPush: true)
        }
    }

    private func viewerPlaceRow(_ place: String) -> some View {
        let settled = !isPresentation && viewer?.window == nil && grid?.placeRequest != nil
            && grid?.fetchedViewerPlace(item.id) == true
        // Only the text moves. Give the pin and date fixed positions even for long names.
        return ZStack {
            Text(verbatim: place)
                .id(place)
                .transition(reduceMotion ? .opacity : .push(from: .bottom))
        }
        .font(.headline)
        .frame(maxWidth: .infinity)
        .clipped()
        .animation(settled ? .easeInOut(duration: 0.25) : nil, value: place)
        .id(item.id)
        .transition(.opacity)
    }

    @ViewBuilder private var viewerActions: some View {
        if catalog != nil {
            MimichToolbarButtonGroup {
                AssetInfoButton(model: model, anchor: .viewer, step: step)
            }
        } else if model.isTrashPreview, let navigation {
            HStack(spacing: 2) {
                AssetInfoButton(model: model, anchor: .viewer, step: step)
                Button { navigation.select(.trash) } label: {
                    Label("Open Trash", systemImage: "trash")
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 8).frame(height: MimichChromeMetrics.primaryPillHeight)
                        .contentShape(Capsule())
                }
                .buttonStyle(MimichControlStyle())
            }
        } else if let model = grid {
            viewerActionButtons(model)
        }
    }

    private func viewerActionButtons(_ model: AssetGridModel) -> some View {
        MimichToolbarButtonGroup(spacing: MimichChromeMetrics.viewerToolSpacing(windowWidth: windowWidth)) {
            AssetInfoButton(model: model, anchor: .viewer, step: step)
            if model.source != .locked, model.source != .trash {
                SharingMenu(assetIDs: [item.id], allowPublicLinks: model.canMutate([item.id]))
                    .labelStyle(ViewerShareLabel())
                    .help("Share")
                    .traceMimichElement(.viewerShare)
            }
            if model.canMutate([item.id]) {
                Button { Task { await model.toggleFavorite([item.id]) } } label: {
                    MimichToolbarIcon(title: item.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                                      symbol: item.isFavorite ? "heart.fill" : "heart")
                }
                .traceMimichElement(.favorite)
            }
            Menu {
                if let playback {
                    MemoryActions(playback: playback, model: model, assetID: item.id)
                    Divider()
                }
                if let stackCount = item.stackCount {
                    Button { openStack() } label: {
                        Label("Browse Stack (\(stackCount))", systemImage: "square.stack.3d.up")
                    }
                }
                if item.livePhotoVideoID != nil {
                    Toggle(isOn: $playLive) { Label("Play Live Photo", systemImage: "livephoto") }
                }
                if let manageFaces {
                    Toggle(isOn: $faceNamesShown) { Label("Face Names", systemImage: "person.crop.rectangle") }
                    Button(action: manageFaces) { Label("Manage Faces", systemImage: "person.2") }
                }
                if item.stackCount != nil || item.livePhotoVideoID != nil || manageFaces != nil { Divider() }
                AssetActionsMenu(model: model, asset: item, ids: [item.id], onDelete: onDelete, onTags: onTags)
            } label: {
                MimichToolbarIcon(title: "More", symbol: "ellipsis")
            }
            .traceMimichElement(.viewerMore)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .traceMimichFrame("viewerActions", duringPush: true)
    }

    private func openStack() {
        guard let model = grid, let session else { return }
        let id = item.id
        Task {
            do {
                let stack = try await session.client.asset(id).stack
                guard model.viewerID == id else { return }
                stackID = stack?.id
            } catch {
                session.handle(error)
                model.lastError = error.localizedDescription
            }
        }
    }

    private var placeTitle: String? {
        let title = isPresentation || viewer?.window != nil || grid == nil ? item.city : grid?.viewerPlaceTitle(for: item)
        return title.flatMap { $0.isEmpty ? nil : $0 }
    }

    private func zoomButton(_ title: LocalizedStringKey, symbol: String, zoom: PhotoZoomRequest.Zoom) -> some View {
        Button { onZoom(zoom) } label: {
            MimichToolbarIcon(title: title, symbol: symbol)
        }
    }

    @ViewBuilder private var inlineFilmstrip: some View {
        if let playback, let position = model.position(of: item.id) {
            HStack(spacing: 8) {
                Button { playback.toggle(in: model) } label: {
                    switch playback.status {
                    case .playing: MimichToolbarIcon(title: "Pause", symbol: "pause.fill")
                    case .paused: MimichToolbarIcon(title: "Play", symbol: "play.fill")
                    case .finished: MimichToolbarIcon(title: "Replay", symbol: "arrow.counterclockwise")
                    }
                }
                .buttonStyle(MimichControlStyle())
                .adaptiveGlass(in: .circle, interactive: true)
                .frame(width: 72)
                filmstrip
                Text("\(position.item + 1) / \(model.totalCount)")
                    .font(.callout.monospacedDigit())
                    .frame(width: 72)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        } else {
            filmstrip
        }
    }

    @ViewBuilder private func stripImage(_ asset: AssetItem) -> some View {
        RemoteThumbnail(pipeline: window.pipeline, assetID: asset.id)
    }

    private var filmstrip: some View {
        let items = model.filmstrip(around: item.id, radius: 12)
        let peekID = pageFraction == 0 ? nil : landing?.outgoing.id ?? neighbour(pageFraction < 0 ? -1 : 1)?.id
        let width: CGFloat = 56
        let spacing: CGFloat = 6
        return GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: spacing) {
                        ForEach(items) { asset in
                            Button {
                                let current = items.firstIndex { $0.id == item.id } ?? 0
                                let next = items.firstIndex { $0.id == asset.id } ?? current
                                model.viewerDirection = next < current ? -1 : 1
                                cancelSteps()
                                if asset.id != item.id { model.open(asset.id) }
                            } label: {
                                stripImage(asset)
                                    .frame(width: width, height: 42)
                                    .mimichMediaZoom()
                                    .clipped()
                                    .contentShape(Rectangle())
                                    .overlay {
                                        if asset.id == item.id || asset.id == peekID {
                                            Rectangle().strokeBorder(.primary, lineWidth: 2)
                                                .opacity(asset.id == item.id ? 1 - abs(pageFraction) : abs(pageFraction))
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .mimichMediaTarget(enabled: asset.id != item.id && pageFraction == 0 && turnID == nil)
                            .accessibilityLabel(asset.date.map(ImmichDate.long) ?? String(localized: "Asset"))
                            .accessibilityAddTraits(asset.id == item.id ? .isSelected : [])
                            .id(asset.id)
                        }
                    }
                    .padding(.horizontal, max(0, (geometry.size.width - width) / 2))
                }
                .scrollIndicators(.hidden)
                .suppressHoverWhileScrolling()
                // Translate the viewport, so interrupting a slide can't change the scroll anchor.
                .scrollClipDisabled()
                .offset(x: -pageFraction * CGFloat(landing?.distance ?? 1) * (width + spacing))
                .onChange(of: item.id, initial: true) { old, current in
                    withAnimation(reduceMotion || old == current || landing?.id == current ? nil : .smooth(duration: 0.26)) {
                        proxy.scrollTo(current, anchor: .center)
                    }
                }
            }
        }
        .frame(height: 48)
        .clipped()
        .padding(.vertical, 4)
        .accessibilityLabel("Filmstrip")
        .traceMimichElement(.filmstrip)
    }

    private var videoPlaying: Bool {
        if playback != nil { return memoryPlaying }
        return isPresentation ? (viewer?.slideshow != true || viewer?.paused != true) : autoplay
    }

    private var videoFinished: (@MainActor @Sendable () -> Void)? {
        if let playback { return { playback.advance(from: item.id, in: model) } }
        guard let viewer, viewer.slideshow else { return nil }
        return { viewer.step(1) }
    }

    private func navButton(_ symbol: String, delta: Int) -> some View {
        let element: MimichUIElement = delta < 0 ? .viewerPrevious : .viewerNext
        return Button {
            MimichUITrace.action(element, "step")
            step(delta)
        } label: {
            Image(systemName: symbol)
                .mimichIcon(.toolbar)
                .frame(width: 36, height: 36)
                .contentShape(Circle())
        }
        .buttonStyle(MimichControlStyle())
        .adaptiveGlass(in: .circle, interactive: true)
        .opacity(0.9)
        .traceMimichElement(element)
    }

    private func step(_ delta: Int) {
        if isPresentation { viewer?.step(delta); return }
        guard let id = model.viewerID else { return }
        // Repeats can arrive before a section loads. Resolve each relative to the
        // previous result and present only the final destination of a queued burst.
        pendingSteps.append(delta)
        guard stepTask == nil else { return }
        stepTask = Task {
            guard !Task.isCancelled else { return }
            var destination: AssetItem?
            var distance = 0
            while !pendingSteps.isEmpty {
                let step = pendingSteps.removeFirst()
                let next = await model.neighbor(of: destination?.id ?? id, delta: step)
                guard !Task.isCancelled else { return }
                guard model.viewerID == id else { cancelSteps(); return }
                if let next {
                    destination = next
                    distance += step
                }
            }
            stepTask = nil
            guard let next = destination, next.id != id else { return }
            if reduceMotion || playback != nil {
                model.viewerDirection = distance.signum()
                model.open(next.id)
            } else {
                commitPage(to: next, step: distance, from: ViewerPagePosition(), velocity: 0, viewport: pageSize)
            }
        }
    }

    private func cancelSteps() {
        stepTask?.cancel()
        stepTask = nil
        pendingSteps.removeAll()
    }

    private func prefetchNeighbours() async {
        for delta in [1, -1] {
            if let next = await (isPresentation ? viewer?.neighbor(of: item.id, delta: delta) : model.neighbor(of: item.id, delta: delta)), !next.isVideo {
                _ = await session?.pipeline.thumbnail(next.id, size: .preview)
            }
        }
    }

    private func beginLiveHold(_ source: LiveHold) {
        guard grid != nil, item.livePhotoVideoID != nil, !playLive else { return }
        liveHold = source
        playLive = true
    }

    private func endLiveHold(_ source: LiveHold? = nil) {
        guard let liveHold, source == nil || source == liveHold else { return }
        finishLivePhoto()
    }

    private func finishLivePhoto() {
        liveHold = nil
        playLive = false
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        if press.phase == .up {
            guard press.key == .space, liveHold == .keyboard else { return .ignored }
            endLiveHold(.keyboard)
            return .handled
        }
        guard !(NSApp.keyWindow?.firstResponder is NSText) else { return .ignored }
        if press.key == .space {
            guard press.modifiers.isDisjoint(with: [.command, .control, .shift, .option]) else { return .ignored }
            guard press.phase == .down else { return .handled }
        }
        if isPresentation {
            if press.key == .escape { dismissAsset(); return .handled }
            if press.key == .return { return .handled }
            if press.key == .space, viewer?.slideshow == true {
                viewer?.paused.toggle()
                return .handled
            }
        }
        switch press.key {
        case .leftArrow: step(-1)
        case .rightArrow: step(1)
        case .space where !isPresentation && model.memoryPlayback != nil:
            model.memoryPlayback?.toggle(in: model)
        case .space where item.isVideo: videoToggle.toggle()
        case .space: beginLiveHold(.keyboard)
        case .escape, .return: dismissAsset()
        case .delete, .deleteForward:
            guard press.modifiers.isDisjoint(with: [.shift, .option, .control]) else { return .ignored }
            delete(command: press.modifiers.contains(.command))
        default:
            if press.characters == "z", press.modifiers.isEmpty, !item.isVideo {
                onZoom(.toggle) // Photos' Z
            } else if press.characters == ".", let model = grid {
                Task { await model.toggleFavorite([item.id]) }
            } else {
                return .ignored
            }
        }
        return .handled
    }

    private func dismissAsset() {
        if let model = grid, model.infoAnchor != nil { model.infoAnchor = nil; return }
        cancelSteps()
        if isPresentation { viewer?.close() }
        else if let closeAction { closeAction() }
        else { model.viewerID = nil }
    }
}

private struct MemoryActions: View {
    let playback: MemoryPlayback
    let model: AssetGridModel
    let assetID: String

    var body: some View {
        Group {
            if let saved = playback.memory.isSaved {
                Button { Task { await playback.toggleSaved(in: model) } } label: {
                    Label(saved ? "Remove from Saved" : "Save Memory", systemImage: saved ? "bookmark.slash" : "bookmark")
                }
            }
            Button { Task { await playback.removeAsset(assetID, in: model) } } label: {
                Label("Remove from Memory", systemImage: "minus.circle")
            }
        }
        .disabled(playback.editing)
    }
}

/// Zooming the open photo, from the toolbar's buttons, ⌘+ and ⌘−, or Z; each press is a new request.
struct PhotoZoomRequest: Equatable {
    enum Zoom { case zoomIn, zoomOut, toggle }
    let zoom: Zoom
    let generation: Int
}

/// The page's zoom for its open photo, for the View menu's Zoom In and Zoom Out.
struct PhotoZoomAction {
    let zoom: (PhotoZoomRequest.Zoom) -> Void
}

extension ImagePipeline {
    // The first frame after a swipe must match the peek, before the viewer's load task starts.
    func viewerPreview(_ id: String) -> CGImage? {
        cachedThumbnail(id, size: .preview) ?? cachedDisplayThumbnailForTransition(id) ?? cachedThumbnail(id, size: .thumbnail)
    }
}

private extension View {
    @ViewBuilder func viewerVideoDrag(_ session: LibrarySession?, id: String) -> some View {
        if let session { draggable(OriginalTransfer(id: id, isVideo: true, client: session.client)) }
        else { self }
    }

    @ViewBuilder func viewerOriginalDrag(_ session: LibrarySession?, id: String, enabled: Bool) -> some View {
        if let session, session.services.catalog == nil { macOriginalDraggable(OriginalTransfer(id: id, client: session.client), isEnabled: enabled) }
        else { self }
    }
}

/// Shows the cached thumbnail instantly, then the preview, and fetches the original once the
/// user zooms in past 1×. Pinch or double-click to zoom, drag or scroll to pan. On an HDR display, HDR
/// originals are drawn in extended dynamic range over the SDR preview.
private struct ZoomableImage: View {
    @Environment(\.sphereFlightTile) private var sphereFlightTile
    @Environment(LibrarySession.self) private var session: LibrarySession?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: AssetItem
    let model: AssetGridModel?
    let catalog: CatalogMedia?
    @State private var unavailable = false
    let rotation: Int
    var faces: [PeopleFace] = []
    let canvasHeight: CGFloat
    let settled: Bool
    let flyingSphere: Bool
    @Binding var sphereID: String?
    @Binding var isZoomed: Bool
    var zoomRequest: PhotoZoomRequest?
    @Binding var originalID: String?
    @State private var originalUnavailable = false
    @State private var fittedPixels = 0
    @Environment(\.displayScale) private var displayScale
    private var showingOriginal: Bool { originalID == item.id }
    let livePressChanged: (Bool) -> Void
    @GestureState private var holdingPhoto = false
    @AppStorage(HDRPhotos.enabledKey) private var showHDR = true

    @AuditedBitmap(.viewerSDR) private var image: CGImage?
    @AuditedBitmap(.viewerHDR) private var hdrImage: CGImage?
    @State private var hdrCandidate: Bool?
    @State private var hasOriginal = false
    @State private var originalDisplayed = false
    @State private var rendition: ViewerRendition?

    private var visibleRendition: ViewerRendition? {
        guard let hdrImage else { return rendition }
        return ViewerRendition(id: item.id, quality: .original, width: hdrImage.width, height: hdrImage.height, bytes: nil)
    }

    private func display(_ photo: ImagePipeline.ViewerPhoto) {
        image = photo.image
        rendition = ViewerRendition(id: item.id, quality: item.isVideo ? .poster : photo.quality, width: photo.image.width,
                                    height: photo.image.height, bytes: photo.bytes)
    }

    @State private var scale: CGFloat = 1
    @GestureState private var pinch: MagnifyGesture.Value?
    @State private var pointer: CGPoint?
    @State private var fitAnimation = ViewerFitAnimation()
    @State private var offset: CGPoint = .zero
    @State private var dragStart: CGPoint?
    @State private var fillingHeight = false
    @State private var interacted = false
    @State private var spherePreview: (image: CGImage, metadata: SphereMetadata)?
    @State private var opening = SphereOpening.waiting

    private var localPreview: CGImage? { catalog == nil ? nil : session?.pipeline.cachedDisplayThumbnailForTransition(item.id) }
    private var inSphere: Bool { opening == .ready && sphereID == item.id && rotation % 360 == 0 }
    private var waitingForSphere: Bool {
        catalog == nil && item.projection.isCandidate && opening == .waiting && rotation % 360 == 0 && !interacted
    }

    private var displayedScale: CGFloat { min(8, max(1, scale * (pinch?.magnification ?? 1))) }

    var body: some View {
        GeometryReader { geo in
            let swapsAxes = abs(rotation % 180) == 90
            let bitmap = image ?? localPreview ?? session?.pipeline.viewerPreview(item.id)
            let aspect = bitmap.map { Double($0.width) / Double($0.height) } ?? (item.ratio > 0 ? item.ratio : 1)
            let ratio = swapsAxes ? 1 / aspect : aspect
            let fit = AVMakeRect(aspectRatio: CGSize(width: ratio, height: 1), insideRect: CGRect(origin: .zero, size: geo.size))
            let fill = PanoramaFill(fit: fit, viewport: CGSize(width: geo.size.width, height: canvasHeight),
                                    stageTop: geo.frame(in: .named("photoCanvas")).minY)
            let geometry = ViewerZoomGeometry(fit: fit, fill: fill)
            let position = geometry.offset(offset, from: scale, to: displayedScale, around: pinch?.startLocation)
            ZStack {
                if let image = bitmap {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .overlay {
                            if let hdrImage { HDRImageLayer(image: hdrImage).allowsHitTesting(false) }
                        }
                        // On the photo itself, so the boxes zoom and pan with it.
                        .overlay {
                            Group {
                                if rotation % 360 == 0, !faces.isEmpty { PhotoFaceBoxes(faces: faces, zoom: displayedScale) }
                            }
                            .animation(.easeInOut(duration: 0.2), value: faces.isEmpty)
                        }
                        .viewerOriginalDrag(session, id: item.id, enabled: displayedScale <= 1)
                        .simultaneousGesture(livePress, isEnabled: item.livePhotoVideoID != nil && displayedScale <= 1)
                } else if unavailable {
                    ContentUnavailableView("Unavailable Offline", systemImage: "icloud.slash")
                } else if let hash = item.thumbhash, let placeholder = ThumbHash.image(base64: hash) {
                    Image(decorative: placeholder, scale: 1)
                        .resizable()
                        .aspectRatio(item.ratio, contentMode: .fit)
                    ProgressView().controlSize(.large)
                }
            }
            // The photo fades in over its blurred placeholder, and the HDR version over the photo.
            .animation(.easeOut(duration: 0.2), value: image == nil)
            .animation(.easeOut(duration: 0.3), value: hdrImage != nil)
            .frame(width: swapsAxes ? geo.size.height : geo.size.width, height: swapsAxes ? geo.size.width : geo.size.height)
            .rotationEffect(.degrees(Double(rotation)))
            .frame(width: geo.size.width, height: geo.size.height)
            .scaleEffect(displayedScale)
            .offset(x: position.x, y: position.y)
            // Keep gesture locations in the untransformed viewport.
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(magnify(in: geometry))
            .simultaneousGesture(pan(in: geometry), isEnabled: displayedScale > 1)
            .onTapGesture(count: 2) { point in zoom(.toggle, around: point, in: geometry) }
            .onContinuousHover { phase in
                if case .active(let point) = phase { pointer = point } else { pointer = nil }
            }
            .onChange(of: zoomRequest) { _, request in
                if let request, !inSphere { zoom(request.zoom, around: pointer, in: geometry) }
            }
            .background(ViewerScrollPan(isEnabled: !inSphere && displayedScale > 1) { delta in
                fitAnimation.stop()
                pan(to: CGPoint(x: offset.x + delta.width, y: offset.y + delta.height), in: geometry)
            })
            .opacity(waitingForSphere || inSphere || flyingSphere ? 0 : 1)
            .allowsHitTesting(!inSphere && !waitingForSphere)
            .accessibilityHidden(inSphere || waitingForSphere)
            .overlay {
                let size = geo.size
                let frame = sphereFlightTile ?? CGRect(origin: .zero, size: size)
                // Keep Metal at the final drawable size. Only the visible crop moves with the thumbnail.
                ZStack(alignment: .topLeading) {
                    Color.clear.allowsHitTesting(false)
                    panoramaControls(fill)
                }
                .frame(width: size.width, height: size.height)
                .scaleEffect(max(frame.width / max(1, size.width), frame.height / max(1, size.height)))
                .frame(width: frame.width, height: frame.height)
                .clipped()
                .opacity(sphereFlightTile == nil ? 1 : 0)
                .position(x: frame.midX, y: frame.midY)
                if waitingForSphere && !flyingSphere { ProgressView().controlSize(.large) }
            }
            .onChange(of: fill) { old, new in
                guard fillingHeight else { return }
                guard let new else { zoomToFit(); return }
                fitAnimation.stop()
                let progress = offset.x / max(1, old?.travel ?? 0)
                offset = new.position(x: progress * new.travel)
                scale = new.scale
            }
        }
        // The window clips zoomed media. Keep the stage and its controls at the fitted size.
        .overlay(alignment: .topLeading) {
            ViewerPhotoFitButton(scale: displayedScale, onFit: zoomToFit)
                .controlSize(.large)
                .fixedSize()
                .padding(16)
                .allowsHitTesting(displayedScale > 1)
                .accessibilityHidden(displayedScale <= 1)
        }
        .onDisappear { fitAnimation.stop() }
        .onGeometryChange(for: Int.self, of: { [displayScale] geometry in
            let edge = max(geometry.size.width, geometry.size.height) * displayScale
            return min(8192, max(256, Int((edge / 256).rounded(.up)) * 256))
        }) { fittedPixels = $0 }
        .preference(key: ViewerRenditionKey.self, value: visibleRendition)
        .onChange(of: showingOriginal) { originalDisplayed = false }
        .task(id: showingOriginal ? -1 : fittedPixels) {
            if showingOriginal {
                guard let original = await session?.pipeline.originalPhoto(item.id), !Task.isCancelled else {
                    if !Task.isCancelled {
                        MediaSourceTrace.record(.originalUnavailable)
                        originalUnavailable = true
                        originalID = nil
                    }
                    return
                }
                hdrImage = nil
                display(original)
                originalDisplayed = true
                MediaSourceTrace.record(.originalDisplayed)
            } else if fittedPixels > 0 {
                await load()
            }
        }
        .alert("Original Unavailable", isPresented: $originalUnavailable) {
            Button("OK") {}
        } message: {
            Text("The original could not be loaded. Check your connection or cache the original for offline viewing.")
        }
        .onChange(of: holdingPhoto) { livePressChanged(holdingPhoto) }
        .task(id: [showHDR, hasOriginal, showingOriginal]) {
            if !showingOriginal { await loadDetail() }
        }
        .onChange(of: displayedScale) { _, value in if !inSphere { isZoomed = value > 1 } }
        .onChange(of: inSphere) { if !inSphere { isZoomed = displayedScale > 1 } }
        .onChange(of: scale) { _, newValue in
            if newValue > 1.1 { hasOriginal = true }
        }
    }

    @ViewBuilder private func panoramaControls(_ fill: PanoramaFill?) -> some View {
        if let spherePreview, let model, rotation % 360 == 0, item.projection != .flat {
            SpherePhoto(item: item, model: model, preview: spherePreview.image, metadata: spherePreview.metadata,
                        settled: settled, canOpen: !interacted && !holdingPhoto, flatZoomed: displayedScale > 1,
                        zoomRequest: zoomRequest, sphereID: $sphereID, isZoomed: $isZoomed, opening: $opening)
                .onDisappear { opening = .waiting }
        } else if let fill {
            Button("Fill Height") {
                interacted = true
                fillingHeight = true
                animate(to: fill.scale, position: fill.position(x: 0))
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .padding(16)
            .opacity(displayedScale > 1 ? 0 : 1)
            .allowsHitTesting(displayedScale <= 1)
            .accessibilityHidden(displayedScale > 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: displayedScale > 1)
        }
    }

    private func zoom(_ zoom: PhotoZoomRequest.Zoom, around point: CGPoint?, in geometry: ViewerZoomGeometry) {
        interacted = true
        fillingHeight = false
        let target: CGFloat = switch zoom {
        case .zoomIn: min(8, scale * 1.5)
        case .zoomOut: max(1, scale / 1.5)
        case .toggle: scale > 1 ? 1 : 2.5
        }
        if target == 1 { zoomToFit(); return }
        fitAnimation.stop()
        withAnimation(reduceMotion ? nil : .snappy) {
            offset = geometry.offset(offset, from: scale, to: target, around: point)
            scale = target
        }
    }

    private func zoomToFit() {
        fillingHeight = false
        animate(to: 1, position: .zero)
    }

    private func animate(to target: CGFloat, position: CGPoint) {
        let start = (scale: scale, offset: offset)
        dragStart = nil
        fitAnimation.start(on: NSApp.keyWindow?.screen, reduceMotion: reduceMotion) { remaining in
            scale = target + (start.scale - target) * remaining
            offset = CGPoint(x: position.x + (start.offset.x - position.x) * remaining,
                             y: position.y + (start.offset.y - position.y) * remaining)
        }
    }

    private func pan(to point: CGPoint, in geometry: ViewerZoomGeometry) {
        if fillingHeight, let fill = geometry.fill, scale == fill.scale {
            offset = fill.position(x: point.x)
        } else {
            fillingHeight = false
            offset = geometry.bounded(point, at: scale)
        }
    }

    // Keep the hold active through mouse-up. GestureState also resets on cancellation.
    private var livePress: some Gesture {
        LongPressGesture(minimumDuration: 0.12, maximumDistance: 8)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .updating($holdingPhoto) { phase, held, _ in
                if case .second(true, _) = phase { held = true }
            }
    }

    private func magnify(in geometry: ViewerZoomGeometry) -> some Gesture {
        MagnifyGesture()
            .updating($pinch) { value, state, _ in state = value }
            .onChanged { _ in
                interacted = true
                fillingHeight = false
                fitAnimation.stop()
            }
            .onEnded { value in
                let target = min(8, max(1, scale * value.magnification))
                offset = geometry.offset(offset, from: scale, to: target, around: value.startLocation)
                scale = target
            }
    }

    private func pan(in geometry: ViewerZoomGeometry) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                guard scale > 1 else { return }
                fitAnimation.stop()
                let start = dragStart ?? offset
                dragStart = start
                pan(to: CGPoint(x: start.x + value.translation.width, y: start.y + value.translation.height), in: geometry)
            }
            .onEnded { _ in dragStart = nil }
    }

    private func load() async {
        guard let pipeline = session?.pipeline else { return }
        if image == nil { image = pipeline.viewerPreview(item.id) }
        let result = await pipeline.viewerPhoto(item.id, fittedPixels: fittedPixels)
        guard !Task.isCancelled, catalog?.launch.lease.valid != false else { return }
        guard let preview = result else {
            unavailable = catalog != nil
            opening = .unavailable
            return
        }
        if !originalDisplayed || !hasOriginal { display(preview) }
        guard let metadata = preview.sphere, metadata.fullCanvas else { opening = .unavailable; return }
        spherePreview = (preview.image, metadata)
    }

    /// Caps a zoomed HDR bitmap (8 bytes per pixel) at about 230 MB.
    private static let zoomedHDRPixelSize = 6144

    /// HDR original when the setting, display and photo allow it (re-decoded larger once zoomed),
    /// otherwise the SDR original once zoomed. One task, restarted when either input changes,
    /// so a zoom during the HDR load doesn't download the original twice.
    private func loadDetail() async {
        guard let session else { return }
        if let catalog {
            if hasOriginal, let detail = await session.pipeline.viewerPhoto(item.id, originalLimit: 8192),
               !Task.isCancelled, catalog.launch.lease.valid {
                originalDisplayed = true
                display(detail)
            }
            return
        }
        var hdr: CGImage?
        if showHDR, HDRPhotos.displaySupportsHDR, await isHDRCandidate() {
            let size = hasOriginal ? Self.zoomedHDRPixelSize : HDRPhotos.screenPixelSize
            hdr = await session.pipeline.hdrOriginal(item.id, maxPixelSize: size)
        }
        guard !Task.isCancelled else { return }
        hdrImage = hdr
        if hdr != nil {
            MimichPerformanceTrace.memoryCheckpoint("viewerHDRReady", session: session)
        } else if hasOriginal, let original = await session.pipeline.originalPhoto(item.id, edited: true), !Task.isCancelled {
            originalDisplayed = true
            display(original)
            MimichPerformanceTrace.memoryCheckpoint("viewerOriginalReady", session: session)
        }
    }

    /// Immich doesn't flag HDR photos; skip formats that can't be HDR before downloading.
    private func isHDRCandidate() async -> Bool {
        if let hdrCandidate { return hdrCandidate }
        if item.projection.isCandidate && !hasOriginal { return false }
        guard let asset = await model?.viewerAsset(item.id), !Task.isCancelled else { return false }
        if asset.photoProjection.isCandidate && !hasOriginal { return false }
        hdrCandidate = HDRPhotos.mayContainHDR(mimeType: asset.originalMimeType)
        return hdrCandidate ?? false
    }
}

struct AssetVideoPlayer: View {
    @Environment(LibrarySession.self) private var session: LibrarySession?
    let client: ImmichClient
    let assetID: String
    var localFile: MediaDownload?
    var sourceGrid: AssetGridModel?
    var showsControls = true
    var showsFullScreenToggle = false
    var muteOverride: Bool?
    var playing = true
    var videoToggle = false
    var posterPipeline: ImagePipeline?
    var posterRatio = 1.0
    var fitsVideoFrame = false
    var onFinished: (@MainActor @Sendable () -> Void)?
    var onProgress: (@MainActor @Sendable () -> Void)?
    var onFailed: (@MainActor @Sendable () -> Void)?
    @State private var error: String?
    @State private var displayReady = false
    @State private var rendition: ViewerRendition?
    @State private var presentationRatio: CGFloat?

    var body: some View {
        if let error {
            Label(error, systemImage: "exclamationmark.triangle").padding()
        } else {
            ZStack {
                if !displayReady, let posterPipeline {
                    Color.clear
                        .overlay {
                            if let image = posterPipeline.viewerPreview(assetID) {
                                Image(decorative: image, scale: 1).resizable().scaledToFit()
                            } else {
                                RemoteThumbnail(pipeline: posterPipeline, assetID: assetID, size: .preview)
                                    .aspectRatio(max(0.2, min(5, posterRatio)), contentMode: .fit)
                            }
                        }
                        .accessibilityHidden(true)
                }
                if fitsVideoFrame && showsControls {
                    // Keep the fitted stage for 1× and let a pinch use the space behind both bars.
                    GeometryReader { stage in
                        GeometryReader { canvas in
                            let rest = stage.frame(in: .global)
                            let full = canvas.frame(in: .global)
                            player(top: rest.minY - full.minY, bottom: full.maxY - rest.maxY)
                        }
                        .ignoresSafeArea(.container, edges: .vertical)
                    }
                } else if fitsVideoFrame {
                    // Previews and Live Photos always stay fitted.
                    Color.clear.overlay {
                        player().aspectRatio(videoRatio, contentMode: .fit)
                    }
                } else {
                    player()
                }
            }
            .preference(key: ViewerRenditionKey.self, value: rendition)
        }
    }

    private var videoRatio: CGFloat { presentationRatio ?? max(0.2, min(5, posterRatio)) }

    private func player(top: CGFloat = 0, bottom: CGFloat = 0) -> some View {
        VideoPlayerView(client: client, assetID: assetID, localFile: localFile, showsControls: showsControls,
                        sourceGrid: sourceGrid,
                        fittedRatio: fitsVideoFrame && showsControls ? videoRatio : nil,
                        topInset: max(0, top), bottomInset: max(0, bottom),
                        showsFullScreenToggle: showsFullScreenToggle, muteOverride: muteOverride,
                        playing: playing, videoToggle: videoToggle,
                        onFinished: onFinished, onProgress: onProgress, onFailed: { failure in
            if client.proxy != nil { error = failure?.localizedDescription ?? String(localized: "Couldn’t stream this video through the proxy.") }
            onFailed?()
        }, onDisplayReady: { size in
            if fitsVideoFrame, size.width > 0, size.height > 0 {
                presentationRatio = size.width / size.height
            }
            if size.width.isFinite, size.height.isFinite {
                rendition = ViewerRendition(id: assetID, quality: localFile?.quality ?? .playback,
                                            width: Int(size.width), height: Int(size.height), bytes: localFile?.byteCount)
            }
            displayReady = true
        }, onLifecycle: { [weak session = self.session] phase in
            if let session { MimichPerformanceTrace.memoryCheckpoint(phase, session: session) }
        })
        .opacity(displayReady || (!fitsVideoFrame && posterPipeline == nil) ? 1 : 0)
    }
}

/// Sound settings persist across assets and app launches.
struct VideoPlayerView: NSViewRepresentable {
    @Environment(LibrarySession.self) private var session: LibrarySession?
    @Environment(PageNavigation.self) private var navigation: PageNavigation?
    let client: ImmichClient
    let assetID: String
    var localFile: MediaDownload?
    var showsControls = true
    var sourceGrid: AssetGridModel?
    var fittedRatio: CGFloat?
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = 0
    var showsFullScreenToggle = false
    var muteOverride: Bool?
    var playing = true
    var videoToggle = false
    var onFinished: (@MainActor @Sendable () -> Void)?
    var onProgress: (@MainActor @Sendable () -> Void)?
    var onFailed: (@MainActor @Sendable (Error?) -> Void)?
    var onDisplayReady: (@MainActor @Sendable (CGSize) -> Void)?
    var onLifecycle: (@MainActor @Sendable (String) -> Void)?
    @AppStorage("viewer.videoLoop") private var loop = false
    @AppStorage("viewer.videoSpeed") private var speed = 1.0

    func makeNSView(context: Context) -> ViewerVideoViewport {
        let coordinator = context.coordinator
        if let sourceGrid {
            coordinator.session = session
            coordinator.grid = sourceGrid
            coordinator.navigation = navigation
            coordinator.route = navigation?.item
        }
        if let view = coordinator.detachedView, let player = view.player, let item = player.currentItem {
            let viewport = ViewerVideoViewport(frame: .zero, playerView: view)
            coordinator.detachedView = nil
            coordinator.playing = playing
            coordinator.videoToggle = videoToggle
            coordinator.speed = speed
            updateNSView(viewport, context: context)
            coordinator.observeDisplay(view, player: player, item: item)
            // During PiP the inline layer may stay unready until AVKit has a visible destination.
            Task { @MainActor [weak coordinator] in coordinator?.onDisplayReady?(item.presentationSize) }
            return viewport
        }
        let viewport = ViewerVideoViewport(frame: .zero)
        let view = viewport.playerView
        if sourceGrid != nil { view.pictureInPictureDelegate = coordinator }
        view.controlsStyle = showsControls ? .floating : .none
        view.allowsMagnification = showsControls && fittedRatio == nil
        view.allowsPictureInPicturePlayback = showsControls
        view.showsFullScreenToggleButton = showsControls && showsFullScreenToggle
        view.videoGravity = .resizeAspect
        let asset: AVURLAsset
        if let localFile {
            coordinator.localFile = localFile
            asset = AVURLAsset(url: localFile.url, options: [
                AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)
            ])
        } else if client.proxy != nil {
            let loader = ProxyVideoResourceLoader(client: client, assetID: assetID)
            asset = AVURLAsset(url: loader.url, options: [
                AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)
            ])
            asset.resourceLoader.setDelegate(loader, queue: .main)
            context.coordinator.loader = loader
        } else {
            asset = AVURLAsset(url: client.videoURL(assetID), options: [
                "AVURLAssetHTTPHeaderFieldsKey": client.credential?.headers ?? [:]
            ])
        }
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        if client.proxy != nil { player.automaticallyWaitsToMinimizeStalling = false }
        player.isMuted = muteOverride ?? UserDefaults.standard.bool(forKey: "viewer.videoMuted")
        if muteOverride == nil {
            player.volume = UserDefaults.standard.object(forKey: "viewer.videoVolume") as? Float ?? 1
        }
        view.player = player
        context.coordinator.videoToggle = videoToggle
        context.coordinator.onFailed = onFailed
        context.coordinator.onDisplayReady = onDisplayReady
        context.coordinator.onLifecycle = onLifecycle
        context.coordinator.observe(player, item: item, persistSound: muteOverride == nil)
        context.coordinator.observeDisplay(view, player: player, item: item)
        updateNSView(viewport, context: context)
        context.coordinator.traceLifecycle("videoAttached")
        return viewport
    }

    func updateNSView(_ viewport: ViewerVideoViewport, context: Context) {
        viewport.fittedRatio = fittedRatio
        viewport.stageInsets = NSEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)
        let view = viewport.playerView
        let coordinator = context.coordinator
        coordinator.onFinished = onFinished
        coordinator.onProgress = onProgress
        coordinator.onFailed = onFailed
        coordinator.onDisplayReady = onDisplayReady
        coordinator.onLifecycle = onLifecycle
        coordinator.loop = loop && showsControls
        if let muteOverride, view.player?.isMuted != muteOverride { view.player?.isMuted = muteOverride }
        let rate = showsControls ? speed : 1.0
        if coordinator.playing != playing || coordinator.speed != rate {
            coordinator.playing = playing
            coordinator.speed = rate
            if playing { view.player?.playImmediately(atRate: Float(rate)) } else { view.player?.pause() }
        }
        // Native controls can change playback independently of the autoplay preference.
        if coordinator.videoToggle != videoToggle, let player = view.player {
            coordinator.videoToggle = videoToggle
            if player.timeControlStatus == .paused {
                if let item = player.currentItem, item.duration.isNumeric, item.currentTime() >= item.duration {
                    player.seek(to: .zero)
                }
                player.playImmediately(atRate: Float(speed))
            } else {
                player.pause()
            }
        }
    }

    static func dismantleNSView(_ viewport: ViewerVideoViewport, coordinator: Coordinator) {
        let view = viewport.playerView
        if coordinator.detachForPictureInPicture(view) { return }
        view.pictureInPictureDelegate = nil
        view.player?.pause()
        coordinator.stop()
        view.player = nil
        coordinator.traceLifecycle("videoDetached")
    }

    func makeCoordinator() -> Coordinator {
        if sourceGrid != nil, let active = session?.pictureInPicture as? Coordinator,
           active.assetID == assetID, active.detachedView != nil { return active }
        return Coordinator(assetID: assetID)
    }

    @MainActor final class Coordinator: NSObject {
        let assetID: String
        weak var session: LibrarySession?
        weak var grid: AssetGridModel?
        weak var navigation: PageNavigation?
        var route: SidebarItem?
        var detachedView: AVPlayerView?
        var restoreCompletion: ((Bool) -> Void)?
        var restoreTimeout: Task<Void, Never>?
        init(assetID: String) { self.assetID = assetID }

        var onFinished: (@MainActor @Sendable () -> Void)?
        var onProgress: (@MainActor @Sendable () -> Void)?
        var onFailed: (@MainActor @Sendable (Error?) -> Void)?
        var onDisplayReady: (@MainActor @Sendable (CGSize) -> Void)?
        var onLifecycle: (@MainActor @Sendable (String) -> Void)?
        var loader: ProxyVideoResourceLoader?
        var localFile: MediaDownload?
        private weak var player: AVPlayer?
        private var progressToken: Any?
        private var lastTime = CMTime.zero
        var loop = false
        var playing: Bool?
        var videoToggle = false
        var speed = 0.0
        private var token: NSObjectProtocol?
        private var observations: [NSKeyValueObservation] = []
        private var displayObservation: NSKeyValueObservation?
        #if DEBUG
        private var didTraceFirstFrame = false
        private var timeJumpToken: NSObjectProtocol?
        #endif

        func traceLifecycle(_ phase: String) {
            #if DEBUG
            if MimichPerformanceTrace.isEnabled { onLifecycle?(phase) }
            #endif
        }

        func observeDisplay(_ view: AVPlayerView, player: AVPlayer, item: AVPlayerItem) {
            displayObservation = view.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self, weak player, weak item] view, _ in
                Task { @MainActor [weak self, weak view, weak player, weak item] in
                    guard let self, let view, let player, let item, self.player === player,
                          view.player === player, player.currentItem === item, view.isReadyForDisplay else { return }
                    let size = item.presentationSize
                    self.onDisplayReady?(size.width > 0 && size.height > 0 ? size : view.videoBounds.size)
                    #if DEBUG
                    if !self.didTraceFirstFrame {
                        self.didTraceFirstFrame = true
                        MediaSourceTrace.record(self.localFile == nil ? .remoteVideoFirstFrame : .localVideoFirstFrame)
                        self.traceLifecycle("videoFirstFrame")
                    }
                    #endif
                }
            }
        }

        func observe(_ player: AVPlayer, item: AVPlayerItem, persistSound: Bool) {
            self.player = player
            #if DEBUG
            if MimichPerformanceTrace.isEnabled {
                timeJumpToken = NotificationCenter.default.addObserver(forName: AVPlayerItem.timeJumpedNotification,
                                                                      object: item, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.traceLifecycle("videoTimeJumped") }
                }
            }
            #endif
            progressToken = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 600), queue: .main) { [weak self] time in
                MainActor.assumeIsolated {
                    guard let self, time != self.lastTime else { return }
                    self.lastTime = time
                    self.onProgress?()
                }
            }
            observations = [
                item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                    if item.status == .failed {
                        let error = item.error
                        Task { @MainActor [weak self] in
                            if self?.localFile != nil { MediaSourceTrace.record(.localVideoFailed) }
                            self?.onFailed?(error)
                        }
                    }
                }
            ]
            if persistSound {
                observations += [
                    player.observe(\.volume, options: [.new]) { player, _ in UserDefaults.standard.set(player.volume, forKey: "viewer.videoVolume") },
                    player.observe(\.isMuted, options: [.new]) { player, _ in UserDefaults.standard.set(player.isMuted, forKey: "viewer.videoMuted") }
                ]
            }
            token = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self, weak player] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let onFinished = self.onFinished { onFinished() }
                    else if self.loop {
                        player?.seek(to: .zero)
                        player?.playImmediately(atRate: Float(self.speed))
                    }
                }
            }
        }

        func detachForPictureInPicture(_ view: AVPlayerView) -> Bool {
            guard session?.pictureInPicture === self else { return false }
            detachedView = view
            displayObservation = nil
            onFinished = nil
            onProgress = nil
            onFailed = nil
            onDisplayReady = nil
            return true
        }

        func stop() {
            #if DEBUG
            if let timeJumpToken { NotificationCenter.default.removeObserver(timeJumpToken) }
            timeJumpToken = nil
            #endif
            displayObservation = nil
            loader?.stop()
            loader = nil
            if let token { NotificationCenter.default.removeObserver(token) }
            token = nil
            observations = []
            if let progressToken { player?.removeTimeObserver(progressToken) }
            progressToken = nil
            player = nil
        }
    }
}
