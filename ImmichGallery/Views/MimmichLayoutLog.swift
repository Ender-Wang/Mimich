import OSLog
import SwiftUI

enum MimmichLayoutLog {
    #if DEBUG
    private static let logger = Logger(subsystem: "dev.igol.Mimmich", category: "Layout")
    #endif

    static func event(_ description: String) {
        #if DEBUG
        logger.notice("\(description, privacy: .public)")
        #endif
    }
}

extension View {
    func traceMimmichFrame(_ name: String) -> some View {
        #if DEBUG
        modifier(MimmichFrameTrace(name: name))
        #else
        self
        #endif
    }
}

#if DEBUG
private struct MimmichFrameTrace: ViewModifier {
    let name: String
    @State private var measured = CGRect.zero

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global).integral } action: { measured = $0 }
            .task(id: measured) {
                guard !measured.isEmpty else { return }
                let frame = measured
                do { try await Task.sleep(for: .milliseconds(150)) }
                catch { return }
                MimmichLayoutLog.event("frame \(name) x=\(Int(frame.minX)) y=\(Int(frame.minY)) width=\(Int(frame.width)) height=\(Int(frame.height))")
            }
    }
}
#endif
