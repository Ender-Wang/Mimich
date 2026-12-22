import AppKit
import SwiftUI

/// A single monitor for the window. Only the innermost destination previews its parent.
struct PageBackSwipe: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let navigation: PageNavigation
    let viewerPresented: Bool
    @State private var preview: PageBackPreview?
    @State private var settling: UUID?
    @State private var transitioning = false

    func body(content: Content) -> some View {
        let step = navigation.backStep
        let enabled = step != nil && !viewerPresented && !transitioning
        content
            .environment(\.pageBackPreview, preview)
            .allowsHitTesting(preview == nil)
            .background(PageBackScroll(step: enabled && settling == nil ? step : nil, onSwipe: handle))
            .onPreferenceChange(PageTransitionInFlight.self) { transitioning = $0 }
            .onChange(of: step) { reset() }
            .onChange(of: enabled) { if !enabled { reset() } }
            .onChange(of: reduceMotion) { reset() }
            .onDisappear { reset() }
    }

    private func handle(_ action: ViewerSwipeTracker.Action, width: CGFloat) {
        guard let step = navigation.backStep, settling == nil, width > 0 else { return }
        switch action {
        case .drag(let offset):
            guard !reduceMotion else { return }
            preview = PageBackPreview(step: step, width: width, progress: min(1, offset.width / width))
        case .navigate(-1, let velocity):
            if reduceMotion { navigation.goBack() }
            else { finish(at: 1, velocity: velocity) }
        case .cancel(let velocity): finish(at: 0, velocity: velocity)
        default: break
        }
    }

    private func finish(at end: CGFloat, velocity: CGFloat) {
        guard let current = preview, current.step == navigation.backStep else { reset(); return }
        let token = UUID()
        settling = token
        let spring = ViewerPageSpring(distance: (end - current.progress) * current.width, velocity: velocity)
        withAnimation(spring.animation, completionCriteria: .logicallyComplete) {
            preview?.progress = end
        } completion: {
            guard settling == token else { return }
            guard end == 1, current.step == navigation.backStep else { reset(); return }
            // Leave the preview mounted until the destination observes the pop, avoiding a second transition.
            navigation.goBack()
        }
    }

    private func reset() {
        settling = nil
        preview = nil
    }
}

struct PageTransitionInFlight: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = nextValue() || value }
}

struct PageBackScroll: NSViewRepresentable {
    let step: PageNavigation.BackStep?
    let onSwipe: (ViewerSwipeTracker.Action, CGFloat) -> Void

    func makeNSView(context: Context) -> Monitor { Monitor() }
    func updateNSView(_ view: Monitor, context: Context) {
        view.onSwipe = onSwipe
        view.step = step
    }
    static func dismantleNSView(_ view: Monitor, coordinator: ()) { view.stop() }

    final class Monitor: NSView {
        var step: PageNavigation.BackStep? {
            didSet { if step != oldValue { tracker = ViewerSwipeTracker() } }
        }
        var onSwipe: ((ViewerSwipeTracker.Action, CGFloat) -> Void)?
        private var tracker = ViewerSwipeTracker()
        private var absorbingMomentum = false
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(cancel),
                                                   name: NSWindow.didResignKeyNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(cancel),
                                                   name: NSWindow.didResizeNotification, object: window)
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                return self.handle(event, in: window) ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            NotificationCenter.default.removeObserver(self)
            tracker = ViewerSwipeTracker()
            absorbingMomentum = false
        }

        @objc private func cancel() {
            if tracker.claimed { onSwipe?(.cancel(velocity: 0), bounds.width) }
            tracker = ViewerSwipeTracker()
        }

        private func handle(_ event: NSEvent, in window: NSWindow) -> Bool {
            guard event.hasPreciseScrollingDeltas else { return false }
            if !event.momentumPhase.isEmpty {
                guard absorbingMomentum else { return false }
                if !event.momentumPhase.intersection([.ended, .cancelled]).isEmpty { absorbingMomentum = false }
                return true
            }
            guard !event.phase.isEmpty else { return false }
            if event.phase.contains(.began) {
                absorbingMomentum = false
                cancel()
                guard step != nil, NSApp.isActive, window.isKeyWindow, window.attachedSheet == nil,
                      NSEvent.isSwipeTrackingFromScrollEventsEnabled,
                      visibleRect.contains(convert(event.locationInWindow, from: nil)),
                      !Self.keepsScroll(at: event.locationInWindow, in: window) else { return false }
            }
            guard step != nil, let action = tracker.handle(phase: event.phase,
                delta: CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY),
                time: event.timestamp, viewport: bounds.size, pageSwipeEnabled: true, infoOpen: false, backOnly: true)
            else { return false }
            absorbingMomentum = event.phase.contains(.ended)
            onSwipe?(action, bounds.width)
            return true
        }

        // Decide ownership once. Even a row scrolled all the way to its first card keeps its swipe.
        static func keepsScroll(at point: CGPoint, in window: NSWindow) -> Bool {
            guard let root = window.contentView else { return true }
            // hitTest takes a point in the superview. The hosting view itself can be flipped.
            var hit = root.hitTest(root.superview?.convert(point, from: nil) ?? point)
            while let view = hit {
                if view is NSControl || view is NSTextView { return true }
                if let scroll = view as? NSScrollView,
                   scroll.hasHorizontalScroller || (scroll.documentView?.frame.width ?? 0) > scroll.contentSize.width + 1 {
                    return true
                }
                hit = view.superview
            }
            return false
        }
    }
}
