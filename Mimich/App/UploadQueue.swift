import AppKit
import Foundation
import Observation

@MainActor @Observable
final class UploadQueue {
    struct Item: Identifiable {
        enum State: Hashable {
            case waiting, preparing, uploading, adding, done, duplicate, failed, cancelled
            var title: String {
                switch self {
                case .waiting: String(localized: "Waiting")
                case .preparing: String(localized: "Preparing")
                case .uploading: String(localized: "Uploading")
                case .adding: String(localized: "Adding to album")
                case .done: String(localized: "Imported")
                case .duplicate: String(localized: "Already in Immich")
                case .failed: String(localized: "Failed")
                case .cancelled: String(localized: "Cancelled")
                }
            }
        }
        let id = UUID()
        let url: URL
        let albumID: String?
        var state: State = .waiting
        var finishedAt: Date?
        var sent: Int64 = 0
        var total: Int64 = 0
        var error: String?
        var response: UploadResponse?
        var placement: AlbumPlacement?
        var attempt: UUID?
        var placementFailed: Bool { albumID != nil && response != nil && placement == nil && state == .failed }
        var finished: Bool { [.done, .duplicate, .failed, .cancelled].contains(state) }
    }

    private(set) var items: [Item] = []
    private(set) var discovering = false
    private(set) var paused = false
    var sending: Bool { discovering || items.contains { [.preparing, .uploading, .adding].contains($0.state) } }
    private(set) var revision = 0
    private(set) var successfulRuns = 0
    var lastError: String?
    private(set) var unreadableCount = 0
    private(set) var unsupportedCount = 0
    private(set) var completed = 0
    private(set) var imported = 0
    private(set) var duplicates = 0
    private(set) var failed = 0
    private(set) var cancelled = 0
    private struct Key: Hashable { let url: URL; let albumID: String? }
    @ObservationIgnored private var indices: [Key: Int] = [:]
    @ObservationIgnored private var pending: [Int] = []
    @ObservationIgnored private var nextPending = 0
    @ObservationIgnored private var needsRefresh = false
    @ObservationIgnored private var runInterrupted = false
    @ObservationIgnored var onError: (Error) -> Void = { _ in }
    @ObservationIgnored private let client: ImmichClient
    @ObservationIgnored private var workers: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var discovery: Task<Void, Never>?
    @ObservationIgnored private let access = UploadFileAccess()
    @ObservationIgnored private var legacy = false
    @ObservationIgnored var onFinished: () -> Void = {}

    private(set) var limit: Int

    init(client: ImmichClient, limit: Int = TransferLimit.defaultValue) {
        self.client = client
        self.limit = TransferLimit.clamped(limit)
    }

    func setLimit(_ value: Int) {
        limit = TransferLimit.clamped(value)
        pump()
    }

    var isRunning: Bool { discovering || !workers.isEmpty || completed < items.count }
    var summary: String {
        String(localized: "\(imported) imported, \(duplicates) duplicates, \(failed) failed")
    }

    private func count(_ state: Item.State, _ delta: Int) {
        switch state {
        case .done: imported += delta; completed += delta
        case .duplicate: duplicates += delta; completed += delta
        case .failed: failed += delta; completed += delta
        case .cancelled: cancelled += delta; completed += delta
        default: break
        }
    }

    private func transition(_ index: Int, to state: Item.State) {
        count(items[index].state, -1)
        items[index].state = state
        items[index].finishedAt = items[index].finished ? Date() : nil
        count(state, 1)
        if state == .done || state == .duplicate { needsRefresh = true }
        if state == .failed || state == .cancelled { runInterrupted = true }
    }

    func chooseFiles(albumID: String? = nil, destinations: [(id: String, name: String)] = []) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Import")
        let picker = NSPopUpButton()
        if !destinations.isEmpty {
            picker.addItem(withTitle: String(localized: "Photos"))
            for album in destinations {
                let item = NSMenuItem(title: album.name, action: nil, keyEquivalent: "")
                item.representedObject = album.id
                picker.menu?.addItem(item)
            }
            picker.widthAnchor.constraint(equalToConstant: 230).isActive = true
            let accessory = NSStackView(views: [NSTextField(labelWithString: String(localized: "Destination")), picker])
            accessory.orientation = .horizontal
            accessory.frame.size = accessory.fittingSize
            panel.accessoryView = accessory
            panel.isAccessoryViewDisclosed = true
        }
        panel.message = String(localized: "Choose photos, videos, or folders to import. Folders include their subfolders.")
        panel.begin { [weak self] result in
            guard result == .OK else { return }
            let target = picker.selectedItem?.representedObject as? String ?? albumID
            Task { @MainActor in self?.enqueue(panel.urls, albumID: target) }
        }
    }

    func enqueue(_ urls: [URL], albumID: String? = nil) {
        guard !discovering else { lastError = String(localized: "Please wait for the current folder scan to finish, then try again."); return }
        if !isRunning { runInterrupted = false }
        // Keep the original provider URLs alive even when no explicit scope was granted.
        access.roots.append(contentsOf: urls)
        for url in urls where url.startAccessingSecurityScopedResource() { access.urls.append(url) }
        discovering = true
        lastError = nil
        discovery = Task {
            do {
                let types = try await client.uploadMediaTypes()
                let version = try await client.serverVersion()
                legacy = version.major < 3
                let scan = Task.detached { try Self.scan(urls) }
                let files = try await withTaskCancellationHandler { try await scan.value } onCancel: { scan.cancel() }
                try Task.checkCancellation()
                unreadableCount += files.unreadableCount
                if files.unreadableCount > 0 { runInterrupted = true }
                let extensions = types.extensions
                for file in files.urls {
                    guard extensions.contains("." + file.pathExtension.lowercased()) else { unsupportedCount += 1; continue }
                    let key = Key(url: file, albumID: albumID)
                    if let index = indices[key] {
                        if items[index].state == .cancelled && workers[items[index].id] == nil {
                            transition(index, to: .waiting)
                            items[index].sent = 0
                            items[index].total = 0
                            items[index].error = nil
                            pending.append(index)
                        }
                        continue
                    }
                    indices[key] = items.count
                    pending.append(items.count)
                    items.append(Item(url: file, albumID: albumID))
                }
                if files.urls.isEmpty && files.unreadableCount == 0 {
                    lastError = String(localized: "No files were found in the selected folders.")
                }
            } catch {
                runInterrupted = true
                if !Task.isCancelled { lastError = error.localizedDescription; onError(error) }
            }
            discovering = false
            discovery = nil
            pump()
        }
    }

    struct ScanResult: Sendable {
        var urls: [URL]
        var unreadableCount: Int
    }

    nonisolated static func scan(_ urls: [URL]) throws -> ScanResult {
        var files = Set<URL>()
        var unreadable = Set<URL>()
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        for url in urls {
            try Task.checkCancellation()
            guard let values = try? url.resourceValues(forKeys: keys) else { unreadable.insert(url); continue }
            if values.isDirectory == true {
                guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys),
                    options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { url, _ in unreadable.insert(url); return true }) else {
                    unreadable.insert(url)
                    continue
                }
                for case let file as URL in enumerator {
                    try Task.checkCancellation()
                    guard let info = try? file.resourceValues(forKeys: keys) else { unreadable.insert(file); continue }
                    if info.isRegularFile == true && info.isSymbolicLink != true { files.insert(file.standardizedFileURL) }
                }
            } else if values.isRegularFile == true && values.isSymbolicLink != true {
                files.insert(url.standardizedFileURL)
            }
        }
        // Upload both Live Photo components as the web client does. Server metadata jobs link their content IDs.
        return ScanResult(urls: files.sorted { $0.path < $1.path }, unreadableCount: unreadable.count)
    }

    func togglePause() {
        paused.toggle()
        pump()
    }

    func cancel(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }), !items[index].finished else { return }
        workers[id]?.cancel()
        transition(index, to: .cancelled)
        pump()
    }

    func cancelWaiting() {
        for index in items.indices where items[index].state == .waiting { transition(index, to: .cancelled) }
        pump()
    }

    func cancelAll() {
        paused = false
        discovery?.cancel()
        workers.values.forEach { $0.cancel() }
        for index in items.indices where !items[index].finished { transition(index, to: .cancelled) }
    }

    func retryFailed(_ id: UUID? = nil) {
        if !isRunning { runInterrupted = false }
        for index in items.indices where (id == nil || items[index].id == id) && workers[items[index].id] == nil &&
            (items[index].state == .failed || items[index].state == .cancelled) {
            transition(index, to: .waiting)
            if workers[items[index].id] == nil { pending.append(index) }
            items[index].error = nil
            items[index].sent = 0
            items[index].total = 0
        }
        pump()
    }

    func removeHistory(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id && $0.finished }) else { return }
        // A cancelled file can reach History just before its worker unwinds.
        if let worker = workers[id] {
            Task { await worker.value; removeHistory(id) }
            return
        }
        let removed = items.remove(at: index)
        count(removed.state, -1)
        indices[Key(url: removed.url, albumID: removed.albumID)] = nil
        for i in index..<items.count {
            indices[Key(url: items[i].url, albumID: items[i].albumID)] = i
        }
        pending = pending.dropFirst(nextPending).compactMap { i in
            if i == index { return nil }
            return i > index ? i - 1 : i
        }
        nextPending = 0
        if items.isEmpty && !discovering { access.release() }
    }

    func clear() {
        guard !isRunning else { return }
        items.removeAll()
        indices.removeAll()
        pending.removeAll()
        nextPending = 0
        completed = 0; imported = 0; duplicates = 0; failed = 0; cancelled = 0
        unreadableCount = 0; unsupportedCount = 0
        access.release()
        lastError = nil
    }

    private func pump() {
        if !isRunning { paused = false }
        while !paused && workers.count < limit && nextPending < pending.count {
            let index = pending[nextPending]
            nextPending += 1
            guard items[index].state == .waiting else { continue }
            transition(index, to: .preparing)
            let key = Key(url: items[index].url, albumID: items[index].albumID)
            workers[items[index].id] = Task { await process(key) }
        }
        if !isRunning && needsRefresh {
            needsRefresh = false
            if !runInterrupted { successfulRuns += 1 }
            revision += 1
            onFinished()
        }
    }

    private func process(_ key: Key) async {
        // History can shrink across an await. This key stays registered until the worker exits.
        var index: Int { indices[key]! }
        let id = items[index].id
        let attempt = UUID()
        items[index].attempt = attempt
        let file = items[index].url
        do {
            try Task.checkCancellation()
            if items[index].response == nil {
                transition(index, to: .preparing)
                let hashing = Task.detached { try UploadMultipart.checksum(file) }
                let checksum = try await withTaskCancellationHandler { try await hashing.value } onCancel: { hashing.cancel() }
                try Task.checkCancellation()
                var existing: UploadResponse?
                do {
                    if let result = try await client.checkUpload(checksum: checksum, name: file.lastPathComponent).results.first,
                       result.action == "reject", let assetID = result.assetId {
                        existing = UploadResponse(id: assetID, status: "duplicate", isTrashed: result.isTrashed)
                    }
                } catch ImmichError.http(404, _) {
                    // Older servers can still deduplicate with the checksum header and upload response.
                }
                try Task.checkCancellation()
                if let existing { items[index].response = existing }
                else {
                    let response = try await client.uploadFile(file, checksum: checksum, legacy: legacy) { [weak self] sent, total in
                        Task { @MainActor in
                            guard let self, !Task.isCancelled, self.workers[id]?.isCancelled == false,
                                  let index = self.indices[key], self.items[index].attempt == attempt,
                                  self.items[index].state == .preparing || self.items[index].state == .uploading else { return }
                            self.transition(index, to: .uploading)
                            self.items[index].sent = sent
                            self.items[index].total = total
                        }
                    }
                    items[index].response = response
                    if response.status == "created" { needsRefresh = true }
                }
            }
            try Task.checkCancellation()
            guard let response = items[index].response else { throw URLError(.cannotParseResponse) }
            if let albumID = items[index].albumID, items[index].placement == nil {
                transition(index, to: .adding)
                let placement = try await client.addUploadToAlbum(response.id, albumID: albumID)
                items[index].placement = placement
                if placement == .added { needsRefresh = true }
            }
            try Task.checkCancellation()
            transition(index, to: response.status == "duplicate" ? .duplicate : .done)
        } catch {
            transition(index, to: Task.isCancelled ? .cancelled : .failed)
            if !Task.isCancelled { items[index].error = error.localizedDescription; onError(error) }
        }
        items[index].attempt = nil
        workers[id] = nil
        pump()
    }
}

// Balance sandbox access on Clear and when a signed-out queue finishes releasing its tasks.
private final class UploadFileAccess {
    var roots: [URL] = []
    var urls: [URL] = []
    func release() {
        urls.forEach { $0.stopAccessingSecurityScopedResource() }
        urls.removeAll()
        roots.removeAll()
    }
    deinit { urls.forEach { $0.stopAccessingSecurityScopedResource() } }
}
