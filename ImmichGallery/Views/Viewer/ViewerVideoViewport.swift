import AVKit

/// Let the picture grow into the window material while keeping AVKit's controls on screen.
final class ViewerVideoViewport: NSView, ViewerZoomSurface {
    let playerView: AVPlayerView
    var fittedRatio: CGFloat? {
        didSet { if fittedRatio != oldValue { needsLayout = true } }
    }
    var stageInsets = NSEdgeInsets() {
        didSet { if !NSEdgeInsetsEqual(stageInsets, oldValue) { needsLayout = true } }
    }
    var isZoomed: Bool { scale > 1 }

    private let pan = ViewerScrollPan.ScrollPanView()
    private let fitButton = ViewerFitButton(identifier: "viewer.video.fit")
    private var scale: CGFloat = 1
    private var offset: CGPoint = .zero
    private var pinchStart: (scale: CGFloat, offset: CGPoint)?
    private var appliedOffset: CGPoint = .zero
    private let fitAnimation = ViewerFitAnimation()

    init(frame: NSRect, playerView: AVPlayerView = AVPlayerView()) {
        self.playerView = playerView
        super.init(frame: frame)
        addSubview(playerView)
        fitButton.onFit = { [weak self] in self?.zoomToFit() }
        pan.acceptsScroll = { [weak self] event in
            guard let self, let root = window?.contentView else { return false }
            var hit = root.hitTest(root.convert(event.locationInWindow, from: nil))
            while let view = hit {
                if view is NSControl { return false }
                if view === playerView { return true }
                hit = view.superview
            }
            return false
        }
        pan.onScroll = { [weak self] delta in
            guard let self else { return }
            fitAnimation.stop()
            offset.x += delta.width
            offset.y -= delta.height
            updatePicture()
        }
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        updatePicture()
    }

    private func zoomToFit() {
        pinchStart = nil
        let start = (scale: scale, offset: offset)
        fitAnimation.start(on: window?.screen, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) { [weak self] remaining in
            guard let self else { return }
            scale = 1 + (start.scale - 1) * remaining
            offset = CGPoint(x: start.offset.x * remaining, y: start.offset.y * remaining)
            updatePicture()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { fitAnimation.stop() }
    }

    private func updateFitButton() {
        fitButton.display(scale: scale)
        if isZoomed {
            if fitButton.superview == nil { addSubview(fitButton) }
            fitButton.sizeToFit()
            fitButton.setFrameOrigin(CGPoint(x: 16, y: bounds.height - stageInsets.top - fitButton.frame.height - 16))
        }
    }

    override func magnify(with event: NSEvent) {
        guard fittedRatio != nil else { super.magnify(with: event); return }
        fitAnimation.stop()
        if event.phase.contains(.began) { pinchStart = (scale, offset) }
        if event.phase.contains(.cancelled), let pinchStart {
            (scale, offset) = pinchStart
        } else {
            let point = convert(event.locationInWindow, from: nil)
            let next = min(8, max(1, scale * (1 + event.magnification)))
            let change = next / scale
            offset.x = offset.x * change + (point.x - bounds.midX) * (1 - change)
            offset.y = offset.y * change + (point.y - bounds.midY) * (1 - change)
            scale = next
        }
        if event.phase.contains(.ended), scale < 1.005 { scale = 1 }
        if !event.phase.intersection([.ended, .cancelled]).isEmpty { pinchStart = nil }
        updatePicture()
    }

    private func updatePicture() {
        guard !bounds.isEmpty, playerView.superview === self else { return }
        guard let fittedRatio else { playerView.frame = bounds; return }
        // The fitted stage already reserves toolbar space. Let AVKit pan over the
        // entire canvas without applying the window's titlebar inset a second time.
        if let superview {
            let safeTop = convert(superview.safeAreaRect, from: superview).maxY
            let overlap = max(0, bounds.maxY - safeTop)
            if additionalSafeAreaInsets.top != -overlap { additionalSafeAreaInsets.top = -overlap }
        }
        updateFitButton()
        let stage = CGRect(x: 0, y: stageInsets.bottom, width: bounds.width,
                           height: bounds.height - stageInsets.top - stageInsets.bottom)
        guard !stage.isEmpty else { return }
        let fit = AVMakeRect(aspectRatio: CGSize(width: fittedRatio, height: 1), insideRect: stage)
        let width = fit.width * scale
        let height = fit.height * scale
        let dx = max(0, (width - bounds.width) / 2)
        let dy = max(0, (height - bounds.height) / 2)
        offset.x = min(dx, max(-dx, offset.x))
        offset.y = min(dy, max(-dy, offset.y))
        let frame = CGRect(x: max(0, (bounds.width - width) / 2),
                           y: max(0, min(fit.midY - height / 2, bounds.height - height)),
                           width: min(width, bounds.width), height: min(height, bounds.height))
        // Until an edge reaches the window, resizing alone supplies the entire zoom.
        let magnification = max(width / frame.width, height / frame.height)
        guard frame != playerView.frame || playerView.magnification != magnification || appliedOffset != offset else { return }
        appliedOffset = offset

        // AVKit interprets the anchor in the previous zoom's coordinates. Start each
        // layout from fit so resizing and magnifying together never accumulate drift.
        if playerView.magnification != 1 { playerView.magnification = 1 }
        playerView.frame = frame
        if scale > 1 {
            playerView.layoutSubtreeIfNeeded()
            if magnification > 1 {
                let anchor = CGPoint(x: frame.width / 2 - offset.x / (magnification - 1),
                                     y: frame.height / 2 - offset.y / (magnification - 1))
                playerView.setMagnification(magnification, centeredAt: anchor)
            }
            if pan.superview == nil { addSubview(pan) }
            pan.frame = frame
            pan.isEnabled = true
        } else {
            pan.removeFromSuperview()
        }
    }
}
