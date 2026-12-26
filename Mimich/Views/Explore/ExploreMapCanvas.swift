import MapKit
import MapLibre
import Network
import SwiftUI

/// Both maps use the account's configured tiles and theme. Only the main map loads library data.
struct ExploreMapSurface: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.colorScheme) private var colorScheme
    @State private var styles: ExploreMapStyles?
    @State private var useLocal = false
    @State private var disconnected = false
    @State private var skipDownload = false

    struct Library {
        let region: MKCoordinateRegion
        let zoomLevel: Double?
        let cameraRevision: Int
        let clusters: [ExploreMapCluster]
        let labels: [String: String]
        let heatmap: Bool
        // The read-only launch map has no authenticated thumbnail transport.
        let pipeline: ImagePipeline?
        let onOpen: (ExploreMapCluster) -> Void
        let onLookup: ((ExploreMapCluster) -> Void)?
        let onCamera: (MKCoordinateRegion, Double, Bool) -> Void
    }

    enum Content {
        case library(Library)
        case location(assetID: String, coordinate: CLLocationCoordinate2D)
    }

    let content: Content
    @Binding var styleError: String?
    let onRenderer: (String) -> Void

    static func background(for scheme: ColorScheme) -> Color {
        scheme == .light ? Color(white: 0.91) : Color(nsColor: .windowBackgroundColor)
    }

    var body: some View {
        let background = Self.background(for: colorScheme)
        let online = colorScheme == .dark ? styles?.dark ?? styles?.light : styles?.light ?? styles?.dark
        let downloaded = skipDownload ? nil : session.services.maps?.style
        let fallback = downloaded ?? Bundle.main.url(forResource: "OfflineMap", withExtension: "json")
        Group {
            if let url = useLocal ? fallback : online {
                ExploreMapCanvas(styleURL: url, placesBackground: background, content: content,
                                 onRenderer: onRenderer, onFailure: { error in
                                     guard let error else { styleError = nil; return }
                                     if !useLocal { useLocal = true }
                                     else if downloaded != nil { skipDownload = true }
                                     else { styleError = error.localizedDescription }
                                 })
                    .overlay(alignment: .bottomLeading) {
                        if useLocal, downloaded != nil { MapAttribution().padding(5).background(.regularMaterial) }
                    }
            } else {
                background
            }
        }
        .task {
            guard !MimichPerformanceTrace.usesMapPlaceholder else { return }
            for await path in NWPathMonitor() {
                guard !Task.isCancelled else { return }
                disconnected = path.status == .unsatisfied
            }
        }
        .task(id: disconnected) {
            guard !MimichPerformanceTrace.usesMapPlaceholder else { return }
            styleError = nil
            skipDownload = false
            await session.services.maps?.reload()
            guard !Task.isCancelled else { return }
            if disconnected { useLocal = true; return }
            do {
                let styles = try await session.services.exploreMapStyles()
                guard !Task.isCancelled else { return }
                self.styles = styles
                useLocal = styles.light == nil && styles.dark == nil
            } catch {
                guard !Task.isCancelled else { return }
                if ImmichClient.permitsOffline(error) { useLocal = true }
                else { styleError = error.localizedDescription }
            }
        }
    }
}

/// Pre-verification uses only local maps and the selected account's indexed coordinates.
struct CatalogMap: View {
    @MainActor @Observable final class Camera {
        var region: MKCoordinateRegion?
        var zoom: Double?
    }

    let browser: CatalogBrowser
    let camera: Camera
    let maps: OfflineMaps
    @State private var skipDownload = false
    @Environment(\.colorScheme) private var scheme
    @State private var clusters: [ExploreMapCluster] = []
    @State private var failed = false

    var body: some View {
        let downloaded = skipDownload ? nil : maps.style
        Group {
            if failed {
                ContentUnavailableView("Map Unavailable", systemImage: "map")
            } else if let region = camera.region, let url = downloaded ?? Bundle.main.url(forResource: "OfflineMap", withExtension: "json") {
                let library = ExploreMapSurface.Library(
                    region: region, zoomLevel: camera.zoom, cameraRevision: 0, clusters: clusters,
                    labels: [:], heatmap: false, pipeline: nil, onOpen: browser.openCluster, onLookup: nil,
                    onCamera: { region, zoom, _ in
                        guard browser.page == .map, browser.lease.valid else { return }
                        camera.region = region
                        camera.zoom = zoom
                        maps.center = MapArea(latitude: region.center.latitude, longitude: region.center.longitude)
                    })
                ExploreMapCanvas(styleURL: url, placesBackground: scheme == .dark ? Color(red: 0.16, green: 0.24, blue: 0.31)
                                      : Color(red: 0.77, green: 0.87, blue: 0.95),
                                 content: .library(library), onRenderer: { _ in }, onFailure: { error in
                                     if error != nil, downloaded != nil { skipDownload = true }
                                     else { failed = error != nil }
                                 })
                    .overlay(alignment: .bottomLeading) {
                        if downloaded != nil { MapAttribution().padding(5).background(.regularMaterial) }
                    }
                    .task(id: [region.center.latitude, region.center.longitude, region.span.latitudeDelta, region.span.longitudeDelta]) {
                        let result = await ExploreMapView.prepareClusters(browser.markers, latitude: region.center.latitude,
                            longitude: region.center.longitude, latSpan: region.span.latitudeDelta, lonSpan: region.span.longitudeDelta)
                        guard !Task.isCancelled, browser.lease.valid else { return }
                        if clusters != result { clusters = result }
                        browser.traceTab(.map, ready: true)
                    }
            } else {
                ProgressView()
            }
        }
        .task {
            await maps.reload()
            await browser.load(.places)
            guard !Task.isCancelled, browser.lease.valid else { return }
            if camera.region == nil {
                let bounds = await Self.bounds(browser.markers) ?? .world
                guard !Task.isCancelled, browser.lease.valid else { return }
                camera.region = MKCoordinateRegion(bounds)
            }
            failed = maps.style == nil && Bundle.main.url(forResource: "OfflineMap", withExtension: "json") == nil
            LibraryIndexLog.event("offline map points=\(browser.markers.count) style=\(!failed)", issue: failed)
        }
    }

    @concurrent private static func bounds(_ markers: [ExploreMarker]) async -> MKMapRect? {
        ExploreMapCluster.initialBounds(markers)
    }
}

private struct ExploreMapCanvas: NSViewRepresentable {
    let styleURL: URL
    let placesBackground: Color
    let content: ExploreMapSurface.Content
    let onRenderer: (String) -> Void
    let onFailure: (Error?) -> Void

    private var library: ExploreMapSurface.Library? {
        if case .library(let library) = content { return library }
        return nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> Host {
        let host = Host(styleURL: styleURL, showsClusters: library != nil)
        let coordinator = context.coordinator
        host.map.delegate = coordinator
        host.onLayout = { [weak host, weak coordinator] in
            if let host { coordinator?.applyCamera(in: host) }
        }
        coordinator.update(host, with: self, environment: context.environment)
        onRenderer("rendererCreated")
        return host
    }

    func updateNSView(_ host: Host, context: Context) {
        context.coordinator.update(host, with: self, environment: context.environment)
    }

    static func dismantleNSView(_ host: Host, coordinator: Coordinator) {
        host.map.delegate = nil
        host.onLayout = nil
        coordinator.value?.onRenderer("rendererDetached")
        coordinator.cameraTask?.cancel()
        coordinator.value = nil
        host.traceTeardown()
        host.clearPins()
        host.map.removeFromSuperview()
    }

    final class Host: NSView, PageSwipeOwner {
        let map: MLNMapView
        var onLayout: (() -> Void)?
        private let pinOverlay: PinHost?
        private var pins: [Pin] = []
        override var isFlipped: Bool { true }

        init(styleURL: URL, showsClusters: Bool) {
            map = MLNMapView(frame: .zero, styleURL: styleURL)
            pinOverlay = showsClusters ? PinHost(rootView: PinOverlay(pins: [])) : nil
            super.init(frame: .zero)
            // Keep partially visible pins at their geographic positions, clipped to the map.
            clipsToBounds = true
            map.autoresizingMask = [.width, .height]
            map.isPitchEnabled = false
            map.isRotateEnabled = false
            addSubview(map)
            guard let pinOverlay else { return }
            pinOverlay.sizingOptions = []
            pinOverlay.autoresizingMask = [.width, .height]
            addSubview(pinOverlay)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("Use init(styleURL:showsClusters:)") }

        override func layout() {
            super.layout()
            onLayout?()
            layoutPins()
        }

        func clearPins() {
            pins.removeAll()
            pinOverlay?.rootView = PinOverlay(pins: [])
            pinOverlay?.removeFromSuperview()
        }

        func traceTeardown() {
            MimichPerformanceTrace.mapNativeTeardown(host: self, renderer: map, pinHost: pinOverlay, pinCount: pins.count)
        }

        func updatePins(_ value: ExploreMapSurface.Library) {
            pins = value.heatmap ? [] : value.clusters.map { cluster in
                Pin(cluster: cluster, pipeline: value.pipeline, label: value.labels[cluster.id],
                    onOpen: value.onOpen, onLookup: value.onLookup)
            }
            layoutPins(contentChanged: true)
        }

        func layoutPins(contentChanged: Bool = false) {
            guard let pinOverlay else { return }
            let size = ExploreMapAnnotation.edge
            let visible: [PositionedPin] = pins.compactMap { pin in
                let coordinate = CLLocationCoordinate2D(latitude: pin.cluster.lat, longitude: pin.cluster.lon)
                let point = map.convert(coordinate, toPointTo: self)
                guard point.x.isFinite, point.y.isFinite else { return nil }
                let frame = NSRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
                guard bounds.intersects(frame) else { return nil }
                return PositionedPin(pin: pin, frame: frame)
            }
            if contentChanged || !visible.elementsEqual(pinOverlay.rootView.pins, by: {
                $0.id == $1.id && $0.frame == $1.frame
            }) {
                pinOverlay.rootView = PinOverlay(pins: visible)
            }
        }
    }

    private struct PositionedPin: Identifiable {
        let pin: Pin
        let frame: CGRect
        var id: String { pin.cluster.id }
    }

    private struct PinOverlay: View {
        let pins: [PositionedPin]

        var body: some View {
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(pins) { item in
                    item.pin.position(x: item.frame.midX, y: item.frame.midY)
                }
            }
        }
    }

    private final class PinHost: NSHostingView<PinOverlay> {
        override func hitTest(_ point: NSPoint) -> NSView? {
            // The host fills the map, but only marker rectangles should intercept pointer input.
            guard rootView.pins.contains(where: { $0.frame.contains(point) }) else { return nil }
            return super.hitTest(point)
        }
    }

    struct Pin: View {
        let cluster: ExploreMapCluster
        let pipeline: ImagePipeline?
        let label: String?
        let onOpen: (ExploreMapCluster) -> Void
        let onLookup: ((ExploreMapCluster) -> Void)?

        var body: some View {
            Group {
                if let pipeline {
                    ExploreMapAnnotation(cluster: cluster, pipeline: pipeline) { onOpen(cluster) }
                } else {
                    Button { onOpen(cluster) } label: {
                        Text(cluster.assets.count, format: .number)
                            .font(.callout.bold()).monospacedDigit().foregroundStyle(.primary)
                            .padding(8).background(.regularMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(cluster.assets.count) assets")
                }
            }
                .help(label ?? String(localized: "\(cluster.assets.count) assets"))
                .traceMimichElement(.mapCluster)
                .contextMenu {
                    if let onLookup { Button("Look Up Place Name…") { onLookup(cluster) } }
                }
        }
    }

    @MainActor final class Coordinator: NSObject, @preconcurrency MLNMapViewDelegate {
        weak var host: Host?
        var value: ExploreMapCanvas?
        var cameraTask: Task<Void, Never>?
        private var appliedCameraRevision: Int?
        private var locationPin: MLNPointAnnotation?
        private var pinnedAssetID: String?
        private var userMovedCamera = false
        private var source: MLNShapeSource?
        private var heatLayer: MLNHeatmapStyleLayer?
        private var backdrop: MLNBackgroundStyleLayer?
        private var surfaceColor = NSColor.windowBackgroundColor
        private var didRenderStyle = false

        func update(_ host: Host, with value: ExploreMapCanvas, environment: EnvironmentValues) {
            let previous = self.value?.library
            self.host = host
            self.value = value
            if host.map.styleURL != value.styleURL {
                source = nil
                heatLayer = nil
                backdrop = nil
                didRenderStyle = false
                host.map.styleURL = value.styleURL
            }
            let color = value.placesBackground.resolve(in: environment)
            if let resolved = NSColor(cgColor: color.cgColor), resolved != surfaceColor {
                surfaceColor = resolved
                backdrop?.backgroundColor = NSExpression(forConstantValue: resolved)
            }
            applyCamera(in: host)
            guard let library = value.library else { return }
            let changedClusters = previous?.clusters != library.clusters
            let changedMode = previous?.heatmap != library.heatmap
            let changedLookup = (previous?.onLookup == nil) != (library.onLookup == nil)
            if changedMode || (!library.heatmap && (changedClusters || changedLookup || previous?.labels != library.labels)) {
                host.updatePins(library)
            }
            if library.heatmap && (changedMode || changedClusters) { updateHeatmap() }
            heatLayer?.isVisible = library.heatmap
        }

        func applyCamera(in host: Host) {
            guard let value, host.bounds.width > 1, host.bounds.height > 1 else { return }
            let map = host.map
            if case let .location(id, coordinate) = value.content {
                // Metadata and popover size changes must leave the user's pan and zoom alone.
                guard pinnedAssetID != id || locationPin?.coordinate.latitude != coordinate.latitude
                    || locationPin?.coordinate.longitude != coordinate.longitude else { return }
                pinnedAssetID = id
                let pin = locationPin ?? MLNPointAnnotation()
                pin.coordinate = coordinate
                if locationPin == nil {
                    locationPin = pin
                    map.addAnnotation(pin)
                }
                map.setCenter(coordinate, animated: false)
                map.setZoomLevel(15, animated: false)
                return
            }
            guard let library = value.library, appliedCameraRevision != library.cameraRevision else { return }
            let animated = appliedCameraRevision != nil
            appliedCameraRevision = library.cameraRevision
            let region = library.region
            let center = region.center
            let span = region.span
            if let zoom = library.zoomLevel {
                if !animated { map.setCenter(center, animated: false) }
                map.setZoomLevel(zoom, animated: animated)
            } else if span.longitudeDelta >= 350 {
                map.setCenter(center, animated: false)
                map.setZoomLevel(0, animated: animated)
            } else {
                let sw = CLLocationCoordinate2D(latitude: max(-85, center.latitude - span.latitudeDelta / 2),
                                                longitude: center.longitude - span.longitudeDelta / 2)
                let ne = CLLocationCoordinate2D(latitude: min(85, center.latitude + span.latitudeDelta / 2),
                                                longitude: center.longitude + span.longitudeDelta / 2)
                map.setVisibleCoordinateBounds(MLNCoordinateBounds(sw: sw, ne: ne), animated: animated)
            }
        }

        func mapView(_ mapView: MLNMapView, shouldChangeFrom oldCamera: MLNMapCamera, to newCamera: MLNMapCamera) -> Bool {
            userMovedCamera = true
            return true
        }

        func mapViewCameraIsChanging(_ mapView: MLNMapView) {
            host?.layoutPins()
        }

        func mapView(_ mapView: MLNMapView, cameraDidChangeAnimated animated: Bool) {
            guard value?.library != nil else { return }
            host?.layoutPins()
            cameraTask?.cancel()
            cameraTask = Task { @MainActor [weak self, weak mapView] in
                guard let self, let mapView, !Task.isCancelled else { return }
                let bounds = mapView.visibleCoordinateBounds
                let span = MKCoordinateSpan(latitudeDelta: max(0.00001, bounds.ne.latitude - bounds.sw.latitude),
                                            longitudeDelta: min(360, max(0.00001, bounds.ne.longitude - bounds.sw.longitude)))
                value?.library?.onCamera(.init(center: mapView.centerCoordinate, span: span), mapView.zoomLevel, userMovedCamera)
                userMovedCamera = false
            }
        }

        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            if let library = value?.library { addHeatmap(to: style, visible: library.heatmap) }
            // Match bare land to Places. Opaque tiles need a light wash below the heatmap and labels.
            if !style.layers.contains(where: { $0 is MLNRasterStyleLayer }),
               let background = style.layers.first(where: { $0 is MLNBackgroundStyleLayer }) as? MLNBackgroundStyleLayer {
                backdrop = background
            } else {
                let tint = MLNBackgroundStyleLayer(identifier: "mimich-places-tint")
                tint.backgroundOpacity = NSExpression(forConstantValue: 0.18)
                if let layer = heatLayer ?? style.layers.first(where: { $0 is MLNSymbolStyleLayer }) {
                    style.insertLayer(tint, below: layer)
                } else {
                    style.addLayer(tint)
                }
                backdrop = tint
            }
            backdrop?.backgroundColor = NSExpression(forConstantValue: surfaceColor)
            value?.onRenderer("styleReady")
            value?.onFailure(nil)
        }

        private func addHeatmap(to style: MLNStyle, visible: Bool) {
            let source = MLNShapeSource(identifier: "mimich-places", shape: nil, options: nil)
            let heat = MLNHeatmapStyleLayer(identifier: "mimich-density", source: source)
            heat.heatmapWeight = NSExpression(forKeyPath: "weight")
            heat.heatmapRadius = NSExpression(forConstantValue: 24)
            heat.heatmapOpacity = NSExpression(forConstantValue: 0.65)
            heat.isVisible = visible
            style.addSource(source)
            if let labels = style.layers.first(where: { $0 is MLNSymbolStyleLayer }) {
                style.insertLayer(heat, below: labels)
            } else {
                style.addLayer(heat)
            }
            self.source = source
            heatLayer = heat
            if visible { updateHeatmap() }
        }

        func mapViewDidFinishRenderingMap(_ mapView: MLNMapView, fullyRendered: Bool) {
            guard fullyRendered, !didRenderStyle else { return }
            didRenderStyle = true
            value?.onRenderer("tilesRendered")
        }

        func mapViewDidFailLoadingMap(_ mapView: MLNMapView, withError error: Error) {
            value?.onRenderer("styleFailed")
            value?.onFailure(error)
        }

        private func updateHeatmap() {
            guard let source, let library = value?.library else { return }
            let points = library.clusters.map { cluster in
                let point = MLNPointFeature()
                point.coordinate = .init(latitude: cluster.lat, longitude: cluster.lon)
                point.attributes = ["weight": min(1, Double(cluster.assets.count) / 12)]
                return point
            }
            source.shape = MLNShapeCollectionFeature(shapes: points)
        }
    }
}
