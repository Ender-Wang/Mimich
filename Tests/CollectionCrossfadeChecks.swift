import AppKit
import SwiftUI

@main @MainActor
struct CollectionCrossfadeChecks {
    @Observable final class Selection {
        var filter = 0
        var taps: [Int] = []
        @ObservationIgnored var activeFilters = Set<Int>()
    }

    private struct Collection: View {
        let selection: Selection

        var body: some View {
            let filter = selection.filter
            ZStack {
                Color.clear
                Color.blue.frame(width: 80, height: 80)
                    .onTapGesture { selection.taps.append(filter) }
                    .offset(x: CGFloat(filter - 1) * 100)
            }
            .onAppear { selection.activeFilters.insert(filter) }
            .onDisappear { selection.activeFilters.remove(filter) }
            .mimmichCollectionCrossfade(filter)
        }
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let selection = Selection()
        let rect = NSRect(x: -8000, y: 0, width: 300, height: 100)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        let host = NSHostingView(rootView: Collection(selection: selection))
        host.sizingOptions = []
        host.frame.size = rect.size
        window.contentView = host
        window.orderBack(nil)

        // Click all three columns. Only the current filter should respond,
        // even while the previous targets are still visible.
        func checkTargets(after delay: TimeInterval) {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: delay))
            selection.taps = []
            for x in [50, 150, 250] {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let click = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 50),
                                                  modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil,
                                                  eventNumber: 1, clickCount: 1, pressure: 1)!
                    window.sendEvent(click)
                }
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            precondition(selection.taps == [selection.filter], "Unexpected filter targets \(selection.taps)")
        }

        checkTargets(after: 0.2)
        selection.filter = 1
        checkTargets(after: 0.06)
        selection.filter = 2
        checkTargets(after: 0.06)
        selection.filter = 1
        checkTargets(after: 0.06)
        checkTargets(after: 0.3)
        // Departing grids must clean up their own covers, even on reversal.
        precondition(selection.activeFilters == [selection.filter])
        print("Collection crossfade checks passed.")
    }
}
