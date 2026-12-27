import SwiftUI

extension EnvironmentValues {
    @Entry var gridAssetPreview: Binding<String?>?
}

/// Let AppKit apply the user's Force Click setting and pressure threshold.
@available(macOS 26, *)
private struct AssetForceClick: NSGestureRecognizerRepresentable {
    @Binding var consumed: Bool
    let favorite: () -> Void

    final class Recognizer: NSGestureRecognizer {
        var beginPress: (() -> Void)?
        var forceClick: (() -> Void)?

        override func mouseDown(with event: NSEvent) {
            beginPress?()
            if !event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty {
                state = .failed
            }
        }

        override func pressureChange(with event: NSEvent) {
            guard state == .possible, event.stage == 2 else { return }
            // Claim the press before SwiftUI can deliver the long press or mouse-up tap.
            forceClick?()
            state = .ended
        }

        override func mouseUp(with event: NSEvent) {
            if state == .possible { state = .failed }
        }
    }

    func makeNSGestureRecognizer(context: Context) -> Recognizer {
        let recognizer = Recognizer()
        recognizer.pressureConfiguration = NSPressureConfiguration(pressureBehavior: .primaryDeepClick)
        updateNSGestureRecognizer(recognizer, context: context)
        return recognizer
    }

    func updateNSGestureRecognizer(_ recognizer: Recognizer, context: Context) {
        // Mouse-up can still deliver a SwiftUI tap, so reset only on the next mouse-down.
        recognizer.beginPress = { consumed = false }
        recognizer.forceClick = {
            guard !consumed else { return }
            favorite()
            consumed = true
        }
    }
}

extension View {
    @ViewBuilder func assetPressGestures(forceClicked: Binding<Bool>, preview: @escaping () -> Void,
                                        favorite: @escaping () -> Void) -> some View {
        let hold = LongPressGesture(minimumDuration: 0.35, maximumDistance: 10)
            .onEnded { _ in
                guard !forceClicked.wrappedValue,
                      NSEvent.modifierFlags.isDisjoint(with: [.command, .shift, .control, .option]) else { return }
                preview()
            }
        let thumbnail = simultaneousGesture(hold)
        if #available(macOS 26, *) { thumbnail.gesture(AssetForceClick(consumed: forceClicked, favorite: favorite)) }
        else { thumbnail }
    }
}

enum GridPreviewPhase {
    case source, opening, playing, still, closing

    var expanded: Bool { self != .source && self != .closing }
    var ready: Bool { self == .playing || self == .still }
    var needsPlayer: Bool { self == .opening || self == .playing }

    mutating func finishOpening(for asset: AssetItem) {
        guard self == .opening else { return }
        self = asset.isVideo || asset.livePhotoVideoID != nil ? .playing : .still
    }

    mutating func finishPlayback() {
        // A stream can fail while the popup is still expanding.
        if needsPlayer { self = .still }
    }
}

enum GridPreviewLayout {
    private static let scale: CGFloat = 1.75

    static func frame(for tile: CGRect, ratio: Double, in viewport: CGRect) -> CGRect {
        let aspect = ratio.isFinite && ratio > 0 ? ratio : 1
        let width = min(tile.width * scale, viewport.width)
        let height = min(tile.height * scale, viewport.height)
        let size = CGSize(width: min(width, height * aspect), height: min(height, width / aspect))
        // Grow around the thumbnail, moving only as far as necessary to clear the window edges.
        let x = min(max(tile.midX - size.width / 2, viewport.minX), viewport.maxX - size.width)
        let y = min(max(tile.midY - size.height / 2, viewport.minY), viewport.maxY - size.height)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }
}

struct GridAssetPreview: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let asset: AssetItem
    let tile: CGRect
    let thumbnail: ThumbnailPicture
    let topInset: CGFloat
    let open: (CGRect) -> Void
    let dismiss: () -> Void

    @FocusState private var focused: Bool
    @State private var phase = GridPreviewPhase.source
    @State private var unavailable = false
    @AuditedBitmap(.viewerTransition) private var preview: CGImage?

    var body: some View {
        GeometryReader { proxy in
            let viewport = CGRect(x: 8, y: topInset + 8, width: max(1, proxy.size.width - 16),
                                  height: max(1, proxy.size.height - topInset - 16))
            let target = GridPreviewLayout.frame(for: tile, ratio: asset.ratio, in: viewport)
            let expanded = phase.expanded
            let frame = expanded || reduceMotion ? target : tile
            ZStack {
                Color.black.opacity(expanded ? 0.18 : 0)
                    .contentShape(Rectangle())
                    .onTapGesture { close() }
                poster
                    .frame(width: frame.width, height: frame.height)
                    .overlay { motion }
                    .clipShape(.rect(cornerRadius: expanded ? 16 : thumbnail.corner))
                    .gridThumbnailHandoff(reduceMotion ? nil : thumbnail, expanded: expanded)
                    .shadow(color: .black.opacity(expanded ? 0.3 : 0), radius: 20, y: 8)
                    .contentShape(Rectangle())
                    .onTapGesture { if phase.ready { open(target) } }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Open")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { if phase.ready { open(target) } }
                    .position(x: frame.midX, y: frame.midY)
            }
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onExitCommand { close() }
            .onKeyPress(keys: [.space, .return]) { key in
                guard key.modifiers.isEmpty else { return .ignored }
                if key.phase == .down, phase.ready { open(target) }
                return .handled
            }
        }
        .onAppear {
            guard phase == .source else { return }
            focused = true
            withAnimation(reduceMotion ? nil : .thumbnailFlight(duration: 0.26)) {
                phase = .opening
            } completion: {
                phase.finishOpening(for: asset)
            }
        }
        .task {
            let image = await session.pipeline.thumbnail(asset.id, size: .preview)
            if !Task.isCancelled, phase.expanded {
                preview = image
                unavailable = image == nil && session.services.catalog != nil
            }
        }
    }

    @ViewBuilder private var poster: some View {
        if let image = preview ?? session.pipeline.viewerPreview(asset.id) {
            Image(decorative: image, scale: 1).resizable().scaledToFill()
        } else {
            Rectangle().fill(.quaternary).overlay {
                if unavailable { Image(systemName: "icloud.slash") } else { ProgressView() }
            }
        }
    }

    @ViewBuilder private var motion: some View {
        // Mount the player with the opening animation so the stream can load without losing its first frames.
        if session.services.catalog == nil, phase.needsPlayer, let id = asset.isVideo ? asset.id : asset.livePhotoVideoID {
            AssetVideoPlayer(client: session.client, assetID: id, showsControls: false, muteOverride: true,
                             playing: phase == .playing,
                             posterRatio: asset.ratio, fitsVideoFrame: true,
                             onFinished: { phase.finishPlayback() }, onFailed: { phase.finishPlayback() })
                .opacity(phase == .playing ? 1 : 0)
                .allowsHitTesting(false)
                .transition(.identity)
        }
    }

    private func close() {
        guard phase != .closing else { return }
        withAnimation(reduceMotion ? nil : .thumbnailFlight(duration: 0.22), completionCriteria: .removed) {
            phase = .closing
        } completion: {
            dismiss()
        }
    }
}
