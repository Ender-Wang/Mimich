import SwiftUI
import UniformTypeIdentifiers

struct UploadCommands: Commands {
    let app: AppModel
    @FocusedValue(\.librarySession) private var session
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        CommandGroup(before: .importExport) {
            Button("Import…") {
                MimichUITrace.action(.importAction, "chooseFiles")
                session?.upload.chooseFiles()
            }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(session == nil)
            Button("Import Progress…") { openWindow(id: "import-progress") }
                .disabled(session == nil)
        }
    }
}

struct UploadProgressView: View {
    let queue: UploadQueue
    let albums: [Album]
    var embedded = false
    @State private var destination: String?

    var body: some View {
        if embedded {
            transfers
        } else {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Picker("Destination", selection: $destination) {
                        Text("Photos").tag(nil as String?)
                        ForEach(albums) { album in Text(album.albumName).tag(Optional(album.id)) }
                    }
                    .lineLimit(1).truncationMode(.middle)
                    Button("Choose Files…") {
                        MimichUITrace.action(.importAction, "chooseFiles")
                        queue.chooseFiles(albumID: destination)
                    }
                    .fixedSize().traceMimichElement(.importAction)
                }
                .disabled(queue.discovering)
                ScrollView { transfers }
            }
            .padding(16)
            .frame(minWidth: 380, idealWidth: 420, minHeight: 220, idealHeight: 380,
                   maxHeight: .infinity, alignment: .topLeading)
            .onChange(of: albums.map(\.id)) { _, ids in
                if let destination, !ids.contains(destination) { self.destination = nil }
            }
        }
    }

    private var transfers: some View {
        let active = queue.items.filter { !$0.finished && $0.state != .waiting }
        let waiting = queue.items.filter { $0.state == .waiting }
        let history = queue.items.filter(\.finished).sorted { ($0.finishedAt ?? .distantPast) > ($1.finishedAt ?? .distantPast) }
        return VStack(alignment: .leading, spacing: 10) {
            if queue.discovering {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Scanning files…")
                    Spacer()
                    Button("Cancel All") { queue.cancelAll() }.controlSize(.small)
                }
            }
            if let error = queue.lastError { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if queue.unreadableCount > 0 { Text("\(queue.unreadableCount) items could not be read").foregroundStyle(.orange) }
            if queue.unsupportedCount > 0 { Text("\(queue.unsupportedCount) unsupported files ignored").foregroundStyle(.secondary) }
            if queue.items.isEmpty {
                if !queue.discovering && queue.lastError == nil && queue.unreadableCount + queue.unsupportedCount == 0 {
                    ContentUnavailableView("No Uploads", systemImage: "arrow.up.circle",
                                           description: Text("Choose files or drop photos, videos, or folders onto the window."))
                        .frame(minHeight: 116)
                } else if !queue.isRunning {
                    Button("Clear") { queue.clear() }
                }
            } else {
                TransferActivity(active: active, waiting: waiting, history: history,
                                 status: status(active), channel: .uploads,
                                 paused: queue.paused, togglePause: queue.togglePause,
                                 clearQueue: queue.cancelWaiting, cancelAll: queue.cancelAll,
                                 removeHistory: queue.removeHistory) { item, active in
                    row(item, active: active)
                } historyActions: {
                    if queue.failed + queue.cancelled > 0 {
                        Button("Retry All") { queue.retryFailed() }.help("Retry failed and cancelled uploads.")
                    }
                    Button("Clear History") { queue.clear() }.buttonStyle(.borderless).disabled(queue.isRunning)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func status(_ active: [UploadQueue.Item]) -> LocalizedStringKey {
        guard !active.isEmpty else { return "Paused" }
        if queue.paused { return "Pausing…" }
        if active.allSatisfy({ $0.state == .adding }) { return "Adding to Album…" }
        if active.allSatisfy({ $0.state == .preparing }) { return "Preparing…" }
        if active.allSatisfy({ $0.total > 0 && $0.sent >= $0.total }) { return "Finishing…" }
        return "Uploading"
    }

    private func row(_ item: UploadQueue.Item, active: Bool) -> some View {
        let album = item.albumID.flatMap { id in albums.first { $0.id == id }?.albumName }
        let destination = album ?? (item.albumID == nil ? String(localized: "Photos") : String(localized: "Album"))
        let progress = active ? TransferProgress(channel: .uploads, bytes: item.sent, total: item.total,
                                                 destination: destination) : nil
        return TransferRow(name: item.url.lastPathComponent, progress: progress, finishedAt: item.finishedAt,
                           error: item.error, localFile: item.url,
                           retry: item.state == .failed || item.state == .cancelled ? { queue.retryFailed(item.id) } : nil) {
            HStack(spacing: 4) {
                if item.finished {
                    Text(uploadStatus(item)).foregroundStyle(item.state == .failed ? Color.red : .secondary)
                    Text("·")
                }
                Text(destination).truncationMode(.middle).help(destination)
            }
            .lineLimit(1)
            if item.response?.isTrashed == true { Text("In Recently Deleted") }
            if let placement = item.placement {
                Text(placement == .added ? "Added to Album" : "Already in Album")
            } else if item.placementFailed {
                Text("Couldn’t Add to Album").foregroundStyle(.red)
            }
        } actions: {
            if !item.finished {
                Button("Cancel", systemImage: "xmark.circle") { queue.cancel(item.id) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("Cancel Upload")
            } else {
                Button("Show in Finder", systemImage: "magnifyingglass") {
                    NSWorkspace.shared.activateFileViewerSelecting([item.url])
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help("Show in Finder")
            }
        }
        .help(item.url.path)
    }

    private func uploadStatus(_ item: UploadQueue.Item) -> String {
        if let receipt = item.response {
            return receipt.status == "duplicate" ? String(localized: "Already in Immich") : String(localized: "Imported")
        }
        return item.state.title
    }
}

struct UploadDropModifier: ViewModifier {
    let queue: UploadQueue?
    var albumID: String?
    @State private var targeted = false
    func body(content: Content) -> some View {
        if let queue {
            content
                .onDrop(of: [UTType.fileURL], delegate: UploadFileDrop(queue: queue, albumID: albumID, targeted: $targeted))
                .overlay { if targeted { RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor, lineWidth: 3).allowsHitTesting(false) } }
                .animation(.easeOut(duration: 0.15), value: targeted)
        } else {
            content
        }
    }

    static func enqueue(_ providers: [NSItemProvider], queue: UploadQueue, albumID: String?) -> Bool {
        guard !providers.isEmpty, !UploadDropPolicy.isInternal(providers) else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            for provider in providers {
                let url: URL? = await withCheckedContinuation { continuation in
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
                }
                if let url, url.isFileURL { urls.append(url) }
            }
            if !urls.isEmpty { queue.enqueue(urls, albumID: albumID) }
            else { queue.lastError = String(localized: "The dropped files could not be read. Try Import… instead.") }
        }
        return !providers.isEmpty
    }
}

private struct UploadFileDrop: DropDelegate {
    let queue: UploadQueue
    let albumID: String?
    @Binding var targeted: Bool

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.fileURL]) && !UploadDropPolicy.isInternal(info.itemProviders(for: [.fileURL]))
    }

    func dropEntered(info: DropInfo) { targeted = validateDrop(info: info) }
    func dropExited(info: DropInfo) { targeted = false }

    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        guard validateDrop(info: info) else { return false }
        return UploadDropModifier.enqueue(info.itemProviders(for: [.fileURL]), queue: queue, albumID: albumID)
    }
}
