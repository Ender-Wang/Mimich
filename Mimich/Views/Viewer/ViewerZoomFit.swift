import SwiftUI

/// The fitted stage excludes the toolbar and strip. The enlarged photo covers both.
struct PanoramaFill: Equatable {
    let scale: CGFloat
    let centerY: CGFloat
    let travel: CGFloat

    static func isWide(ratio: Double) -> Bool {
        ratio.isFinite && ratio >= 2.5
    }

    init?(fit: CGRect, viewport: CGSize, stageTop: CGFloat) {
        guard fit.height > 0, Self.isWide(ratio: fit.width / fit.height), viewport.width > 0 else { return nil }
        let target = viewport.height / fit.height
        guard target > 1, target <= 8, fit.width * target >= viewport.width else { return nil }
        scale = target
        centerY = viewport.height / 2 - stageTop - fit.midY
        travel = (fit.width * target - viewport.width) / 2
    }

    func position(x: CGFloat) -> CGPoint {
        CGPoint(x: max(-travel, min(travel, x)), y: centerY)
    }
}

/// Offsets are relative to the fitted image center, in the viewport's coordinates.
struct ViewerZoomGeometry {
    let fit: CGRect
    var fill: PanoramaFill?

    func offset(_ offset: CGPoint, from scale: CGFloat, to target: CGFloat, around pointer: CGPoint?) -> CGPoint {
        let factor = target / scale
        let anchor = pointer ?? CGPoint(x: fit.midX, y: fit.midY)
        // Keep the image point beneath the pointer stationary, even after panning.
        return bounded(CGPoint(x: offset.x * factor + (anchor.x - fit.midX) * (1 - factor),
                               y: offset.y * factor + (anchor.y - fit.midY) * (1 - factor)), at: target)
    }

    // Keep the original fitted area covered and converge to the center at 1×.
    func bounded(_ offset: CGPoint, at scale: CGFloat) -> CGPoint {
        let x = fit.width * (scale - 1) / 2
        let y = fit.height * (scale - 1) / 2
        return CGPoint(x: min(x, max(-x, offset.x)), y: min(y, max(-y, offset.y)))
    }
}

/// Both viewers drive the actual scale and pan on each display refresh. A new
/// gesture can pick up the current values without waiting for Fit to finish.
@MainActor final class ViewerFitAnimation {
    private var link: CADisplayLink?
    private var startTime: CFTimeInterval = 0
    private var update: ((CGFloat) -> Void)?

    func start(on screen: NSScreen?, reduceMotion: Bool, update: @escaping (CGFloat) -> Void) {
        stop()
        guard !reduceMotion, let screen = screen ?? NSScreen.main else { update(0); return }
        let link = screen.displayLink(target: self, selector: #selector(advance))
        self.link = link
        self.update = update
        startTime = CACurrentMediaTime()
        link.add(to: .main, forMode: .common)
    }

    @objc private func advance(_ link: CADisplayLink) {
        guard self.link === link else { return }
        let t = min(1, max(0, (link.targetTimestamp - startTime) / 0.28))
        let apply = update
        if t == 1 { stop() }
        apply?((1 - t) * (1 - t) * (1 + 2 * t))
    }

    func stop() {
        link?.invalidate()
        link = nil
        update = nil
    }
}

final class ViewerFitButton: NSButton {
    var onFit: (() -> Void)?

    init(identifier: String) {
        super.init(frame: .zero)
        target = self
        action = #selector(fit)
        controlSize = .large
        if #available(macOS 26, *) { bezelStyle = .glass }
        font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        alphaValue = 0
        isEnabled = false
        setAccessibilityIdentifier(identifier)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func fit() { onFit?() }

    func display(scale: CGFloat) {
        let visible = scale > 1
        if visible {
            let percent = Double(scale).formatted(.percent.precision(.fractionLength(0)))
            let label = percent + "  ·  " + String(localized: "Fit")
            if title != label { title = label }
        }
        guard isEnabled != visible else { return }
        isEnabled = visible
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.15
            animator().alphaValue = visible ? 1 : 0
        }
    }
}

struct ViewerPhotoFitButton: NSViewRepresentable {
    let scale: CGFloat
    let onFit: () -> Void

    func makeNSView(context: Context) -> ViewerFitButton {
        ViewerFitButton(identifier: "viewer.photo.fit")
    }

    func updateNSView(_ button: ViewerFitButton, context: Context) {
        button.onFit = onFit
        button.display(scale: scale)
    }
}
