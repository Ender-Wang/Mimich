import AppKit
import OSLog
import SwiftUI

enum MimichLayoutLog {
    #if DEBUG
    private static let logger = Logger(subsystem: "io.github.ender-wang.Mimich", category: "Layout")
    // Keep geometry observers and per-frame logs out of ordinary scroll and animation runs.
    static let tracesFrames = ProcessInfo.processInfo.environment["MIMICH_TRACE_LAYOUT"] == "1"
    #endif

    static func event(_ description: @autoclosure () -> String) {
        #if DEBUG
        guard tracesFrames else { return }
        let message = description()
        logger.notice("\(message, privacy: .public)")
        #endif
    }
}

extension View {
    @ViewBuilder
    func traceMimichFrame(_ name: String?, immediately: Bool = false, duringPush: Bool = false) -> some View {
        #if DEBUG
        if MimichLayoutLog.tracesFrames, let name {
            modifier(MimichFrameTrace(name: name, immediately: immediately, duringPush: duringPush))
        } else {
            self
        }
        #else
        self
        #endif
    }
}

extension EnvironmentValues {
    @Entry var mimichPushLayoutTrace: MimichPushLayoutTrace?
}

@MainActor
final class MimichPushLayoutTrace {
    static func make() -> MimichPushLayoutTrace? {
        #if DEBUG
        if MimichLayoutLog.tracesFrames { return MimichPushLayoutTrace() }
        #endif
        return nil
    }

    private weak var window: NSWindow?
    private var sequence = 0
    private var started: ContinuousClock.Instant?
    private var sampling: Task<Void, Never>?
    private var previousToolbar = ""
    private var lastPinnedDateSample: [String: ContinuousClock.Instant] = [:]

    var capturesFrames: Bool { started != nil }

    func begin(from: String, to: String, width: CGFloat, window: NSWindow?) {
        sampling?.cancel()
        sequence += 1
        started = .now
        lastPinnedDateSample.removeAll(keepingCapacity: true)
        self.window = window
        record("begin from=\(from) to=\(to) width=\(width)")
        snapshotToolbar(force: true)
    }

    func motion(travel: CGFloat, endpoint: CGFloat) {
        record("motion travel=\(travel) endpoint=\(endpoint)")
        snapshotToolbar(force: true)
        sampleToolbar(ticks: 24)
    }

    func queued(route: String) {
        record("queued route=\(route)")
    }

    func settle(route: String, outcome: String) {
        guard started != nil else { return }
        record("settle route=\(route) outcome=\(outcome)")
        snapshotToolbar(force: true)
        // AppKit can apply its final toolbar layout after SwiftUI has ended the content animation.
        sampleToolbar(ticks: 5, finish: true)
    }

    func frame(_ name: String, route: String, bounds: CGRect) {
        if name == "timelineDate.pinned" {
            // Lazy grids also measure date chips far below the floating toolbar.
            let headerLimit = MimichChromeMetrics.titlebarHeight + MimichChromeMetrics.primaryRowHeight
                + MimichChromeMetrics.secondaryRowHeight + MimichChromeMetrics.dateRowInset
            guard (0...headerLimit).contains(bounds.midY) else { return }
            let now = ContinuousClock.now
            if let last = lastPinnedDateSample[route], now - last < .milliseconds(25) { return }
            lastPinnedDateSample[route] = now
        }
        record("geometry route=\(route) element=\(name) \(Self.describe(bounds))")
    }

    func removed(_ name: String, route: String) {
        record("removed route=\(route) element=\(name)")
    }

    private func record(_ message: String) {
        guard let started else { return }
        let time = (ContinuousClock.now - started).components
        let ms = time.seconds * 1000 + time.attoseconds / 1_000_000_000_000_000
        MimichLayoutLog.event("chromePush window=\(window?.windowNumber ?? 0) id=\(sequence) ms=\(ms) \(message)")
    }

    private func sampleToolbar(ticks: Int, finish: Bool = false) {
        sampling?.cancel()
        sampling = Task { [weak self] in
            for _ in 0..<ticks {
                do { try await Task.sleep(for: .milliseconds(25)) }
                catch { return }
                self?.snapshotToolbar()
            }
            if finish {
                self?.snapshotToolbar(force: true)
                self?.record("complete")
                self?.started = nil
            }
        }
    }

    private func snapshotToolbar(force: Bool = false) {
        guard let window else { return }
        let top = window.contentView.map { $0.convert($0.bounds, to: nil).maxY } ?? window.frame.height
        let names = ["pageLeading", "windowTabs", "pageActions"]
        let items = window.toolbar?.visibleItems ?? []
        let snapshot = names.map { name -> String in
            guard let view = items.first(where: { $0.itemIdentifier.rawValue == name })?.view else {
                return "\(name)=absent"
            }
            let bounds = view.convert(view.bounds, to: nil)
            let frame = CGRect(x: bounds.minX, y: top - bounds.maxY, width: bounds.width, height: bounds.height)
            var detail = "\(name){\(Self.describe(frame)) hidden=\(view.isHiddenOrHasHiddenAncestor)"
            if let layer = view.layer, let shown = layer.presentation() {
                let model = layer.convert(layer.bounds, to: nil)
                let presented = shown.convert(shown.bounds, to: nil)
                if model.integral != presented.integral {
                    detail += String(format: " layerDeltaX=%.0f layerDeltaY=%.0f shownWidth=%.0f shownHeight=%.0f",
                                     presented.minX - model.minX, presented.minY - model.minY,
                                     presented.width, presented.height)
                }
            }
            return detail + "}"
        }.joined(separator: " ")
        guard force || snapshot != previousToolbar else { return }
        previousToolbar = snapshot
        record("native \(snapshot)")
    }

    private static func describe(_ frame: CGRect) -> String {
        String(format: "x=%.0f y=%.0f w=%.0f h=%.0f", frame.minX, frame.minY, frame.width, frame.height)
    }
}

#if DEBUG
private struct MimichFrameTrace: ViewModifier {
    @Environment(\.mimichPushLayoutTrace) private var pushTrace
    @Environment(\.mimichBackdropRoute) private var route
    @Environment(PageNavigation.self) private var navigation: PageNavigation?
    let name: String
    let immediately: Bool
    let duringPush: Bool
    @State private var measured = CGRect.zero

    private var tab: String {
        (route ?? navigation?.item).map { String(describing: MimichTab(item: $0)) } ?? "window"
    }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global).integral } action: { frame in
                if duringPush, let pushTrace, pushTrace.capturesFrames, !frame.isEmpty {
                    pushTrace.frame(name, route: tab, bounds: frame)
                    return
                }
                if immediately { record(frame) }
                else { measured = frame }
            }
            .onDisappear {
                if duringPush { pushTrace?.removed(name, route: tab) }
            }
            .task(id: measured) {
                guard !measured.isEmpty else { return }
                let frame = measured
                do { try await Task.sleep(for: .milliseconds(150)) }
                catch { return }
                record(frame)
            }
    }

    private func record(_ frame: CGRect) {
        guard !frame.isEmpty else { return }
        MimichLayoutLog.event("frame \(name) x=\(Int(frame.minX)) y=\(Int(frame.minY)) width=\(Int(frame.width)) height=\(Int(frame.height)) route=\(tab)")
    }
}
#endif
