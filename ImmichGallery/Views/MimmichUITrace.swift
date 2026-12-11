import AppKit

@MainActor
enum MimmichUITrace {
    #if DEBUG
    static let isEnabled = ProcessInfo.processInfo.environment["MIMMICH_TRACE_UI"].map { $0 == "1" }
        ?? UserDefaults.standard.bool(forKey: "MimmichTraceUI")
    #else
    static let isEnabled = false
    #endif

    static func install() {
        #if DEBUG
        if isEnabled { MimmichUITraceMonitor.shared.install() }
        #endif
    }

    static func uninstall() {
        #if DEBUG
        if isEnabled { MimmichUITraceMonitor.shared.uninstall() }
        #endif
    }

    static func action(_ element: MimmichUIElement, _ action: StaticString = "activate") {
        #if DEBUG
        if isEnabled { MimmichUITraceMonitor.shared.semantic("action element=\(element.rawValue) action=\(action)") }
        #endif
    }

    static func state(_ element: MimmichUIElement, _ state: StaticString, _ value: Bool) {
        #if DEBUG
        if isEnabled { MimmichUITraceMonitor.shared.semantic("state element=\(element.rawValue) \(state)=\(value)") }
        #endif
    }

    static func changed(_ reason: StaticString) {
        #if DEBUG
        if isEnabled { MimmichUITraceMonitor.shared.semantic("changed reason=\(reason)") }
        #endif
    }
}

#if DEBUG
import OSLog

@MainActor
private final class MimmichUITraceMonitor: NSObject {
    static let shared = MimmichUITraceMonitor()
    private let logger = Logger(subsystem: "dev.igol.Mimmich", category: "UITrace")
    private let clock = ContinuousClock()
    // Wait past a typical 360 ms page push before reading the accessibility tree.
    private let quietPeriod: Duration = .milliseconds(420)
    private var localMonitor: Any?
    private var quietTask: Task<Void, Never>?
    private var lastActivity: ContinuousClock.Instant?
    private weak var pendingWindow: NSWindow?
    private var snapshots: [Int: [String: MimmichUIAccessibility.Element]] = [:]
    private var scroll: ScrollBurst?
    private var dragging = false
    private var pointer: (window: Int, point: CGPoint)?
    private var hover: (window: Int, target: MimmichUIAccessibility.Element?)?
    private var menuTracking = false

    private struct ScrollBurst {
        let window: Int
        var count = 0
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        var momentum = false
    }

    func install() {
        guard localMonitor == nil else { return }
        let events: NSEvent.EventTypeMask = [
            .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .mouseMoved, .scrollWheel, .magnify, .swipe, .keyDown
        ]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { event in
            MainActor.assumeIsolated { self.observe(event) }
            return event
        }
        let notifications = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResizeNotification, NSWindow.didMoveNotification,
                     NSWindow.didEndSheetNotification, NSWindow.willBeginSheetNotification] {
            notifications.addObserver(self, selector: #selector(windowChanged), name: name, object: nil)
        }
        notifications.addObserver(self, selector: #selector(windowClosed), name: NSWindow.willCloseNotification, object: nil)
        for name in [NSMenu.didBeginTrackingNotification, NSMenu.didEndTrackingNotification, NSMenu.didSendActionNotification] {
            notifications.addObserver(self, selector: #selector(menuChanged), name: name, object: nil)
        }
        record("trace started")
        requestIdle(in: NSApp.keyWindow)
    }

    func uninstall() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        localMonitor = nil
        NotificationCenter.default.removeObserver(self)
        quietTask?.cancel()
        quietTask = nil
    }

    func semantic(_ message: String) {
        record(message)
        requestIdle(in: NSApp.keyWindow)
    }

    private func observe(_ event: NSEvent) {
        guard let window = event.window else { return }
        let number = window.windowNumber
        let point = event.locationInWindow
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            finishScroll()
            dragging = false
            let button = event.type == .leftMouseDown ? "primary" : event.type == .rightMouseDown ? "secondary" : "other"
            record("pointer.down window=\(number) button=\(button) clicks=\(event.clickCount) \(target(at: point, in: window))")
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            record("\(dragging ? "drag.ended" : "pointer.up") window=\(number) \(target(at: point, in: window))")
            dragging = false
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            if !dragging {
                record("drag.began window=\(number) \(target(at: point, in: window))")
                dragging = true
            }
        case .mouseMoved:
            pointer = (number, point)
        case .scrollWheel:
            if scroll?.window != number || event.phase.contains(.began) { finishScroll() }
            if scroll == nil {
                scroll = ScrollBurst(window: number)
                record("scroll.began window=\(number) \(target(at: point, in: window))")
            }
            scroll?.count += 1
            scroll?.dx += event.scrollingDeltaX
            scroll?.dy += event.scrollingDeltaY
            if !event.momentumPhase.isEmpty { scroll?.momentum = true }
        case .magnify, .swipe:
            if event.phase.contains(.began) || event.phase.contains(.ended) || event.phase.contains(.cancelled) || event.phase.isEmpty {
                record("gesture window=\(number) kind=\(event.type == .magnify ? "magnify" : "swipe") phase=\(event.phase.rawValue) \(target(at: point, in: window))")
            }
        case .keyDown:
            // Text input and raw key codes stay outside the trace.
            guard !event.isARepeat, let key = Self.navigationKey(event.keyCode) else { return }
            record("keyboard window=\(number) key=\(key)")
        default:
            return
        }
        requestIdle(in: window)
    }

    private static func navigationKey(_ keyCode: UInt16) -> String? {
        switch keyCode {
        case 36, 76: "return"
        case 48: "tab"
        case 53: "escape"
        case 115: "home"
        case 116: "pageUp"
        case 119: "end"
        case 121: "pageDown"
        case 123: "left"
        case 124: "right"
        case 125: "down"
        case 126: "up"
        default: nil
        }
    }

    private func target(at point: CGPoint, in window: NSWindow) -> String {
        let x = MimmichUIAccessibility.number(point.x)
        let y = MimmichUIAccessibility.number(window.frame.height - point.y)
        let element = MimmichUIAccessibility.target(at: point, in: window)
        return "pointerX=\(x) pointerY=\(y) \(element?.fields ?? "role=unidentified")"
    }

    private func finishScroll() {
        guard let scroll else { return }
        record("scroll.ended window=\(scroll.window) events=\(scroll.count) dx=\(MimmichUIAccessibility.number(scroll.dx)) dy=\(MimmichUIAccessibility.number(scroll.dy)) momentum=\(scroll.momentum)")
        self.scroll = nil
    }

    private func requestIdle(in window: NSWindow?) {
        guard let window else { return }
        pendingWindow = window
        lastActivity = clock.now
        guard quietTask == nil else { return }
        quietTask = Task { [weak self] in await self?.waitForIdle() }
    }

    private func waitForIdle() async {
        defer { quietTask = nil }
        while let activity = lastActivity {
            do { try await clock.sleep(until: activity.advanced(by: quietPeriod)) }
            catch { return }
            if activity == lastActivity { break }
        }
        guard !menuTracking, !dragging, let window = pendingWindow, window.isVisible, !window.isMiniaturized else { return }
        finishScroll()
        let number = window.windowNumber
        if let pointer, pointer.window == number {
            let target = MimmichUIAccessibility.target(at: pointer.point, in: window)
            if hover?.window != number || hover?.target != target {
                record("hover.settled window=\(number) \(target?.fields ?? "role=unidentified")")
                hover = (number, target)
            }
        }
        pointer = nil
        let snapshot = MimmichUIAccessibility.snapshot(in: window)
        let previous = snapshots[number] ?? [:]
        let removed = previous.keys.filter { snapshot.elements[$0] == nil }
        let changed = snapshot.elements.keys.filter { snapshot.elements[$0] != previous[$0] }
        record("idle window=\(number) elements=\(snapshot.elements.count) changed=\(changed.count) removed=\(removed.count) limited=\(snapshot.limited)")
        for key in removed.sorted() { record("idle.element window=\(number) node=\(key) present=false") }
        for key in changed.sorted() {
            if let element = snapshot.elements[key] { record("idle.element window=\(number) node=\(key) \(element.fields)") }
        }
        snapshots[number] = snapshot.elements
    }

    @objc private func windowChanged(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window.isKeyWindow else { return }
        if notification.name == NSWindow.didBecomeKeyNotification {
            finishScroll()
            record("window.focused window=\(window.windowNumber)")
        } else if notification.name == NSWindow.willBeginSheetNotification || notification.name == NSWindow.didEndSheetNotification {
            record("window.sheet window=\(window.windowNumber) presented=\(notification.name == NSWindow.willBeginSheetNotification)")
        }
        requestIdle(in: window)
    }

    @objc private func windowClosed(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        snapshots.removeValue(forKey: window.windowNumber)
        if pendingWindow === window { pendingWindow = nil }
    }

    @objc private func menuChanged(_ notification: Notification) {
        if notification.name == NSMenu.didBeginTrackingNotification { menuTracking = true; record("menu.opened") }
        else if notification.name == NSMenu.didEndTrackingNotification { menuTracking = false; record("menu.closed") }
        else { record("menu.action") }
        requestIdle(in: NSApp.keyWindow)
    }

    private func record(_ message: String) {
        logger.notice("\(message, privacy: .public)")
    }
}
#endif
