import AppKit
import SwiftUI

/// One monitor for the window handles both Back and root-level tab switching.
struct PageSwipeNavigation: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    let resolveTargets: (LayoutDirection) -> PageSwipeTargets
    let goBack: () -> Void
    let viewerPresented: Bool
    let chooseTab: (MimichTab) -> Void
    @State private var preview: PageSwipePreview?
    @State private var settling: UUID?
    @State private var transitioning = false

    init(navigation: PageNavigation, viewerPresented: Bool, chooseTab: @escaping (MimichTab) -> Void) {
        self.init(resolveTargets: navigation.swipeTargets(in:), goBack: navigation.goBack,
                  viewerPresented: viewerPresented, chooseTab: chooseTab)
    }

    init(resolveTargets: @escaping (LayoutDirection) -> PageSwipeTargets, goBack: @escaping () -> Void,
         viewerPresented: Bool, chooseTab: @escaping (MimichTab) -> Void) {
        self.resolveTargets = resolveTargets
        self.goBack = goBack
        self.viewerPresented = viewerPresented
        self.chooseTab = chooseTab
    }

    private var targets: PageSwipeTargets { resolveTargets(layoutDirection) }

    func body(content: Content) -> some View {
        let enabled = !viewerPresented && !transitioning
        content
            .environment(\.pageSwipePreview, preview)
            .environment(\.mimichHoverSuppressed, preview != nil || transitioning)
            .allowsHitTesting(preview == nil)
            .background(PageSwipeScroll(targets: enabled && settling == nil ? targets : nil, onSwipe: handle))
            .onPreferenceChange(PageTransitionInFlight.self) { transitioning = $0 }
            .onChange(of: targets) { reset() }
            .onChange(of: enabled) { if !enabled { reset() } }
            .onChange(of: reduceMotion) { reset() }
            .onDisappear { reset() }
    }

    private func handle(_ action: ViewerSwipeTracker.Action, width: CGFloat) {
        guard settling == nil, width > 0 else { return }
        switch action {
        case .drag(let offset):
            guard !reduceMotion else { return }
            let left = preview.map { $0.travel > 0 } ?? (offset.width < 0)
            guard let target = left ? targets.left : targets.right else { return }
            preview = PageSwipePreview(target: target, travel: left ? width : -width, progress: min(1, abs(offset.width) / width))
        case .navigate(let delta, let velocity):
            if reduceMotion { navigate(delta > 0 ? targets.left : targets.right) }
            else { finish(at: 1, velocity: velocity) }
        case .cancel(let velocity): finish(at: 0, velocity: velocity)
        default: break
        }
    }

    private func finish(at end: CGFloat, velocity: CGFloat) {
        guard let current = preview else { return }
        let token = UUID()
        settling = token
        let spring = ViewerPageSpring(distance: (current.progress - end) * current.travel, velocity: velocity)
        withAnimation(spring.animation, completionCriteria: .logicallyComplete) {
            preview?.progress = end
        } completion: {
            guard settling == token else { return }
            guard end == 1, current.target == (current.travel > 0 ? targets.left : targets.right) else { reset(); return }
            // Leave the preview mounted until the destination observes the change, avoiding a second transition.
            navigate(current.target)
        }
    }

    private func navigate(_ target: PageSwipeTarget?) {
        switch target {
        case .back: goBack()
        case .tab(let tab, _): chooseTab(tab)
        case nil: break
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

protocol PageSwipeOwner: AnyObject {}

private struct PageSwipeScroll: NSViewRepresentable {
    let targets: PageSwipeTargets?
    let onSwipe: (ViewerSwipeTracker.Action, CGFloat) -> Void

    func makeNSView(context: Context) -> Monitor { Monitor() }
    func updateNSView(_ view: Monitor, context: Context) {
        view.onSwipe = onSwipe
        view.targets = targets
    }
    static func dismantleNSView(_ view: Monitor, coordinator: ()) { view.stop() }

    final class Monitor: NSView {
        var targets: PageSwipeTargets? {
            didSet { if targets != oldValue { tracker = ViewerSwipeTracker() } }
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
                guard targets != nil, NSApp.isActive, window.isKeyWindow, window.attachedSheet == nil,
                      NSEvent.isSwipeTrackingFromScrollEventsEnabled,
                      visibleRect.contains(convert(event.locationInWindow, from: nil)),
                      !Self.keepsScroll(at: event.locationInWindow, in: window) else { return false }
            }
            guard let targets, let action = tracker.handle(phase: event.phase,
                delta: CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY),
                time: event.timestamp, viewport: bounds.size, pageSwipeEnabled: true, infoOpen: false,
                pages: .init(right: targets.right != nil, left: targets.left != nil))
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
                if view is NSControl || view is NSTextView || view is PageSwipeOwner { return true }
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
