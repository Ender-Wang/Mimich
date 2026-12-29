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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pending = queue.items.filter { !$0.finished }
        let current = pending.first { $0.state != .waiting } ?? pending.first
        let history = queue.items.reversed().filter(\.finished)
        VStack(alignment: .leading, spacing: 10) {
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
                .fixedSize()
                .traceMimichElement(.importAction)
            }
            .disabled(queue.discovering)
            if queue.discovering {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Scanning files…")
                    Spacer()
                    Button("Cancel All") { queue.cancelAll() }.controlSize(.small)
                }
            }
            if let current {
                TransferActivity(channel: .uploads, status: status(current), paused: queue.paused,
                                 waiting: pending.count - 1, bytes: current.sent, total: current.total,
                                 togglePause: queue.togglePause, cancelAll: queue.cancelAll) {
                    row(current, active: true)
                }
                .id(current.id).transition(.opacity)
            }
            if queue.items.isEmpty && !queue.discovering && queue.lastError == nil &&
                queue.unreadableCount + queue.unsupportedCount == 0 {
                ContentUnavailableView("No Uploads", systemImage: "arrow.up.circle",
                                       description: Text("Choose files or drop photos, videos, or folders onto the window."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        notices
                        ForEach(pending.filter { $0.id != current?.id }) { row($0) }
                        if !history.isEmpty {
                            HStack {
                                Text("History").font(.headline)
                                Spacer()
                                if queue.failed + queue.cancelled > 0 {
                                    Button("Retry All") { queue.retryFailed() }
                                        .help("Retry failed and cancelled uploads.")
                                }
                                Button("Clear History") { queue.clear() }.disabled(queue.isRunning)
                            }
                            .controlSize(.small)
                            .padding(.vertical, 6)
                            ForEach(history) { row($0) }
                        } else if !queue.isRunning && queue.items.isEmpty {
                            Button("Clear") { queue.clear() }
                        }
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: current?.id)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: history.isEmpty)
        .padding(embedded ? 0 : 16)
        .frame(minWidth: embedded ? 0 : 380, idealWidth: embedded ? nil : 420,
               minHeight: embedded ? 0 : 220, idealHeight: embedded ? nil : 380,
               maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: albums.map(\.id)) { _, ids in
            if let destination, !ids.contains(destination) { self.destination = nil }
        }
    }

    @ViewBuilder private var notices: some View {
        if let error = queue.lastError { Text(error).foregroundStyle(.red).textSelection(.enabled) }
        if queue.unreadableCount > 0 { Text("\(queue.unreadableCount) items could not be read").foregroundStyle(.orange) }
        if queue.unsupportedCount > 0 { Text("\(queue.unsupportedCount) unsupported files ignored").foregroundStyle(.secondary) }
    }

    private func status(_ item: UploadQueue.Item) -> LocalizedStringKey {
        if queue.paused { return item.state == .waiting ? "Paused" : "Pausing…" }
        if item.state == .adding { return "Adding to Album…" }
        if item.state != .uploading { return "Preparing…" }
        return item.total > 0 && item.sent >= item.total ? "Finishing…" : "Uploading"
    }

    private func row(_ item: UploadQueue.Item, active: Bool = false) -> some View {
        let name = item.url.lastPathComponent
        let album = item.albumID.flatMap { id in albums.first { $0.id == id }?.albumName }
        return HStack(spacing: 10) {
            TransferFileIcon(name: name, failed: item.state == .failed, cancelled: item.state == .cancelled)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle).help(item.url.path)
                HStack(spacing: 5) {
                    if !active {
                        Text(uploadStatus(item)).foregroundStyle(item.state == .failed ? Color.red : .secondary)
                        Text("·")
                    }
                    if let album { Text(album).truncationMode(.middle).help(album) }
                    else if item.albumID != nil { Text("Album") }
                    else { Text("Photos") }
                }
                .lineLimit(1).foregroundStyle(.secondary)
                if item.response?.isTrashed == true { Text("In Recently Deleted").foregroundStyle(.secondary) }
                if let placement = item.placement {
                    Text(placement == .added ? "Added to Album" : "Already in Album").foregroundStyle(.secondary)
                } else if item.placementFailed {
                    Text("Couldn’t Add to Album").foregroundStyle(.red)
                }
                if let error = item.error {
                    Text(error).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.caption)
            Spacer(minLength: 0)
            if !item.finished {
                Button("Cancel", systemImage: "xmark.circle") { queue.cancel(item.id) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("Cancel Upload")
            } else if item.state == .failed || item.state == .cancelled {
                Button("Retry") { queue.retryFailed(item.id) }.controlSize(.small)
            }
        }
        .padding(.vertical, active ? 0 : 7)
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
