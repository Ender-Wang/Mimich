import AppKit
import SwiftUI

struct DownloadProgressView: View {
    let services: AccountServices

    var body: some View {
        let queue = services.downloads
        let active = queue.items.filter { $0.state == .running || queue.pausedProgress[$0.id] != nil }
        let waiting = queue.items.filter { $0.state == .waiting && queue.pausedProgress[$0.id] == nil }
        let history = queue.items.reversed().filter { !$0.pending }.sorted {
            ($0.finishedAt ?? .distantPast) > ($1.finishedAt ?? .distantPast)
        }
        VStack(alignment: .leading, spacing: 10) {
            if queue.historyError {
                Text("Download history unavailable.").foregroundStyle(.orange)
            }
            if queue.items.isEmpty {
                ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle",
                                       description: Text("Select photos or videos, then choose File → Download with Options…"))
                    .frame(minHeight: 116)
            } else {
                TransferActivity(active: active, waiting: waiting,
                                 history: history, status: status(active), channel: .downloads,
                                 paused: queue.paused, togglePause: queue.togglePause,
                                 clearQueue: { queue.cancel(waitingOnly: true) },
                                 cancelAll: { queue.cancel() }, removeHistory: queue.removeHistory) { item, active in
                    DownloadRow(services: services, item: item, active: active)
                } historyActions: {
                    if queue.failed > 0 {
                        Button("Retry Failed") { queue.retry() }
                    }
                    Button("Clear History") { queue.clear() }
                        .buttonStyle(.borderless).disabled(queue.pending > 0)
                        .help("Remove finished entries. Saved files stay in Finder.")
                }
            }
        }
    }

    private func status(_ active: [DownloadQueue.Item]) -> LocalizedStringKey {
        if services.downloads.paused { return "Paused" }
        if active.allSatisfy({ $0.received == 0 }) { return "Preparing…" }
        if active.allSatisfy({ $0.total > 0 && $0.received >= $0.total }) { return "Finishing…" }
        return "Downloading"
    }
}

private struct DownloadRow: View {
    let services: AccountServices
    let item: DownloadQueue.Item
    let active: Bool
    @State private var indexedName: String?

    private var queue: DownloadQueue { services.downloads }
    private var quality: String {
        item.archive?.detail ?? item.request?.quality.name.capitalized ?? ""
    }
    private var progress: TransferProgress? {
        guard active else { return nil }
        if let frozen = queue.pausedProgress[item.id] {
            return TransferProgress(channel: .downloads, bytes: frozen.received, total: frozen.total,
                                    quality: quality, downloadRate: frozen.rate, paused: true)
        }
        return TransferProgress(channel: .downloads, bytes: item.received, total: item.total,
                                quality: quality, downloadRate: queue.rates[item.id] ?? TransferRate())
    }

    var body: some View {
        TransferRow(name: indexedName ?? item.name, progress: progress, finishedAt: item.finishedAt, error: item.error,
                    pipeline: services.pipeline, assetID: item.request?.asset,
                    retryTitle: item.canResume == true ? "Resume" : item.restartRequired == true ? "Restart" : "Retry",
                    retry: item.state == .failed || item.state == .cancelled ? { queue.retry(item.id) } : nil) {
            HStack(spacing: 4) {
                switch item.state {
                case .saved:
                    Text("Saved").help(item.cached ? "Saved from Media Cache" : "Saved from Immich")
                    Text("·")
                case .failed: Text("Failed").foregroundStyle(.red); Text("·")
                case .cancelled: Text("Cancelled"); Text("·")
                case .waiting, .running: EmptyView()
                }
                Text(quality)
                if item.state == .saved {
                    Text("·")
                    Text(item.total, format: .byteCount(style: .decimal))
                } else if item.canResume == true {
                    Text("·")
                    Text("\(item.received, format: .byteCount(style: .decimal)) of \(item.total, format: .byteCount(style: .decimal))")
                        .monospacedDigit()
                } else if item.pending {
                    Text("·")
                    Text((item.folder as NSString).lastPathComponent).truncationMode(.middle).layoutPriority(-1)
                }
            }
            .lineLimit(1)
        } actions: {
            if item.pending {
                Button("Cancel", systemImage: "xmark.circle") { queue.cancel(item.id) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("Cancel Download")
            } else if item.state == .saved {
                Button("Show in Finder", systemImage: "magnifyingglass") { queue.reveal(item) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("Show in Finder")
            } else {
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
        .help(item.folder)
        .task(id: item.state) {
            guard !active, item.state == .waiting, let request = item.request else { indexedName = nil; return }
            indexedName = await services.libraryIndex?.read(IndexedDetail.self, .detail, key: request.asset)?.name
        }
    }
}
