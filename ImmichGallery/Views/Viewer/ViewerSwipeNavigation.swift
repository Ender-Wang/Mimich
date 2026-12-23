import AppKit
import AVKit
import SwiftUI

/// All assets share one page width, including the gap between consecutive pages.
struct ViewerPagePosition: Equatable {
    var fraction: CGFloat = 0

    static func travel(in size: CGSize) -> CGFloat { size.width + 12 }

    mutating func drag(_ distance: CGFloat, viewport: CGSize, hasNeighbor: Bool) {
        let progress = -distance / Self.travel(in: viewport)
        fraction = hasNeighbor ? min(1, max(-1, progress)) : progress / (3 + 10 * abs(progress))
    }

    mutating func advance(_ step: Int) {
        fraction -= CGFloat(step)
    }

    func release(velocity: CGFloat, viewport: CGSize) -> ViewerPageSpring {
        ViewerPageSpring(distance: fraction * Self.travel(in: viewport), velocity: velocity)
    }
}

struct ViewerPageSpring {
    let spring: Spring
    let initialVelocity: Double

    // Both inputs use screen coordinates. SwiftUI expects velocity in remaining distances per second.
    init(distance: CGFloat, velocity: CGFloat) {
        initialVelocity = abs(distance) < 0.5 ? 0 : velocity / distance
        // Short moves settle more quickly. For critical damping, a rate at least as high
        // as the incoming velocity in these units prevents crossing the destination.
        let response = 0.16 + 0.13 * min(1, sqrt(abs(distance) / 900))
        let rate = max(2 * Double.pi / response, initialVelocity)
        spring = Spring(stiffness: rate * rate, damping: 2 * rate)
    }

    var animation: Animation { .interpolatingSpring(spring, initialVelocity: initialVelocity) }
}

/// Resolve the visible neighbor from the displayed position, even when a second swipe
/// starts while the first page is still sliding into place.
struct ViewerPageTrack<Content: View>: View, Animatable {
    var animatableData: CGFloat
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View { content(animatableData) }
}

/// The live photo and the grid's return animation use the same transform at handoff.
struct ViewerPull: Equatable {
    let distance: CGFloat
    let progress: CGFloat

    init(distance: CGFloat = 0, height: CGFloat = 0) {
        self.distance = max(0, distance)
        progress = min(1, self.distance / max(1, height * 0.36))
    }

    var scale: CGFloat { 1 - 0.16 * progress }

    // Keep the partial reveal through handoff. The return flight clears the pull as it shrinks.
    func sourceOpacity(covered: Bool, resting: Double = 1) -> Double {
        covered || distance > 0 ? progress : resting
    }

    func frame(in stage: CGRect) -> CGRect {
        stage.insetBy(dx: stage.width * (1 - scale) / 2, dy: stage.height * (1 - scale) / 2)
            .offsetBy(dx: 0, dy: distance)
    }
}

/// Lock one axis for a phased trackpad gesture. AppKit already accounts for scroll direction.
struct ViewerSwipeTracker {
    struct PageDirections: Equatable {
        let right: Bool
        let left: Bool
    }

    enum Action: Equatable {
        case drag(CGSize)
        case dragInfo(progress: CGFloat)
        case cancel(velocity: CGFloat)
        case navigate(Int, velocity: CGFloat)
        case showInfo
        case hideInfo
        case dismiss
    }

    private enum Axis { case horizontal, up, down }
    private var axis: Axis?
    private var swipingLeft: Bool?
    private var infoWasOpen = false
    private var total = CGSize.zero
    private var lastTime: TimeInterval?
    private var velocity: CGFloat = 0

    var claimed: Bool { axis != nil }

    mutating func handle(phase: NSEvent.Phase, delta: CGSize, time: TimeInterval,
                         viewport: CGSize, pageSwipeEnabled: Bool, infoOpen: Bool, pages: PageDirections? = nil) -> Action? {
        if phase.contains(.began) {
            self = Self()
            lastTime = time
            infoWasOpen = infoOpen
        }
        guard let lastTime else { return nil }
        // An outside dismissal or keyboard shortcut must never retarget the same pull.
        if infoOpen != infoWasOpen {
            self = Self()
            return .cancel(velocity: 0)
        }
        let ended = phase.contains(.ended) || phase.contains(.cancelled)
        defer { if ended { self = Self() } }
        total.width += delta.width
        total.height += delta.height
        if axis == nil {
            guard !ended, max(abs(total.width), abs(total.height)) >= 8 else { return nil }
            if pageSwipeEnabled && abs(total.width) >= 1.5 * abs(total.height) {
                if let pages {
                    let left = total.width < 0
                    guard left ? pages.left : pages.right else { self = Self(); return nil }
                    swipingLeft = left
                }
                axis = .horizontal
            } else if pages == nil && abs(total.height) >= 1.5 * abs(total.width) {
                axis = total.height < 0 ? .up : .down
            } else {
                self = Self()
                return nil
            }
        }
        if phase.contains(.cancelled) { return .cancel(velocity: 0) }
        guard let axis else { return nil }
        let horizontal = axis == .horizontal
        let distance = switch axis {
        case .horizontal:
            // A reversal retracts the original page. Only the asset viewer can peek across the origin.
            if let swipingLeft { swipingLeft ? min(0, total.width) : max(0, total.width) } else { total.width }
        case .up: min(0, total.height)
        case .down: max(0, total.height)
        }
        let threshold = horizontal ? min(240, viewport.width * 0.22) : min(160, viewport.height * 0.22)
        let movement = horizontal ? delta.width : delta.height
        let elapsed = time - lastTime
        if elapsed > 0.08 { velocity = 0 }
        if movement != 0 && elapsed > 0 {
            velocity = movement / elapsed
            self.lastTime = time
        }
        guard ended else {
            if !horizontal, axis == .up || infoWasOpen {
                let progress = min(1, abs(distance) / max(32, threshold))
                return .dragInfo(progress: axis == .up && infoWasOpen ? 0 : progress)
            }
            return .drag(horizontal ? CGSize(width: distance, height: 0) : CGSize(width: 0, height: distance))
        }
        // A deliberate drag or a short flick can finish. Pulling back or pausing loses the flick.
        let speed = distance < 0 ? -velocity : velocity
        guard abs(distance) >= 32, speed > -400,
              abs(distance) >= threshold || speed >= 650 else {
            return .cancel(velocity: horizontal && distance != 0 ? velocity : 0)
        }
        if horizontal { return .navigate(distance > 0 ? -1 : 1, velocity: velocity) }
        if axis == .up { return .showInfo }
        return infoWasOpen ? .hideInfo : .dismiss
    }
}

@MainActor protocol ViewerZoomSurface {
    var isZoomed: Bool { get }
}

/// Local scroll monitor for the media viewport. Zoomed images and videos handle their own panning.
struct ViewerSwipeNavigation: NSViewRepresentable {
    let isEnabled: Bool
    let isCurrent: () -> Bool
    let infoOpen: () -> Bool
    let onSwipe: (ViewerSwipeTracker.Action, CGSize) -> Void

    func makeNSView(context: Context) -> SwipeView { SwipeView() }

    func updateNSView(_ view: SwipeView, context: Context) {
        view.isEnabled = isEnabled
        view.isCurrent = isCurrent
        view.infoOpen = infoOpen
        view.onSwipe = onSwipe
    }

    static func dismantleNSView(_ view: SwipeView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class SwipeView: NSView {
        // Only the momentum tail can transfer to a replacement viewer in the same window.
        private static weak var momentumWindow: NSWindow?
        private static var lastEvent: (id: ObjectIdentifier, time: TimeInterval, result: Bool)?
        private var tracker = ViewerSwipeTracker()
        var isEnabled = false
        var isCurrent: () -> Bool = { false }
        var infoOpen: () -> Bool = { false }
        var onSwipe: ((ViewerSwipeTracker.Action, CGSize) -> Void)?
        var isWindowActive: (NSWindow) -> Bool = { NSApp.isActive && $0.isKeyWindow }
        var pageSwipeEnabled: () -> Bool = { NSEvent.isSwipeTrackingFromScrollEventsEnabled }
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(cancelSwipe),
                                                   name: NSWindow.didResignKeyNotification, object: window)
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                return self.handleScroll(event)
            }
        }

        func stopMonitoring() {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            tracker = ViewerSwipeTracker()
        }

        @objc private func cancelSwipe() {
            if tracker.claimed { onSwipe?(.cancel(velocity: 0), bounds.size) }
            tracker = ViewerSwipeTracker()
        }

        // Give native controls and magnified video the entire gesture, including momentum.
        private func keepsNativeScroll(_ event: NSEvent, in window: NSWindow) -> Bool {
            guard let root = window.contentView else { return false }
            var hit = root.hitTest(root.convert(event.locationInWindow, from: nil))
            while let view = hit {
                if view is NSControl { return true }
                if let surface = view as? ViewerZoomSurface, surface.isZoomed { return true }
                if let video = view as? AVPlayerView, video.magnification > 1 { return true }
                hit = view.superview
            }
            return false
        }

        // The viewer's monitor disappears on dismissal. Keep the tail of this gesture off the grid.
        private static func absorbDismissalMomentum(in window: NSWindow) {
            Task { @MainActor [weak window] in
                let tail = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                    guard let window, event.window === window, momentumWindow === window else { return event }
                    if event.momentumPhase.isEmpty {
                        momentumWindow = nil
                        return event
                    }
                    if !event.momentumPhase.intersection([.ended, .cancelled]).isEmpty { momentumWindow = nil }
                    return nil
                }
                try? await Task.sleep(for: .seconds(2))
                if let tail { NSEvent.removeMonitor(tail) }
            }
        }

        func handleScroll(_ event: NSEvent) -> NSEvent? {
            guard let window, event.window === window, isCurrent(), event.hasPreciseScrollingDeltas else { return event }
            let id = ObjectIdentifier(event)
            if let last = Self.lastEvent, last.id == id, last.time == event.timestamp {
                return last.result ? nil : event
            }
            if !event.momentumPhase.isEmpty {
                guard Self.momentumWindow === window else { return event }
                if !event.momentumPhase.intersection([.ended, .cancelled]).isEmpty { Self.momentumWindow = nil }
                return nil
            }
            guard !event.phase.isEmpty else { return event }
            if !event.phase.intersection([.mayBegin, .began]).isEmpty {
                Self.momentumWindow = nil
                cancelSwipe()
                if event.phase.contains(.began), keepsNativeScroll(event, in: window) { return event }
            }
            // Info can own key focus. Only accept events over its main viewer, never the popover itself.
            let showingInfo = infoOpen()
            let ownsInfo = showingInfo && NSApp.isActive && window.isMainWindow && window.attachedSheet == nil
            guard isEnabled, isWindowActive(window) || ownsInfo, visibleRect.contains(convert(event.locationInWindow, from: nil))
            else { cancelSwipe(); return event }
            let action = tracker.handle(phase: event.phase,
                                        delta: CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY),
                                        time: event.timestamp, viewport: bounds.size, pageSwipeEnabled: pageSwipeEnabled(),
                                        infoOpen: showingInfo)
            Self.lastEvent = (id, event.timestamp, action != nil)
            guard let action else { return event }
            if event.phase.contains(.ended) { Self.momentumWindow = window }
            if action == .dismiss { Self.absorbDismissalMomentum(in: window) }
            onSwipe?(action, bounds.size)
            return nil
        }
    }
}
