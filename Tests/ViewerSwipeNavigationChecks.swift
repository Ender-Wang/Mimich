// swiftc -parse-as-library ImmichGallery/Views/Viewer/{ViewerSwipeNavigation,ViewerScrollPan,ViewerZoomFit,ViewerVideoViewport}.swift Tests/ViewerSwipeNavigationChecks.swift -o build/check-viewer-swipe && build/check-viewer-swipe
import AppKit
import AVKit
import SwiftUI

@main struct ViewerSwipeNavigationChecks {
    /// Synthetic AppKit scroll event; a physical trackpad gesture still needs manual checking.
    final class ScrollEvent: NSEvent {
        weak var targetWindow: NSWindow?
        var location = CGPoint(x: 100, y: 100)
        var delta = CGSize.zero
        var gesturePhase: NSEvent.Phase = []
        var momentum: NSEvent.Phase = []
        var precise = true
        var inverted = false
        var time: TimeInterval = 0
        override var type: NSEvent.EventType { .scrollWheel }
        override var window: NSWindow? { targetWindow }
        override var locationInWindow: NSPoint { location }
        override var scrollingDeltaX: CGFloat { delta.width }
        override var scrollingDeltaY: CGFloat { delta.height }
        override var phase: NSEvent.Phase { gesturePhase }
        override var momentumPhase: NSEvent.Phase { momentum }
        override var hasPreciseScrollingDeltas: Bool { precise }
        override var isDirectionInvertedFromDevice: Bool { inverted }
        override var timestamp: TimeInterval { time }
    }

    @MainActor static var clock: TimeInterval = 0

    @MainActor static func event(_ window: NSWindow?, _ dx: CGFloat, _ dy: CGFloat = 0,
                                 phase: NSEvent.Phase = [], momentum: NSEvent.Phase = [],
                                 precise: Bool = true) -> ScrollEvent {
        clock += 0.01
        let event = ScrollEvent()
        event.targetWindow = window
        event.delta = CGSize(width: dx, height: dy)
        event.gesturePhase = phase
        event.momentum = momentum
        event.precise = precise
        event.time = clock
        return event
    }

    /// Feeds a full gesture and returns how many events were consumed.
    @MainActor @discardableResult
    static func swipe(_ view: ViewerSwipeNavigation.SwipeView, _ window: NSWindow?, steps: [(CGFloat, CGFloat)],
                      end: NSEvent.Phase = .ended, momentum: [(CGFloat, CGFloat)] = []) -> Int {
        var consumed = 0
        for (index, step) in steps.enumerated() {
            let e = event(window, step.0, step.1, phase: index == 0 ? .began : .changed)
            if view.handleScroll(e) == nil { consumed += 1 }
        }
        if view.handleScroll(event(window, 0, 0, phase: end)) == nil { consumed += 1 }
        for (index, step) in momentum.enumerated() {
            let phase: NSEvent.Phase = index == 0 ? .began : index == momentum.count - 1 ? .ended : .changed
            if view.handleScroll(event(window, step.0, step.1, momentum: phase)) == nil { consumed += 1 }
        }
        return consumed
    }

    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        checkInterruptedPaging()
        checkReleaseMotion()
        checkPageSwipes()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let container = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        window.contentView = container
        let stage = CGRect(x: 20, y: 50, width: 800, height: 500)
        let pulled = ViewerPull(distance: 90, height: stage.height)
        let frame = pulled.frame(in: stage)
        precondition(pulled.progress == 0.5 && abs(frame.midX - stage.midX) < 0.01 && abs(frame.midY - stage.midY - 90) < 0.01
                     && abs(frame.width - 736) < 0.01 && abs(frame.height - 460) < 0.01,
                     "The return flight must start at the live image's scale and vertical offset")
        precondition(ViewerPull().frame(in: stage) == stage)
        precondition(pulled.sourceOpacity(covered: true) == pulled.sourceOpacity(covered: false),
                     "Clearing the viewer ID must preserve the in-progress reveal")
        precondition(ViewerPull().sourceOpacity(covered: false) == 1)
        let view = ViewerSwipeNavigation.SwipeView(frame: container.bounds)
        container.addSubview(view)
        var active = true
        var pageSwipe = true
        var current = true
        var steps: [Int] = []
        view.isEnabled = true
        view.isCurrent = { current }
        view.isWindowActive = { _ in active }
        view.pageSwipeEnabled = { pageSwipe }
        var actions: [ViewerSwipeTracker.Action] = []
        view.onSwipe = { action, _ in
            actions.append(action)
            if case .navigate(let step, _) = action { steps.append(step) }
        }
        let horizontal: [(CGFloat, CGFloat)] = [(-6, 0), (-12, 1), (-20, -1), (-15, 0)]

        // Fingers left with natural scrolling yield negative deltas: the next photo slides in.
        let consumed = swipe(view, window, steps: horizontal, momentum: [(-30, 0), (-20, 0), (-5, 0)])
        precondition(steps == [1], "One completed horizontal swipe moves exactly one photo forward")
        precondition(actions.dropLast() == [-18, -38, -53].map { .drag(CGSize(width: $0, height: 0)) }[...],
                     "Report all horizontal movement before committing, including the initial unclaimed distance")
        guard case .navigate(1, let velocity) = actions.last else { fatalError("Missing release") }
        precondition(abs(velocity + 1500) < 0.01, "Release must carry signed velocity in points per second")
        precondition(consumed == 3 + 1 + 3, "After claiming, the rest of the gesture and its momentum are swallowed")
        swipe(view, window, steps: horizontal.map { (-$0.0, $0.1) })
        precondition(steps == [1, -1], "Positive deltas move to the previous photo")

        // Direction comes from the deltas, which already reflect the scroll direction setting.
        let invertedStart = event(window, 10, 0, phase: .began)
        invertedStart.inverted = true
        _ = view.handleScroll(invertedStart)
        _ = view.handleScroll(event(window, 40, 0, phase: .changed))
        _ = view.handleScroll(event(window, 0, 0, phase: .ended))
        precondition(steps == [1, -1, -1], "isDirectionInvertedFromDevice must not flip the delta direction again")

        swipe(view, window, steps: [(-5, 0), (-10, 0), (-6, 0)])
        precondition(steps.count == 3, "A short swipe must not navigate")
        let cancelled = swipe(view, window, steps: horizontal, end: .cancelled)
        precondition(steps.count == 3 && cancelled == 4, "A cancelled swipe is swallowed without navigating")

        // A momentum-only stream (no new gesture) never navigates or is swallowed.
        let stray = event(window, -80, 0, momentum: .began)
        precondition(view.handleScroll(stray) === stray && steps.count == 3, "Momentum alone must not navigate")
        precondition(view.handleScroll(event(window, -80, 0, momentum: .ended)) != nil)

        // A downward pull belongs to the viewer even when horizontal page swipes are disabled.
        pageSwipe = false
        let down = swipe(view, window, steps: [(0, 10), (1, 55)], momentum: [(0, 20), (0, 10)])
        precondition(down == 5 && steps.count == 3, "A downward pull and its momentum must not scroll the underlying grid")
        precondition(actions.suffix(3) == [.drag(CGSize(width: 0, height: 10)), .drag(CGSize(width: 0, height: 65)), .dismiss])
        swipe(view, window, steps: [(0, 60), (0, -65)])
        precondition(actions.suffix(2) == [.drag(.zero), .cancel(velocity: 0)], "A pull can reverse without dismissing")
        swipe(view, window, steps: [(0, 90)], end: .cancelled)
        precondition(actions.last == .cancel(velocity: 0))
        pageSwipe = true
        swipe(view, window, steps: [(-120, 0), (28, 0)])
        guard case .cancel(let reversal) = actions.last else { fatalError("A fast reversal must cancel") }
        precondition(abs(reversal - 2800) < 0.01, "Carry reversal velocity into the return spring")
        _ = view.handleScroll(event(window, -10, 0, phase: .began))
        _ = view.handleScroll(event(window, -36, 0, phase: .changed))
        clock += 0.3
        _ = view.handleScroll(event(window, 0, 0, phase: .ended))
        precondition(actions.last == .cancel(velocity: 0), "Pausing before release cancels a short flick")
        swipe(view, window, steps: [(-75, 0), (75, 0)])
        precondition(actions.suffix(2) == [.drag(.zero), .cancel(velocity: 0)], "Returning to the origin must clear the peek")
        let slider = NSSlider(frame: CGRect(x: 40, y: 90, width: 120, height: 20))
        container.addSubview(slider)
        precondition(swipe(view, window, steps: horizontal) == 0, "Native sliders keep their gestures")
        slider.removeFromSuperview()
        checkPhotoFit(container)
        checkVideoZoom(view, window, container)
        _ = view.handleScroll(event(window, 12, 0, phase: .began))
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        precondition(actions.last == .cancel(velocity: 0), "Losing focus must retract an in-progress peek")
        _ = view.handleScroll(event(window, 70, 0, phase: .ended))

        // Vertical intent is locked even if the fingers drift horizontally.
        let verticalStart = event(window, 1, -6, phase: .began)
        precondition(view.handleScroll(verticalStart) === verticalStart)
        let vertical = event(window, -2, -20, phase: .changed)
        precondition(view.handleScroll(vertical) == nil, "An upward swipe at fit belongs to Info")
        let lateHorizontal = event(window, -80, 0, phase: .changed)
        precondition(view.handleScroll(lateHorizontal) == nil, "Once vertical, the gesture remains vertical")
        precondition(view.handleScroll(event(window, 0, 0, phase: .ended)) == nil)
        precondition(actions.last == .cancel(velocity: 0), "A short upward swipe cancels")
        let verticalMomentum = event(window, 0, -40, momentum: .began)
        precondition(view.handleScroll(verticalMomentum) == nil, "Vertical momentum cannot open Info")
        _ = view.handleScroll(event(window, 0, 0, momentum: .ended))
        checkInfoGestures(view, window)
        swipe(view, window, steps: [(-30, -25), (-30, -25)])
        precondition(steps.count == 3, "Diagonal swipes are not navigation")

        // Traditional mouse wheels and unphased scrolling are never consumed.
        let wheel = event(window, -80, 0, precise: false)
        precondition(view.handleScroll(wheel) === wheel && steps.count == 3, "Mouse wheel scrolling is untouched")
        let unphased = event(window, -80, 0)
        precondition(view.handleScroll(unphased) === unphased, "Unphased precise scrolling is untouched")

        // Native "Swipe between pages" off: two-finger horizontal scrolls pass through.
        pageSwipe = false
        precondition(swipe(view, window, steps: horizontal) == 0 && steps.count == 3, "Respect the Swipe between pages setting")
        pageSwipe = true

        // Zoomed photos disable the swipe. The gesture belongs to ViewerScrollPan.
        view.isEnabled = false
        precondition(swipe(view, window, steps: horizontal) == 0 && steps.count == 3, "Zoomed viewers keep scroll events")
        precondition(swipe(view, window, steps: [(0, -90)]) == 0, "Zoomed photos pan instead of opening Info")
        view.isEnabled = true
        _ = view.handleScroll(event(window, -20, 0, phase: .began))
        view.isEnabled = false
        _ = view.handleScroll(event(window, -40, 0, phase: .changed))
        view.isEnabled = true
        let afterZoom = event(window, -40, 0, phase: .changed)
        precondition(view.handleScroll(afterZoom) === afterZoom, "Zooming mid-gesture abandons the swipe")
        _ = view.handleScroll(event(window, 0, 0, phase: .ended))
        precondition(steps.count == 3)

        // Inactive window, other windows, outside the viewport and replaced viewers.
        active = false
        precondition(swipe(view, window, steps: horizontal) == 0 && steps.count == 3, "Inactive windows don't navigate")
        active = true
        precondition(swipe(view, nil, steps: horizontal) == 0 && steps.count == 3, "Ignore another window's events")
        let outside = event(window, -20, 0, phase: .began)
        outside.location = CGPoint(x: 400, y: 100)
        precondition(view.handleScroll(outside) === outside, "Ignore scrolling outside the photo viewport")
        current = false
        precondition(swipe(view, window, steps: horizontal) == 0 && steps.count == 3, "A fading-out viewer leaves the gesture alone")
        current = true

        // The photo shown after a swipe still swallows that gesture's momentum.
        _ = swipe(view, window, steps: horizontal)
        precondition(steps.count == 4)
        let next = ViewerSwipeNavigation.SwipeView(frame: container.bounds)
        next.isEnabled = true
        next.isCurrent = { true }
        next.isWindowActive = { _ in true }
        next.pageSwipeEnabled = { true }
        next.onSwipe = view.onSwipe
        current = false
        container.addSubview(next)
        let carried = event(window, -60, 0, momentum: .began)
        precondition(view.handleScroll(carried) === carried, "The replaced photo ignores the event")
        precondition(next.handleScroll(carried) == nil, "Momentum after a swipe is swallowed by the new photo")
        precondition(next.handleScroll(event(window, -10, 0, momentum: .ended)) == nil && steps.count == 4,
                     "Momentum never adds another photo change")

        // The same event delivered to two monitors is processed once.
        current = true
        let first = event(window, -20, 0, phase: .began)
        _ = view.handleScroll(first)
        _ = next.handleScroll(first)
        let middle = event(window, -40, 0, phase: .changed)
        _ = view.handleScroll(middle)
        _ = next.handleScroll(middle)
        let ending = event(window, 0, 0, phase: .ended)
        precondition(view.handleScroll(ending) == nil && next.handleScroll(ending) == nil)
        precondition(steps.count == 5, "Duplicate monitors must not navigate twice")
        next.removeFromSuperview()
        next.stopMonitoring()

        // Detached viewers stop handling scrolling.
        view.removeFromSuperview()
        precondition(swipe(view, window, steps: horizontal) == 0 && steps.count == 5, "Detached viewers must not navigate")
        view.stopMonitoring()

        // Zoomed panning keeps working exactly as before at the same time.
        let pan = ViewerScrollPan.ScrollPanView(frame: container.bounds)
        container.addSubview(pan)
        var panned: [CGSize] = []
        pan.isEnabled = true
        pan.onScroll = { panned.append($0) }
        let zoomed = event(window, -12.5, 24, phase: .changed)
        precondition(pan.handleScroll(zoomed) == nil && panned == [CGSize(width: -12.5, height: 24)],
                     "ViewerScrollPan still pans both axes when zoomed")
        pan.stopMonitoring()
        window.orderOut(nil)
        print("Viewer swipe navigation checks passed")
    }

    @MainActor private static func checkPhotoFit(_ container: NSView) {
        let fit = CGRect(x: 205, y: 54, width: 390, height: 390)
        let geometry = ViewerZoomGeometry(fit: fit)
        let cursor = CGPoint(x: 498, y: 174)
        let zoomed = geometry.offset(.zero, from: 1, to: 2.5, around: cursor)
        precondition(zoomed == CGPoint(x: -147, y: 112.5), "Both axes must zoom about the pointer")
        let panned = CGPoint(x: zoomed.x + 25, y: zoomed.y - 10)
        let next = geometry.offset(panned, from: 2.5, to: 5, around: cursor)
        precondition(next == CGPoint(x: -342, y: 280), "A second zoom must preserve the point after a pan")
        precondition(geometry.offset(next, from: 5, to: 2.5, around: cursor) == panned)
        precondition(geometry.offset(panned, from: 2.5, to: 1, around: cursor) == .zero)
        precondition(geometry.offset(.zero, from: 1, to: 2.5, around: nil) == .zero)

        let animation = ViewerFitAnimation()
        var remaining: CGFloat = 1
        let host = NSHostingView(rootView: ViewerPhotoFitButton(scale: 2.5) {
            animation.start(on: container.window?.screen, reduceMotion: true) { remaining = $0 }
        })
        host.frame = container.bounds
        container.addSubview(host)
        defer { host.removeFromSuperview() }
        host.layoutSubtreeIfNeeded()
        func findButton(in view: NSView) -> ViewerFitButton? {
            if let button = view as? ViewerFitButton { return button }
            for child in view.subviews {
                if let button = findButton(in: child) { return button }
            }
            return nil
        }
        guard let button = findButton(in: host) else { fatalError("Missing photo Fit button") }
        precondition(button.isEnabled && button.title.contains("250"))
        button.performClick(nil)
        precondition(remaining == 0, "Reduce Motion should restore fit immediately")
        host.rootView = ViewerPhotoFitButton(scale: 1) {}
        host.layoutSubtreeIfNeeded()
        precondition(!button.isEnabled, "Fit should be inactive at the original photo size")
    }

    private final class Pinch: NSEvent {
        var amount: CGFloat = 0
        var step: NSEvent.Phase = []
        var point = CGPoint(x: 150, y: 150)
        override var type: NSEvent.EventType { .magnify }
        override var locationInWindow: NSPoint { point }
        override var phase: NSEvent.Phase { step }
        override var magnification: CGFloat { amount }
    }

    @MainActor private static func checkVideoZoom(_ view: ViewerSwipeNavigation.SwipeView, _ window: NSWindow, _ container: NSView) {
        let viewport = ViewerVideoViewport(frame: container.bounds)
        let video = viewport.playerView
        viewport.fittedRatio = 0.5
        container.addSubview(viewport)
        defer { viewport.removeFromSuperview() }
        viewport.layoutSubtreeIfNeeded()
        let fit = video.frame
        precondition(fit == CGRect(x: 75, y: 0, width: 150, height: 300))
        func pinch(_ amount: CGFloat, end: NSEvent.Phase = .ended, at point: CGPoint = CGPoint(x: 150, y: 150)) {
            for phase in [NSEvent.Phase.began, .changed, end] {
                let event = Pinch()
                event.point = point
                event.amount = phase == .changed ? amount : 0
                event.step = phase
                viewport.magnify(with: event)
            }
        }
        let cursor = CGPoint(x: 190, y: 180)
        pinch(0.5, at: cursor)
        precondition(video.frame.minX + (cursor.x - fit.minX) * 1.5 == cursor.x,
                     "The video must follow the pointer while growing into the side margins")
        pinch(-0.5, at: cursor)
        precondition(video.frame == fit)
        pinch(0.5)
        precondition(video.frame.width == 225 && video.frame.height == 300 && video.frame.midX == fit.midX,
                     "Pinching a portrait video must expand its box into the side margins")
        guard let button = viewport.subviews.compactMap({ $0 as? NSButton }).first else { fatalError("Missing Fit button") }
        precondition(button.isEnabled && button.title.contains("150"))
        pinch(1, end: .cancelled)
        precondition(video.frame.width == 225 && video.magnification == 1.5)
        let horizontal: [(CGFloat, CGFloat)] = [(-6, 0), (-12, 1), (-20, -1), (-15, 0)]
        precondition(swipe(view, window, steps: horizontal, momentum: [(-20, 0), (-10, 0)]) == 0,
                     "Panning a magnified video must not switch assets")
        precondition(swipe(view, window, steps: [(0, 10), (0, 90)]) == 0,
                     "Panning a magnified video must not dismiss the viewer")
        button.performClick(nil)
        let deadline = Date(timeIntervalSinceNow: 1)
        while button.isEnabled && Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
        precondition(!button.isEnabled && video.frame == fit && video.magnification == 1)
        precondition(swipe(view, window, steps: horizontal, end: .cancelled) == 4,
                     "Returning to fit restores viewer gestures")
        viewport.fittedRatio = 2
        viewport.layoutSubtreeIfNeeded()
        pinch(0.5)
        precondition(video.frame.height == 225 && video.frame.width == 300)
        pinch(-0.5)
        precondition(!button.isEnabled && video.frame.height == 150)
        // A full-size content window passes its titlebar safe area to the player.
        container.additionalSafeAreaInsets.top = 54
        defer { container.additionalSafeAreaInsets.top = 0 }
        viewport.stageInsets = NSEdgeInsets(top: 54, left: 0, bottom: 56, right: 0)
        viewport.fittedRatio = 0.5
        viewport.layoutSubtreeIfNeeded()
        let resting = video.frame
        precondition(resting.minY == 56 && resting.maxY == 246)
        pinch(0.2)
        precondition(video.frame.height == 228 && video.frame.width == 114 && video.magnification == 1)
        precondition(video.safeAreaInsets.top == 0, "The toolbar must not push down the growing video")
        precondition(swipe(view, window, steps: horizontal) == 0, "A growing video owns the gesture before any cropping")
        pinch(2)
        precondition(video.frame == viewport.bounds && button.frame.maxY < resting.maxY)
        precondition(container.safeAreaInsets.top == 54 && video.safeAreaInsets.top == 0,
                     "Only the video canvas consumes the titlebar inset")
        button.performClick(nil)
        pinch(0.2)
        let interrupted = video.frame
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.35))
        precondition(viewport.isZoomed && video.frame == interrupted, "A new pinch takes over the Fit animation")
        pinch(-0.95)
        precondition(video.frame == resting && !button.isEnabled)
    }

    private static func checkPageSwipes() {
        var tracker = ViewerSwipeTracker()
        var directions = ViewerSwipeTracker.PageDirections(right: true, left: false)
        var time: TimeInterval = 0
        func send(_ x: CGFloat, _ y: CGFloat, _ phase: NSEvent.Phase, enabled: Bool = true) -> ViewerSwipeTracker.Action? {
            time += 0.02
            return tracker.handle(phase: phase, delta: CGSize(width: x, height: y), time: time,
                                  viewport: CGSize(width: 800, height: 500), pageSwipeEnabled: enabled,
                                  infoOpen: false, pages: directions)
        }
        precondition(send(-30, 0, .began) == nil && send(100, 0, .changed) == nil, "Left never starts Back")
        precondition(send(2, 20, .began) == nil && send(80, 2, .changed) == nil, "Keep vertical scrolling")
        precondition(send(15, 18, .began) == nil && send(20, 0, .began, enabled: false) == nil)
        precondition(send(5, 0, .began) == nil && send(35, 0, .changed) == .drag(CGSize(width: 40, height: 0)))
        guard case .navigate(-1, let speed) = send(0, 0, .ended), speed > 650 else { fatalError("A short flick commits Back") }
        precondition(send(0, 0, .ended) == nil, "One gesture pops once")
        _ = send(230, 0, .began)
        precondition(send(-290, 0, .changed) == .drag(.zero), "Reversal cannot preview Forward")
        precondition(send(0, 0, .ended) == .cancel(velocity: 0))
        _ = send(220, 0, .began)
        precondition(send(0, 0, .cancelled) == .cancel(velocity: 0))
        _ = send(60, 0, .began)
        time += 0.2
        precondition(send(0, 0, .ended) == .cancel(velocity: 0), "A short slow peek returns to the detail")
        directions = .init(right: false, left: true)
        precondition(send(35, 0, .began) == nil, "The first tab has no previous neighbor")
        precondition(send(-40, 0, .began) == .drag(CGSize(width: -40, height: 0)))
        precondition(send(-45, 0, .changed) == .drag(CGSize(width: -85, height: 0)))
        guard case .navigate(1, let left) = send(0, 0, .ended), left < -650 else { fatalError("Next tab preserves flick speed") }
        directions = .init(right: true, left: true)
        _ = send(-220, 0, .began)
        precondition(send(470, 0, .changed) == .drag(.zero), "Reversing a tab peek cannot select the other neighbor")
        precondition(send(0, 0, .ended) == .cancel(velocity: 0))
        precondition(send(-200, 0, .began, enabled: false) == nil)
    }

    @MainActor private static func checkInfoGestures(_ view: ViewerSwipeNavigation.SwipeView, _ window: NSWindow) {
        let original = view.onSwipe
        let originalInfo = view.infoOpen
        let originalPaging = view.pageSwipeEnabled
        defer {
            view.onSwipe = original
            view.infoOpen = originalInfo
            view.pageSwipeEnabled = originalPaging
        }
        var open = false
        var actions: [ViewerSwipeTracker.Action] = []
        view.infoOpen = { open }
        view.onSwipe = { action, _ in
            actions.append(action)
            if action == .showInfo { open = true }
            if action == .hideInfo { open = false }
        }
        swipe(view, window, steps: [(0, -90), (0, 190)])
        precondition(actions.suffix(2) == [.dragInfo(progress: 0), .cancel(velocity: 0)],
                     "Reversing an upward swipe must not pull the viewer down")
        swipe(view, window, steps: [(0, -90)], end: .cancelled)
        precondition(!open && actions.last == .cancel(velocity: 0))
        view.pageSwipeEnabled = { false }
        swipe(view, window, steps: [(0, -33), (0, -33)])
        precondition(open && actions.suffix(3) == [.dragInfo(progress: 0.5), .dragInfo(progress: 1), .showInfo],
                     "Info tracks vertical progress even with horizontal paging disabled")
        let popover = NSWindow(contentRect: window.frame, styleMask: .borderless, backing: .buffered, defer: false)
        precondition(swipe(view, popover, steps: [(0, 120)]) == 0 && open, "Info keeps scrolling in its own window")
        view.pageSwipeEnabled = originalPaging
        swipe(view, window, steps: [(0, -90)])
        precondition(open, "Swiping up again must not toggle Info off")
        swipe(view, window, steps: [(-90, 0)])
        guard case .navigate(1, _) = actions.last, open else { fatalError("Page without closing Info") }
        swipe(view, window, steps: [(0, 90)], end: .cancelled)
        precondition(open && actions.suffix(2) == [.dragInfo(progress: 1), .cancel(velocity: 0)])
        actions.removeAll()
        let consumed = swipe(view, window, steps: [(0, 33), (0, 250)], momentum: [(0, 300), (0, 100)])
        precondition(consumed == 5 && !open && actions == [.dragInfo(progress: 0.5), .dragInfo(progress: 1), .hideInfo],
                     "A strong pull closes only Info and never starts the grid reveal")
        swipe(view, window, steps: [(0, 90)])
        precondition(actions.last == .dismiss, "A separate pull now dismisses the viewer")
        open = true
        _ = view.handleScroll(event(window, 0, 3, phase: .began))
        open = false
        _ = view.handleScroll(event(window, 0, 200, phase: .changed))
        _ = view.handleScroll(event(window, 0, 0, phase: .ended))
        precondition(actions.last == .cancel(velocity: 0), "Closing Info externally must not retarget a pending swipe")
    }

    /// A second gesture can arrive before the first slide has reached its center.
    private static func checkInterruptedPaging() {
        let viewport = CGSize(width: 400, height: 240)
        let travel = ViewerPagePosition.travel(in: viewport)
        for step in [-1, 1] {
            let direction = CGFloat(step)
            var page = ViewerPagePosition()
            page.drag(-direction * 103, viewport: viewport, hasNeighbor: true)
            let outgoing = -page.fraction * travel
            let incoming = (direction - page.fraction) * travel
            precondition(incoming - outgoing == direction * 412, "Keep both page centers one viewport and gap apart")
            let strip = (direction - page.fraction) * 62
            page.advance(step)
            precondition((-direction - page.fraction) * travel == outgoing)
            precondition(-page.fraction * travel == incoming && -page.fraction * 62 == strip,
                         "Changing selection on release must preserve the photo and filmstrip positions")
            page.drag(-direction * 34, viewport: viewport, hasNeighbor: true)
            precondition(abs(-page.fraction * travel + direction * 34) < 0.01,
                         "The next drag is relative to the newly selected asset")
            page.advance(step)
            precondition(abs(page.fraction * travel + direction * (travel - 34)) < 0.01)
        }
    }

    private static func checkReleaseMotion() {
        let viewport = CGSize(width: 988, height: 600)
        for step in [-1, 1] {
            for distance in [50.0, 300.0, 800.0] {
                var page = ViewerPagePosition()
                page.drag(-CGFloat(step) * (1000 - distance), viewport: viewport, hasNeighbor: true)
                page.advance(step)
                let speed = -CGFloat(step) * 3200
                let release = page.release(velocity: speed, viewport: viewport)
                precondition(abs(release.initialVelocity * distance - abs(speed)) < 0.01)
                precondition(abs(release.spring.dampingRatio - 1) < 0.001)
                var previous = 0.0
                for frame in 1...120 {
                    let position = release.spring.value(target: 1.0, initialVelocity: release.initialVelocity,
                                                        time: Double(frame) / 120)
                    precondition(position >= previous - 0.000001 && position <= 1.000001, "No bounce past center")
                    previous = position
                }
                precondition(previous > 0.999)
            }
        }
        let short = ViewerPageSpring(distance: 50, velocity: 0)
        let long = ViewerPageSpring(distance: 800, velocity: 0)
        precondition(short.spring.settlingDuration < long.spring.settlingDuration)
    }
}
