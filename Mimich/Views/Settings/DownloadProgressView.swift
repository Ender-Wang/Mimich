import AppKit
import SwiftUI

struct DownloadProgressView: View {
    let queue: DownloadQueue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pending = queue.items.filter(\.pending)
        let history = queue.items.reversed().filter { !$0.pending }
        VStack(alignment: .leading, spacing: 10) {
            if queue.historyError {
                Text("Download history unavailable.").foregroundStyle(.orange)
            }
            if queue.items.isEmpty {
                ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle",
                                       description: Text("Select photos or videos, then choose File → Download with Options…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if let current = pending.first {
                    TransferActivity(channel: .downloads, status: status(current), paused: queue.paused,
                                     waiting: pending.count - 1, bytes: current.received, total: current.total,
                                     togglePause: queue.togglePause, cancelAll: { queue.cancel() }) {
                        row(current, active: true)
                    }
                    .id(current.id).transition(.opacity)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(pending.dropFirst()) { row($0) }
                        if !history.isEmpty {
                            HStack {
                                Text("History").font(.headline)
                                Spacer()
                                if queue.failed > 0 {
                                    Button("Retry Failed") { queue.retry() }
                                }
                                Button("Clear History") { queue.clear() }
                                    .disabled(!pending.isEmpty)
                                    .help("Remove finished entries. Saved files stay in Finder.")
                            }
                            .controlSize(.small)
                            .padding(.vertical, 6)
                            ForEach(history) { row($0) }
                        }
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: pending.first?.id)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: history.isEmpty)
    }

    private func status(_ item: DownloadQueue.Item) -> LocalizedStringKey {
        if queue.paused { return "Paused" }
        if item.total > 0 && item.received >= item.total { return "Finishing…" }
        return item.received == 0 ? "Preparing…" : "Downloading"
    }

    private func row(_ item: DownloadQueue.Item, active: Bool = false) -> some View {
        HStack(spacing: 10) {
            TransferFileIcon(name: item.name, failed: item.state == .failed, cancelled: item.state == .cancelled)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(item.name)
                HStack(spacing: 5) {
                    switch item.state {
                    case .saved:
                        Text("Saved").help(item.cached ? "Saved from Media Cache" : "Saved from Immich")
                        Text("·")
                        Text(item.total, format: .byteCount(style: .decimal))
                        Text("·")
                    case .failed: Text("Failed").foregroundStyle(.red); Text("·")
                    case .cancelled: Text("Cancelled"); Text("·")
                    case .waiting, .running:
                        if !active { Text("Waiting"); Text("·") }
                    }
                    Text(item.request.quality.name.capitalized)
                    Text("·")
                    Text((item.folder as NSString).lastPathComponent)
                        .truncationMode(.middle).help(item.folder).layoutPriority(-1)
                }
                .lineLimit(1).font(.caption).foregroundStyle(.secondary)
                if let error = item.error {
                    Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if item.pending {
                Button("Cancel", systemImage: "xmark.circle") { queue.cancel(item.id) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("Cancel Download")
            } else if item.state == .saved {
                Button("Show in Finder", systemImage: "magnifyingglass") { queue.reveal(item) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("Show in Finder")
            } else {
                Button("Retry") { queue.retry(item.id) }
                    .controlSize(.small).help("Download the file again from the start.")
                Button("Choose Folder…", systemImage: "folder") {
                    let panel = NSOpenPanel()
                    panel.prompt = String(localized: "Retry")
                    if let folder = DownloadFolder.choose(in: panel, startingAt: nil) {
                        queue.retry(item.id, in: folder)
                    }
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help("Choose Folder…")
            }
        }
        .padding(.vertical, active ? 0 : 7)
    }
}
