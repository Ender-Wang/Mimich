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
    private var appliedPicture = CGRect.zero
    private let fitAnimation = ViewerFitAnimation()

    private var geometry: ViewerZoomGeometry? {
        guard let fittedRatio else { return nil }
        let stage = CGRect(x: 0, y: stageInsets.bottom, width: bounds.width,
                           height: bounds.height - stageInsets.top - stageInsets.bottom)
        guard !stage.isEmpty else { return nil }
        return ViewerZoomGeometry(fit: AVMakeRect(aspectRatio: CGSize(width: fittedRatio, height: 1), insideRect: stage))
    }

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
            // Scrolling may reveal a cropped edge, but must not increase a margin.
            let left = max(0, bounds.minX - appliedPicture.minX)
            let right = max(0, appliedPicture.maxX - bounds.maxX)
            let bottom = max(0, bounds.minY - appliedPicture.minY)
            let top = max(0, appliedPicture.maxY - bounds.maxY)
            offset.x += min(left, max(-right, delta.width))
            offset.y += min(bottom, max(-top, -delta.height))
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
        guard let geometry else { super.magnify(with: event); return }
        fitAnimation.stop()
        if event.phase.contains(.began) { pinchStart = (scale, offset) }
        if event.phase.contains(.cancelled), let pinchStart {
            (scale, offset) = pinchStart
        } else {
            let point = convert(event.locationInWindow, from: nil)
            let next = min(8, max(1, scale * (1 + event.magnification)))
            offset = geometry.offset(offset, from: scale, to: next, around: point)
            scale = next
        }
        if event.phase.contains(.ended), scale < 1.005 { scale = 1 }
        if !event.phase.intersection([.ended, .cancelled]).isEmpty { pinchStart = nil }
        updatePicture()
    }

    private func updatePicture() {
        guard !bounds.isEmpty, playerView.superview === self else { return }
        guard let geometry else { playerView.frame = bounds; return }
        // The fitted stage already reserves toolbar space. Let AVKit pan over the
        // entire canvas without applying the window's titlebar inset a second time.
        if let superview {
            let safeTop = convert(superview.safeAreaRect, from: superview).maxY
            let overlap = max(0, bounds.maxY - safeTop)
            if additionalSafeAreaInsets.top != -overlap { additionalSafeAreaInsets.top = -overlap }
        }
        updateFitButton()
        let fit = geometry.fit
        let width = fit.width * scale
        let height = fit.height * scale
        offset = geometry.bounded(offset, at: scale)
        let picture = CGRect(x: fit.midX + offset.x - width / 2, y: fit.midY + offset.y - height / 2,
                             width: width, height: height)
        let frame = bounds.contains(picture) ? picture : picture.intersection(bounds)
        // Until an edge reaches the window, resizing alone supplies the entire zoom.
        let magnification = max(width / frame.width, height / frame.height)
        guard frame != playerView.frame || playerView.magnification != magnification || appliedPicture != picture else { return }
        appliedPicture = picture

        // AVKit interprets the anchor in the previous zoom's coordinates. Start each
        // layout from fit so resizing and magnifying together never accumulate drift.
        if playerView.magnification != 1 { playerView.magnification = 1 }
        playerView.frame = frame
        if scale > 1 {
            playerView.layoutSubtreeIfNeeded()
            if magnification > 1 {
                // Frame placement already accounts for the part that fits in the window.
                let anchor = CGPoint(x: frame.width / 2 - (picture.midX - frame.midX) / (magnification - 1),
                                     y: frame.height / 2 - (picture.midY - frame.midY) / (magnification - 1))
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
