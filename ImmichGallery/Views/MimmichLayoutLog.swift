import OSLog
import SwiftUI

enum MimmichLayoutLog {
    #if DEBUG
    private static let logger = Logger(subsystem: "dev.igol.Mimmich", category: "Layout")
    // Keep geometry observers and per-frame logs out of ordinary scroll and animation runs.
    static let tracesFrames = ProcessInfo.processInfo.environment["MIMMICH_TRACE_LAYOUT"] == "1"
    #endif

    static func event(_ description: String) {
        #if DEBUG
        logger.notice("\(description, privacy: .public)")
        #endif
    }
}

extension View {
    @ViewBuilder
    func traceMimmichFrame(_ name: String?, immediately: Bool = false) -> some View {
        #if DEBUG
        if MimmichLayoutLog.tracesFrames, let name {
            modifier(MimmichFrameTrace(name: name, immediately: immediately))
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#if DEBUG
private struct MimmichFrameTrace: ViewModifier {
    let name: String
    let immediately: Bool
    @State private var measured = CGRect.zero

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global).integral } action: { frame in
                if immediately { record(frame) }
                else { measured = frame }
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
        MimmichLayoutLog.event("frame \(name) x=\(Int(frame.minX)) y=\(Int(frame.minY)) width=\(Int(frame.width)) height=\(Int(frame.height))")
    }
}
#endif
