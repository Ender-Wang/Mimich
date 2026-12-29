import SwiftUI
import UniformTypeIdentifiers

/// Keep the current file in view while the waiting list and history scroll.
struct TransferActivity<FileRow: View>: View {
    let channel: ActivityTab
    let status: LocalizedStringKey
    let paused: Bool
    let waiting: Int
    let bytes: Int64
    let total: Int64
    let togglePause: () -> Void
    let cancelAll: () -> Void
    @ViewBuilder let file: () -> FileRow
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let color = channel.color(in: scheme)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(status).font(.headline)
                Spacer()
                Button(paused ? "Resume" : "Pause", action: togglePause)
                    .help(channel == .uploads ? "Pause after the current file." : "Resume restarts the current file.")
                if waiting > 0 { Button("Cancel All", action: cancelAll) }
            }
            .controlSize(.small)
            file()
            if paused && channel == .downloads {
                Text("Resuming starts this file again.").font(.caption).foregroundStyle(.secondary)
            } else if total > 0 {
                let fraction = min(1, Double(bytes) / Double(total))
                GeometryReader { bounds in
                    Capsule().fill(.quaternary)
                        .overlay(alignment: .leading) {
                            Capsule().fill(color)
                                .frame(width: bounds.size.width * fraction)
                                .animation(reduceMotion ? nil : .linear(duration: 0.1), value: fraction)
                        }
                }
                .frame(height: 7)
                .accessibilityRepresentation { ProgressView(value: fraction) }
                HStack {
                    Text("\(bytes, format: .byteCount(style: .decimal)) of \(total, format: .byteCount(style: .decimal))")
                    Spacer()
                    Text(fraction, format: .percent.precision(.fractionLength(0)))
                }
                .font(.callout).monospacedDigit()
            } else if !paused {
                ProgressView().progressViewStyle(.linear).tint(color)
                if bytes > 0 { Text(bytes, format: .byteCount(style: .decimal)).monospacedDigit() }
            }
            if waiting > 0 {
                Text("\(waiting) waiting").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct TransferFileIcon: View {
    let name: String
    let failed: Bool
    let cancelled: Bool

    private var symbol: String {
        if failed { return "exclamationmark.triangle" }
        if cancelled { return "xmark.circle" }
        let ext = (name as NSString).pathExtension
        if ext.lowercased() == "pvt" { return "livephoto" }
        guard let type = UTType(filenameExtension: ext) else { return "doc" }
        if type.conforms(to: .movie) { return "film" }
        return type.conforms(to: .image) ? "photo" : "doc"
    }

    var body: some View {
        Image(systemName: symbol)
            .font(.title3).frame(width: 24)
            .foregroundStyle(failed ? Color.red : .secondary)
            .accessibilityHidden(true)
    }
}
