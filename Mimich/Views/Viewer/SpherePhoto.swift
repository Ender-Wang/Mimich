import MetalKit
import SwiftUI

/// Mounted over the existing flat viewer so a failed load never replaces a usable photo.
struct SpherePhoto: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    let item: AssetItem
    let model: AssetGridModel
    let preview: CGImage
    let metadata: SphereMetadata
    let settled: Bool
    let canOpen: Bool
    let flatZoomed: Bool
    let zoomRequest: PhotoZoomRequest?
    @Binding var sphereID: String?
    @Binding var isZoomed: Bool
    @Binding var opening: SphereOpening

    @State private var texture: (any MTLTexture)?
    @State private var upgraded = false
    @State private var home = SphereCamera()
    @State private var camera = SphereCamera()
    @State private var animation = ViewerFitAnimation()
    @State private var pointer: CGPoint?
    @GestureState private var pinch: MagnifyGesture.Value?
    @GestureState private var drag: CGSize = .zero

    private var ready: Bool { opening == .ready }
    private var active: Bool { ready && sphereID == item.id }
    private var canPrepare: Bool { SphereOpening.canPrepare(tagged: item.projection.isCandidate, settled: settled) }
    private var fade: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.16) }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let pose = pose(in: size)
            ZStack(alignment: .topLeading) {
                if let texture {
                    surface(texture, pose: pose, size: size)
                        // Allow the first drawable to be presented before revealing it.
                        .opacity(active ? 1 : ready ? 0 : 0.001)
                        .allowsHitTesting(active)
                        .accessibilityHidden(!active)
                }
                if ready && !flatZoomed {
                    controls(pose: pose)
                        .padding(16)
                        .transition(.opacity)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .animation(fade, value: ready && !flatZoomed)
            .onChange(of: active) {
                animation.stop()
                isZoomed = active ? camera.zoom > 1 : flatZoomed
            }
            .onChange(of: pose.zoom > 1) { if active { isZoomed = pose.zoom > 1 } }
            .onChange(of: zoomRequest) { _, request in
                guard active, let request else { return }
                let next = switch request.zoom {
                case .zoomIn: camera.zoom * 1.5
                case .zoomOut: camera.zoom / 1.5
                case .toggle: camera.zoom > 1 ? 1.0 : 2.5
                }
                animate(to: camera.zoomed(to: next, around: pointer, in: size))
            }
            .task(id: active && pose.needsDetail(width: preview.width, height: size.height, displayScale: displayScale)) {
                guard active, !upgraded, pose.needsDetail(width: preview.width, height: size.height, displayScale: displayScale) else { return }
                await loadDetail()
            }
        }
        .task(id: canPrepare) {
            guard canPrepare, opening == .waiting, texture == nil, model.viewerID == item.id else { return }
            var projection = item.projection
            if projection == .unknown {
                projection = await model.viewerAsset(item.id)?.photoProjection ?? .flat
            }
            guard !Task.isCancelled, model.viewerID == item.id else { return }
            guard projection.isCandidate else { opening = .unavailable; return }
            let initial = SphereCamera(yaw: metadata.yaw ?? 0, pitch: metadata.pitch ?? 0)
            home = initial
            camera = initial
            let result = await SphereRenderer.texture(preview)
            guard !Task.isCancelled, model.viewerID == item.id else { return }
            guard let result else { opening = .unavailable; return }
            texture = result
        }
        .onDisappear { animation.stop() }
    }

    private func pose(in size: CGSize) -> SphereCamera {
        if let pinch {
            return camera.zoomed(to: camera.zoom * pinch.magnification, around: pinch.startLocation, in: size)
        }
        return camera.dragged(drag, in: size)
    }

    private func surface(_ texture: any MTLTexture, pose: SphereCamera, size: CGSize) -> some View {
        Color.clear.overlay {
            SphereSurface(texture: texture, camera: pose) { success in
                guard model.viewerID == item.id else { return }
                guard success else {
                    opening = .unavailable
                    self.texture = nil
                    return
                }
                if opening.shouldEnter(current: model.viewerID == item.id, untouched: canOpen) {
                    sphereID = item.id
                }
            }
            .allowsHitTesting(false)
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2)
            .updating($drag) { value, state, _ in state = value.translation }
            .onChanged { _ in animation.stop() }
            .onEnded { value in camera = camera.dragged(value.translation, in: size) })
        .simultaneousGesture(MagnifyGesture()
            .updating($pinch) { value, state, _ in state = value }
            .onChanged { _ in animation.stop() }
            .onEnded { value in camera = camera.zoomed(to: camera.zoom * value.magnification, around: value.startLocation, in: size) })
        .onTapGesture(count: 2) { animate(to: home) }
        .onContinuousHover { phase in
            if case .active(let point) = phase { pointer = point } else { pointer = nil }
        }
        .background(ViewerScrollPan(isEnabled: active && pose.zoom > 1) { delta in
            animation.stop()
            camera = camera.dragged(delta, in: size)
        })
        .accessibilityElement()
        .accessibilityLabel("360° Photo")
        .accessibilityAction(named: "Look Left") { animate(to: camera.looking(x: -.pi / 6, y: 0)) }
        .accessibilityAction(named: "Look Right") { animate(to: camera.looking(x: .pi / 6, y: 0)) }
        .accessibilityAction(named: "Look Up") { animate(to: camera.looking(x: 0, y: .pi / 6)) }
        .accessibilityAction(named: "Look Down") { animate(to: camera.looking(x: 0, y: -.pi / 6)) }
    }

    private func controls(pose: SphereCamera) -> some View {
        HStack(spacing: 8) {
            Picker("Photo View", selection: Binding(get: { active }, set: { useSphere in
                withAnimation(fade) { sphereID = useSphere ? item.id : nil }
            })) {
                Text("360°").tag(true)
                Text("Flat").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .focusable(false)
            if active && pose != home {
                Button("Reset View") { animate(to: home) }
                    .transition(.opacity)
            }
        }
        .controlSize(.large)
        .padding(6)
        .adaptiveGlass(in: .capsule)
        .animation(fade, value: active && pose != home)
    }

    private func animate(to end: SphereCamera) {
        let start = camera
        animation.start(on: NSApp.keyWindow?.screen, reduceMotion: reduceMotion) { remaining in
            camera = start.interpolated(to: end, remaining: remaining)
        }
    }

    private func loadDetail() async {
        let limit = ProcessInfo.processInfo.physicalMemory <= 8 << 30 ? 4096 : 8192
        guard preview.width < limit else { return }
        let detail = await session.pipeline.viewerPhoto(item.id, originalLimit: limit)
        guard !Task.isCancelled, model.viewerID == item.id else { return }
        defer { if !Task.isCancelled { upgraded = true } }
        guard let detail else { return }
        guard let info = detail.sphere, info.fullCanvas else {
            // Server previews can strip the crop metadata. Never wrap a known partial image.
            withAnimation(fade) {
                sphereID = nil
                opening = .unavailable
                texture = nil
            }
            return
        }
        guard detail.image.width > preview.width, let replacement = await SphereRenderer.texture(detail.image),
              !Task.isCancelled, model.viewerID == item.id else { return }
        texture = replacement
        let originalHome = SphereCamera(yaw: info.yaw ?? home.yaw, pitch: info.pitch ?? home.pitch)
        if camera == home, drag == .zero, pinch == nil, originalHome != home { animate(to: originalHome) }
        home = originalHome
    }
}
