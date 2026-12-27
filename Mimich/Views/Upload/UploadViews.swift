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
    @Bindable var queue: UploadQueue
    let albums: [Album]
    @State private var destination: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Import").font(.headline)
                Spacer()
                Button("Choose Files…") {
                    MimichUITrace.action(.importAction, "chooseFiles")
                    queue.chooseFiles(albumID: destination)
                }
                    .disabled(queue.discovering)
                    .traceMimichElement(.importAction)
            }
            Picker("Destination", selection: $destination) {
                Text("Photos").tag(nil as String?)
                ForEach(albums) { album in Text(album.albumName).tag(Optional(album.id)) }
            }
            .disabled(queue.discovering)
            if queue.discovering { ProgressView("Scanning files…") }
            if let error = queue.lastError { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if queue.unreadableCount > 0 { Text("\(queue.unreadableCount) items could not be read").foregroundStyle(.orange) }
            if queue.unsupportedCount > 0 { Text("\(queue.unsupportedCount) unsupported files ignored").foregroundStyle(.secondary) }
            if queue.items.isEmpty {
                Text("Choose files or drop photos, videos, or folders onto the window. Drop onto an album to import there.")
                    .foregroundStyle(.secondary)
            } else {
                Text(queue.summary).font(.callout).foregroundStyle(.secondary)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(queue.items) { item in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.url.lastPathComponent).lineLimit(1).help(item.url.path)
                                HStack {
                                    Text(uploadStatus(item)).fontWeight(.medium)
                                    if let albumID = item.albumID, let name = albums.first(where: { $0.id == albumID })?.albumName {
                                        Label(name, systemImage: "rectangle.stack")
                                    }
                                }
                                .font(.caption).foregroundStyle(.secondary)
                                if item.response?.isTrashed == true { Text("In Recently Deleted").font(.caption).foregroundStyle(.secondary) }
                                if let placement = item.placement {
                                    Text(placement == .added ? "Added to Album" : "Already in Album")
                                        .font(.caption).foregroundStyle(.secondary)
                                } else if item.placementFailed {
                                    Text("Couldn’t Add to Album").font(.caption).foregroundStyle(.red)
                                } else if item.state == .adding {
                                    Text("Adding to Album…").font(.caption).foregroundStyle(.secondary)
                                }
                                if item.state == .uploading {
                                    ProgressView(value: Double(item.sent), total: Double(max(1, item.total)))
                                    Text("\(ImmichByteCount.format(item.sent)) of \(ImmichByteCount.format(item.total))")
                                        .font(.caption).monospacedDigit()
                                }
                                if let error = item.error { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
                            }
                        }
                    }
                }.frame(maxHeight: 320)
                HStack {
                    if queue.isRunning { Button("Cancel All", role: .cancel) { queue.cancelAll() } }
                    else {
                        Button("Retry Failed") { queue.retryFailed() }
                            .disabled(queue.failed + queue.cancelled == 0)
                        Spacer()
                        Button("Clear") { queue.clear() }
                    }
                }
            }
        }
        .padding(16)
        .frame(minWidth: 380, idealWidth: 420, minHeight: 220, idealHeight: 380, alignment: .topLeading)
        .onChange(of: albums.map(\.id)) { _, ids in
            if let destination, !ids.contains(destination) { self.destination = nil }
        }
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
