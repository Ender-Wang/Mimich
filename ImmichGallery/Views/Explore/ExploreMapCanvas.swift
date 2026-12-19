import MapKit
import MapLibre
import SwiftUI

/// One native renderer and one heatmap source. Cluster thumbnails share one SwiftUI host.
/// The clustering model receives only the settled camera.
struct ExploreMapCanvas: NSViewRepresentable {
    let styleURL: URL
    let placesBackground: Color
    let region: MKCoordinateRegion
    let zoomLevel: Double?
    let cameraRevision: Int
    let clusters: [ExploreMapCluster]
    let labels: [String: String]
    let heatmap: Bool
    let pipeline: ImagePipeline
    let onOpen: (ExploreMapCluster) -> Void
    let onLookup: (ExploreMapCluster) -> Void
    let onCamera: (MKCoordinateRegion, Double, Bool) -> Void
    let onRenderer: (String) -> Void
    let onFailure: (Error?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> Host {
        let host = Host(styleURL: styleURL)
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

    final class Host: NSView {
        let map: MLNMapView
        var onLayout: (() -> Void)?
        private let pinOverlay = PinHost(rootView: PinOverlay(pins: []))
        private var pins: [Pin] = []
        override var isFlipped: Bool { true }

        init(styleURL: URL) {
            map = MLNMapView(frame: .zero, styleURL: styleURL)
            super.init(frame: .zero)
            // Keep partially visible pins at their geographic positions, clipped to the map.
            clipsToBounds = true
            map.autoresizingMask = [.width, .height]
            map.isPitchEnabled = false
            map.isRotateEnabled = false
            addSubview(map)
            pinOverlay.sizingOptions = []
            pinOverlay.autoresizingMask = [.width, .height]
            addSubview(pinOverlay)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("Use init(styleURL:)") }

        override func layout() {
            super.layout()
            onLayout?()
            layoutPins()
        }

        func clearPins() {
            pins.removeAll()
            pinOverlay.rootView = PinOverlay(pins: [])
            pinOverlay.removeFromSuperview()
        }

        func traceTeardown() {
            MimmichPerformanceTrace.mapNativeTeardown(host: self, renderer: map, pinHost: pinOverlay, pinCount: pins.count)
        }

        func updatePins(_ value: ExploreMapCanvas) {
            pins = value.clusters.map { cluster in
                Pin(cluster: cluster, pipeline: value.pipeline, label: value.labels[cluster.id],
                    onOpen: value.onOpen, onLookup: value.onLookup)
            }
            layoutPins(contentChanged: true)
        }

        func layoutPins(contentChanged: Bool = false) {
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
        let pipeline: ImagePipeline
        let label: String?
        let onOpen: (ExploreMapCluster) -> Void
        let onLookup: (ExploreMapCluster) -> Void

        var body: some View {
            ExploreMapAnnotation(cluster: cluster, pipeline: pipeline) { onOpen(cluster) }
                .help(label ?? String(localized: "\(cluster.assets.count) assets"))
                .traceMimmichElement(.mapCluster)
                .contextMenu {
                    Button("Look Up Place Name…") { onLookup(cluster) }
                }
        }
    }

    @MainActor final class Coordinator: NSObject, @preconcurrency MLNMapViewDelegate {
        weak var host: Host?
        var value: ExploreMapCanvas?
        var cameraTask: Task<Void, Never>?
        private var appliedCameraRevision: Int?
        private var userMovedCamera = false
        private var source: MLNShapeSource?
        private var heatLayer: MLNHeatmapStyleLayer?
        private var backdrop: MLNBackgroundStyleLayer?
        private var surfaceColor = NSColor.windowBackgroundColor
        private var didRenderStyle = false

        func update(_ host: Host, with value: ExploreMapCanvas, environment: EnvironmentValues) {
            let previous = self.value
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
            let changedClusters = previous?.clusters != value.clusters
            if changedClusters || previous?.labels != value.labels {
                host.updatePins(value)
            }
            if changedClusters { updateHeatmap() }
            heatLayer?.isVisible = value.heatmap
        }

        func applyCamera(in host: Host) {
            guard let value, host.bounds.width > 1, host.bounds.height > 1,
                  appliedCameraRevision != value.cameraRevision else { return }
            let animated = appliedCameraRevision != nil
            appliedCameraRevision = value.cameraRevision
            let map = host.map
            let region = value.region
            let center = region.center
            let span = region.span
            if let zoom = value.zoomLevel {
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
            host?.layoutPins()
            cameraTask?.cancel()
            cameraTask = Task { @MainActor [weak self, weak mapView] in
                guard let self, let mapView, !Task.isCancelled else { return }
                let bounds = mapView.visibleCoordinateBounds
                let span = MKCoordinateSpan(latitudeDelta: max(0.00001, bounds.ne.latitude - bounds.sw.latitude),
                                            longitudeDelta: min(360, max(0.00001, bounds.ne.longitude - bounds.sw.longitude)))
                value?.onCamera(.init(center: mapView.centerCoordinate, span: span), mapView.zoomLevel, userMovedCamera)
                userMovedCamera = false
            }
        }

        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            let source = MLNShapeSource(identifier: "mimmich-places", shape: nil, options: nil)
            let heat = MLNHeatmapStyleLayer(identifier: "mimmich-density", source: source)
            heat.heatmapWeight = NSExpression(forKeyPath: "weight")
            heat.heatmapRadius = NSExpression(forConstantValue: 24)
            heat.heatmapOpacity = NSExpression(forConstantValue: 0.65)
            heat.isVisible = value?.heatmap == true
            style.addSource(source)
            if let labels = style.layers.first(where: { $0 is MLNSymbolStyleLayer }) {
                style.insertLayer(heat, below: labels)
            } else {
                style.addLayer(heat)
            }
            self.source = source
            heatLayer = heat
            // Match bare land to Places. Opaque tiles need a light wash below the heatmap and labels.
            if !style.layers.contains(where: { $0 is MLNRasterStyleLayer }),
               let background = style.layers.first(where: { $0 is MLNBackgroundStyleLayer }) as? MLNBackgroundStyleLayer {
                backdrop = background
            } else {
                let tint = MLNBackgroundStyleLayer(identifier: "mimmich-places-tint")
                tint.backgroundOpacity = NSExpression(forConstantValue: 0.18)
                style.insertLayer(tint, below: heat)
                backdrop = tint
            }
            backdrop?.backgroundColor = NSExpression(forConstantValue: surfaceColor)
            updateHeatmap()
            value?.onRenderer("styleReady")
            value?.onFailure(nil)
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
            guard let source, let value else { return }
            let points = value.clusters.filter { $0.assets.count > 1 }.map { cluster in
                let point = MLNPointFeature()
                point.coordinate = .init(latitude: cluster.lat, longitude: cluster.lon)
                point.attributes = ["weight": min(1, Double(cluster.assets.count) / 12)]
                return point
            }
            source.shape = MLNShapeCollectionFeature(shapes: points)
        }
    }
}
