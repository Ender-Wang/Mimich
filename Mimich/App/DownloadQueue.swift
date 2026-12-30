import AppKit
import Observation

// Start at the first byte so waiting for the server doesn't inflate the ETA.
struct TransferRate {
    private(set) var time: ContinuousClock.Instant?
    private var bytes: Int64 = 0
    private(set) var perSecond: Double?

    mutating func record(_ count: Int64, at now: ContinuousClock.Instant = .now) {
        guard count > 0 else { self = Self(); return }
        guard count != bytes else { return }
        if let time, now - time < .seconds(5), count > bytes {
            let elapsed = (now - time) / .seconds(1)
            guard elapsed >= 1 else { return }
            let current = Double(count - bytes) / elapsed
            perSecond = perSecond.map { $0 * 0.6 + current * 0.4 } ?? current
        } else {
            perSecond = nil
        }
        bytes = count
        time = now
    }
}

/// Bound active files independently of uploads. A cancelled worker owns its slot until it unwinds.
@MainActor @Observable
final class DownloadQueue {
    struct Item: Identifiable, Codable {
        enum State: String, Codable { case waiting, running, saved, failed, cancelled }
        var id = UUID()
        let request: DownloadRequest?
        let archive: DownloadArchive?
        var batch: UUID
        var folder: String
        var name: String
        var state = State.waiting {
            didSet { finishedAt = pending ? nil : Date() }
        }
        var finishedAt: Date?
        var received: Int64 = 0
        var total: Int64 = 0
        var cached = false
        var error: String?
        var canResume: Bool?
        var restartRequired: Bool?
        var pending: Bool { state == .waiting || state == .running }
    }
    // Display only. The verified checkpoint on Item is the sole source for resuming a file.
    struct PausedProgress {
        let received: Int64
        let total: Int64
        let rate: TransferRate
    }

    private struct History: Codable {
        var items: [Item]
        var bookmarks: [UUID: Data]
    }
    private struct BatchCompletion {
        let finish: ([URL], Int) -> Void
        // Retain only until the last file finishes. Dismissing history must not change the export result.
        var dismissed: [Item] = []
    }

    private(set) var items: [Item] = []
    private(set) var paused = false
    private(set) var pausedProgress: [UUID: PausedProgress] = [:]
    @ObservationIgnored private(set) var rates: [UUID: TransferRate] = [:]
    private(set) var stopped = false
    private(set) var historyError = false
    private(set) var successfulRuns = 0
    @ObservationIgnored var onError: (Error) -> Void = { _ in }
    @ObservationIgnored private var bookmarks: [UUID: Data] = [:]
    @ObservationIgnored private var folders: [UUID: URL] = [:]
    @ObservationIgnored private var completions: [UUID: BatchCompletion] = [:]
    @ObservationIgnored private var workers: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var attempts: [UUID: UUID] = [:]
    private(set) var limit: Int
    private let client: ImmichClient
    private let store: LibraryIndexStore?
    private let owner: String?
    var pending: Int { items.count { $0.pending } }
    var failed: Int { items.count { $0.state == .failed } }

    init(client: ImmichClient, store: LibraryIndexStore?, owner: String?, limit: Int = TransferLimit.defaultValue) {
        self.limit = TransferLimit.clamped(limit)
        self.client = client
        self.store = store
        self.owner = owner
        guard let url = store?.downloadHistoryURL, FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let history = try JSONDecoder().decode(History.self, from: Data(contentsOf: url))
            bookmarks = history.bookmarks
            items = history.items
            for index in items.indices where items[index].pending || items[index].state == .failed {
                let interrupted = items[index].pending
                restoreProgress(index)
                if interrupted {
                    items[index].state = .failed
                    items[index].error = items[index].canResume == true ? String(localized: "Interrupted. Progress saved.")
                        : String(localized: "Interrupted. Restart this file from the beginning.")
                    items[index].restartRequired = items[index].canResume != true
                }
            }
        } catch { historyError = true }
    }

    func setLimit(_ value: Int) {
        limit = TransferLimit.clamped(value)
        pump()
    }

    private func partial(_ id: UUID) -> DownloadPartial? {
        store.map { DownloadPartial(directory: $0.downloadPartials.appending(component: id.uuidString)) }
    }

    private func restoreProgress(_ index: Int) {
        let saved = partial(items[index].id)?.checkpoint
        items[index].received = saved?.offset ?? 0
        items[index].total = saved?.total ?? 0
        items[index].canResume = saved != nil
    }

    private func discard(_ id: UUID) {
        pausedProgress[id] = nil
        workers[id]?.cancel()
        partial(id)?.discard()
    }

    private func save() {
        guard !stopped, let url = store?.downloadHistoryURL else { return }
        do {
            let fm = FileManager.default
            if items.isEmpty {
                if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
            } else {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let history = History(items: items, bookmarks: bookmarks)
                try JSONEncoder().encode(history).write(to: url, options: .atomic)
            }
            historyError = false
        } catch { historyError = true }
    }

    private func remember(_ folder: URL) -> UUID {
        let batch = UUID()
        folders[batch] = folder
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        bookmarks[batch] = try? folder.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        return batch
    }

    private func destination(_ batch: UUID) -> URL? {
        if let folder = folders[batch] { return folder }
        var stale = false
        guard let data = bookmarks[batch], let folder = try? URL(resolvingBookmarkData: data,
            options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        folders[batch] = folder
        return folder
    }

    @discardableResult
    func enqueue(_ requests: [DownloadRequest], folder: URL, onFinish: (([URL], Int) -> Void)? = nil) -> Bool {
        guard !stopped, !requests.isEmpty else { return false }
        let batch = remember(folder)
        if let onFinish { completions[batch] = BatchCompletion(finish: onFinish) }
        for request in requests {
            items.append(Item(request: request, archive: nil, batch: batch, folder: folder.path,
                              name: request.motionID != nil ? String(localized: "Live Photo") :
                                  String(localized: "File \(items.count + 1)")))
        }
        save()
        pump()
        return true
    }

    @discardableResult
    func enqueueArchive(_ archive: DownloadArchive, folder: URL, onFinish: (([URL], Int) -> Void)? = nil) -> Bool {
        guard !stopped else { return false }
        let name: String
        switch archive {
        case .selection(let ids) where !ids.isEmpty: name = String(localized: "Selection.zip")
        case .album(let id) where !id.isEmpty: name = String(localized: "Album.zip")
        default: return false
        }
        let batch = remember(folder)
        if let onFinish { completions[batch] = BatchCompletion(finish: onFinish) }
        items.append(Item(request: nil, archive: archive, batch: batch, folder: folder.path, name: name))
        save()
        pump()
        return true
    }

    // Planning uses one slot. Preserve the first row's identity and the batch's place in line.
    private func plan(_ job: Item, ids: [String]?, album: String?) async throws {
        let preferences: AssetsPreferences? = try? await client.get("users/me/preferences")
        try Task.checkCancellation()
        let info = try await client.assetsDownloadInfo(ids: ids, album: album, archiveSize: preferences?.download.archiveSize)
        try Task.checkCancellation()
        guard !info.archives.isEmpty, info.archives.allSatisfy({ !$0.assetIds.isEmpty }) else { throw DownloadIssue.unavailable }
        guard let index = items.firstIndex(where: { $0.id == job.id }) else { return }
        let timestamp = Date.now.formatted(.iso8601).replacingOccurrences(of: ":", with: "-")
        let base = album == nil ? "Mimich-Selection" : "Mimich-Album"
        let parts = info.archives.enumerated().map { offset, archive in
            Item(id: offset == 0 ? job.id : UUID(), request: nil,
                 archive: .part(ids: archive.assetIds, number: offset + 1, count: info.archives.count),
                 batch: job.batch, folder: job.folder, name: "\(base)-\(timestamp)-\(offset + 1).zip")
        }
        items.replaceSubrange(index...index, with: parts)
        save()
    }

    private func finishBatch(_ batch: UUID) {
        guard completions[batch] != nil, !items.contains(where: { $0.batch == batch && $0.pending }),
              let completion = completions.removeValue(forKey: batch), let folder = folders[batch] else { return }
        let results = completion.dismissed + items.filter { $0.batch == batch }
        let saved = results.filter { $0.state == .saved }.map { folder.appending(component: $0.name) }
        completion.finish(saved, results.count { $0.state == .failed })
    }

    func reveal(_ item: Item) {
        guard !stopped, item.state == .saved, let folder = destination(item.batch) else { return }
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        NSWorkspace.shared.activateFileViewerSelecting([folder.appending(component: item.name)])
    }

    func retry(_ id: UUID? = nil, in folder: URL? = nil) {
        guard !stopped else { return }
        let batch = folder.map(remember)
        for i in items.indices where (id == nil || items[i].id == id) &&
            (items[i].state == .failed || (id != nil && items[i].state == .cancelled)) {
            if let batch, let folder {
                items[i].batch = batch
                items[i].folder = folder.path
            }
            items[i].error = nil
            items[i].restartRequired = nil
            restoreProgress(i)
            items[i].state = .waiting
        }
        pruneFolders()
        save()
        pump()
    }

    func cancel(_ id: UUID? = nil, waitingOnly: Bool = false) {
        for i in items.indices where items[i].pending && (id == nil || id == items[i].id) {
            if waitingOnly && (items[i].state != .waiting || pausedProgress[items[i].id] != nil) { continue }
            discard(items[i].id)
            items[i].canResume = false
            items[i].received = 0
            items[i].total = 0
            completions[items[i].batch] = nil
            items[i].state = .cancelled
        }
        if pending == 0 { paused = false }
        save()
    }

    func remove(_ ids: Set<String>) {
        func removed(_ item: Item) -> Bool {
            if let request = item.request { return ids.contains(request.asset) || ids.contains(request.motionID ?? "") }
            return item.archive?.contains(any: ids) == true
        }
        completions = completions.filter { !$0.value.dismissed.contains(where: removed) }
        guard items.contains(where: { removed($0) }) else { return }
        for item in items where removed(item) {
            completions[item.batch] = nil
            discard(item.id)
        }
        items.removeAll { removed($0) }
        if pending == 0 { paused = false }
        pruneFolders()
        save()
    }

    private func pruneFolders() {
        let used = Set(items.map(\.batch))
        folders = folders.filter { used.contains($0.key) }
        bookmarks = bookmarks.filter { used.contains($0.key) }
    }

    func removeHistory(_ id: UUID) {
        guard !stopped, let index = items.firstIndex(where: { $0.id == id && !$0.pending }) else { return }
        let item = items.remove(at: index)
        discard(item.id)
        completions[item.batch]?.dismissed.append(item)
        pruneFolders()
        save()
    }

    func clear() {
        guard pending == 0 else { return }
        for item in items where item.state == .failed { discard(item.id) }
        items.removeAll()
        pruneFolders()
        save()
    }

    func stop() {
        stopped = true
        pausedProgress.removeAll()
        workers.values.forEach { $0.cancel() }
        folders.removeAll()
        completions.removeAll()
    }

    func togglePause() {
        paused.toggle()
        if paused {
            for i in items.indices where items[i].state == .running {
                let item = items[i]
                let rate = rates[item.id] ?? TransferRate()
                let fresh = rate.time.map { ContinuousClock.now - $0 < .seconds(5) } ?? false
                pausedProgress[item.id] = PausedProgress(received: item.received, total: item.total,
                                                        rate: fresh ? rate : TransferRate())
                workers[item.id]?.cancel()
                items[i].state = .waiting
                restoreProgress(i)
            }
            save()
        } else {
            pausedProgress.removeAll()
            pump()
        }
    }

    private func pump() {
        guard !paused, !stopped else { return }
        while workers.count < limit, let i = items.firstIndex(where: { $0.state == .waiting && workers[$0.id] == nil }) {
            start(i)
        }
    }

    private func start(_ i: Int) {
        let token = UUID()
        items[i].state = .running
        let job = items[i]
        attempts[job.id] = token
        workers[job.id] = Task { [self] in
            defer {
                rates[job.id] = nil
                attempts[job.id] = nil
                workers[job.id] = nil
                if !stopped, Task.isCancelled {
                    if let index = items.firstIndex(where: { $0.id == job.id && $0.state == .waiting }) {
                        restoreProgress(index)
                    } else { partial(job.id)?.discard() }
                }
                finishBatch(job.batch)
                pump()
            }
            do {
                try Task.checkCancellation()
                guard let folder = destination(job.batch) else { throw DownloadIssue.folder }
                let access = folder.startAccessingSecurityScopedResource()
                defer { if access { folder.stopAccessingSecurityScopedResource() } }
                guard FileManager.default.isWritableFile(atPath: folder.path) else { throw DownloadIssue.folder }
                let progress = AssetsDownloadProgress { [weak self] received, total in
                    Task { @MainActor in
                        guard let self, self.attempts[job.id] == token, self.workers[job.id]?.isCancelled == false,
                              let i = self.items.firstIndex(where: { $0.id == job.id }) else { return }
                        self.rates[job.id, default: TransferRate()].record(received)
                        self.items[i].received = received
                        self.items[i].total = total
                    }
                }
                let file: DownloadDelivery
                switch job.archive {
                case .selection(let ids):
                    try await plan(job, ids: ids, album: nil)
                    return
                case .album(let id):
                    try await plan(job, ids: nil, album: id)
                    return
                case .part(let ids, _, _):
                    file = try await DownloadDelivery.prepareArchive(ids: ids, name: job.name, client: client,
                                                                     folder: folder, progress: progress)
                case nil:
                    guard let request = job.request else { throw DownloadIssue.unavailable }
                    file = try await DownloadDelivery.prepare(request, client: client, store: store, owner: owner,
                                                              folder: folder, progress: progress, partial: partial(job.id)) { name in
                        guard !Task.isCancelled, let i = items.firstIndex(where: { $0.id == job.id }) else { return }
                        if items[i].name != name {
                            items[i].name = name
                            save()
                        }
                    }
                }
                try Task.checkCancellation()
                guard let i = items.firstIndex(where: { $0.id == job.id }) else { return }
                let output = try file.publish(in: folder)
                partial(job.id)?.discard()
                items[i].canResume = false
                items[i].name = output.lastPathComponent
                items[i].folder = folder.path
                items[i].cached = file.cached
                items[i].received = file.bytes
                items[i].total = file.bytes
                items[i].state = .saved
                save()
                if pending == 0 && !items.contains(where: { $0.batch == job.batch && $0.state != .saved }) &&
                    completions[job.batch]?.dismissed.contains(where: { $0.state != .saved }) != true {
                    successfulRuns += 1
                }
            } catch {
                guard !Task.isCancelled, let i = items.firstIndex(where: { $0.id == job.id }) else { return }
                items[i].state = .failed
                let hadProgress = items[i].received > 0
                // URLSession can deliver NSURLErrorDomain failures that don't bridge to Swift URLError.
                // Keep the code for classification, without persisting request URLs from userInfo.
                let nsError = error as NSError
                let networkCode = nsError.domain == NSURLErrorDomain ? nsError.code : nil
                switch error {
                case DownloadIssue.changed, DownloadIssue.unavailable, DownloadIssue.restart, DownloadIssue.quality,
                     DownloadIssue.invalidLivePhoto, ImmichError.unauthorized, ImmichError.http(403, _), ImmichError.http(404, _):
                    partial(job.id)?.discard()
                case _ where networkCode == NSURLErrorCannotDecodeContentData:
                    partial(job.id)?.discard()
                default: break
                }
                restoreProgress(i)
                items[i].restartRequired = items[i].canResume != true && hadProgress
                switch error {
                case DownloadIssue.restart:
                    items[i].restartRequired = true
                    items[i].error = DownloadIssue.restart.message
                case let issue as DownloadIssue: items[i].error = issue.message
                case ImmichError.http(let code, _): items[i].error = String(localized: "Download failed (HTTP \(code)).")
                case ImmichError.unauthorized: items[i].error = String(localized: "Sign in again to retry.")
                case ImmichError.proxyConnection, ImmichError.proxyAuthentication, ImmichError.proxyTLS:
                    items[i].error = error.localizedDescription
                case _ where networkCode == NSURLErrorCannotDecodeContentData:
                    items[i].error = String(localized: "Immich returned an invalid or incomplete file.")
                case _ where networkCode == NSURLErrorNetworkConnectionLost || networkCode == NSURLErrorNotConnectedToInternet:
                    items[i].error = String(localized: "Connection lost. Try again when you’re back online.")
                case _ where networkCode != nil:
                    items[i].error = URLError(URLError.Code(rawValue: nsError.code)).localizedDescription
                case let disk as CocoaError where disk.code == .fileWriteOutOfSpace:
                    items[i].error = String(localized: "The destination disk is full.")
                default: items[i].error = String(localized: "Couldn’t save the file. Check the destination and try again.")
                }
                save()
                onError(error)
            }
        }
    }
}
