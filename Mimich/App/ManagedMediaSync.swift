import Foundation
import Network
import Observation

private struct ThumbnailResponse: Sendable {
    let image: MediaImage?
    let validator: String

    @concurrent static func fetch(_ item: MediaCandidate, client: ImmichClient) async throws -> Self {
        var request = client.thumbnailRequest(item.id, size: .thumbnail)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if !item.validator.isEmpty { request.setValue(item.validator, forHTTPHeaderField: "If-None-Match") }
        let bound = TransferByteLimit(MediaBudget.maxFile)
        let (file, response) = try await client.download(for: request, delegate: bound)
        defer { try? FileManager.default.removeItem(at: file) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 304, !item.validator.isEmpty { return Self(image: nil, validator: item.validator) }
        if http.statusCode == 401 { throw ImmichError.unauthorized(nil) }
        guard http.statusCode == 200 else { throw ImmichError.http(http.statusCode, nil) }
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard http.mimeType?.hasPrefix("image/") == true, size > 0, size <= MediaBudget.maxFile,
              http.expectedContentLength < 0 || http.expectedContentLength == size else {
            throw URLError(.badServerResponse)
        }
        return try Self(image: MediaImage(Data(contentsOf: file)), validator: http.value(forHTTPHeaderField: "ETag") ?? "")
    }
}

/// Owned by the verified account rather than a window. The local reader can also run before verification.
@MainActor @Observable final class ManagedMediaSync {
    enum Connection { case unavailable, metered, ready }

    enum Phase: Equatable {
        case off, checking, rebuilding, caching, paused, waiting, metered, lowSpace, limited, incomplete, current, failed, clearing
    }

    private(set) var phase: Phase = .off
    private(set) var enabled: Bool
    private(set) var paused: Bool
    private(set) var limitGB: Int
    private(set) var usage = MediaUsage()
    private(set) var lastSync: Date?
    private let store: LibraryIndexStore
    private let prefix: String
    private let client: ImmichClient
    private let defaults: UserDefaults
    nonisolated let reader: MediaReader
    private let monitor = NWPathMonitor()
    var limit: Int64 { limitGB == 0 ? .max : Int64(limitGB) * MediaBudget.gb }
    @ObservationIgnored private var path: Connection = .unavailable
    @ObservationIgnored private var stopped = false
    private(set) var rebuildShard: Int?
    var busy: Bool { phase == .checking || phase == .caching || phase == .rebuilding || phase == .clearing }
    @ObservationIgnored private var requested = false
    @ObservationIgnored private var lease = IndexLease()
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var transfers: [String: Task<ThumbnailResponse, Error>] = [:]
    @ObservationIgnored private weak var services: AccountServices?

    init(store: LibraryIndexStore, client: ImmichClient, defaults: UserDefaults = .standard) {
        self.store = store
        self.client = client
        reader = MediaReader(store: store)
        self.defaults = defaults
        let key = "media.\(store.mediaDirectory.lastPathComponent)."
        prefix = key
        enabled = defaults.bool(forKey: key + "enabled")
        paused = defaults.bool(forKey: key + "paused")
        lastSync = defaults.object(forKey: key + "lastSync") as? Date
        let saved = defaults.object(forKey: key + "limit") as? Int ?? 5
        limitGB = (0...1_000_000).contains(saved) ? saved : 5
        phase = !enabled ? .off : paused ? .paused : .waiting
    }

    func start(_ services: AccountServices) {
        self.services = services
        monitor.pathUpdateHandler = { [weak self] value in
            let next: Connection = value.status != .satisfied ? .unavailable :
                (value.isExpensive || value.isConstrained ? .metered : .ready)
            Task { @MainActor in self?.networkChanged(next) }
        }
        monitor.start(queue: DispatchQueue(label: "Mimich.MediaPath", qos: .utility))
    }

    func networkChanged(_ next: Connection) {
        guard !stopped, next != path else { return }
        path = next
        guard enabled, !paused else { return }
        cancelRun()
        sync()
    }

    func stop() {
        stopped = true
        monitor.cancel()
        cancelRun()
    }

    private func cancelRun() {
        lease.cancel()
        lease = IndexLease()
        run?.cancel()
        run = nil
        retry?.cancel()
        retry = nil
        requested = false
        for transfer in transfers.values { transfer.cancel() }
        transfers.removeAll()
        releaseTiles()
    }

    func setEnabled(_ value: Bool) {
        guard !stopped, phase != .clearing else { return }
        cancelRun()
        if !value { rebuildShard = nil }
        enabled = value
        paused = false
        defaults.set(value, forKey: prefix + "enabled")
        defaults.set(false, forKey: prefix + "paused")
        if value { sync() } else { phase = .off }
    }

    func setPaused(_ value: Bool) {
        guard !stopped, enabled else { return }
        cancelRun()
        paused = value
        defaults.set(value, forKey: prefix + "paused")
        if value { phase = .paused } else { sync() }
    }

    func setLimit(_ value: Int) {
        guard !stopped, (0...1_000_000).contains(value) else { return }
        limitGB = value
        defaults.set(value, forKey: prefix + "limit")
        cancelRun()
        sync()
    }

    var canRebuild: Bool {
        enabled && !paused && !busy && phase != .metered && phase != .waiting && path == .ready
    }

    func rebuild() {
        guard canRebuild, !stopped else { return }
        rebuildShard = 0
        sync()
    }

    func clear() async {
        guard !stopped, phase != .clearing else { return }
        setEnabled(false)
        phase = .clearing
        do {
            try await store.clearMedia()
            defaults.removeObject(forKey: prefix + "lastSync")
            defaults.removeObject(forKey: prefix + "boundary")
            lastSync = nil
            await refreshUsage()
            phase = .off
        } catch {
            LibraryIndexLog.event("media clear=failed", issue: true)
            phase = .failed
        }
    }

    #if DEBUG
    var diagnosticSummary: String {
        "media sync status=\(phase) photos=\(usage.photos)/\(usage.eligiblePhotos) " +
            "posters=\(usage.videos)/\(usage.eligibleVideos) bytes=\(usage.bytes) limitGB=\(limitGB)"
    }
    #endif

    func refreshUsage() async {
        if let result = try? await store.mediaUsage(), !Task.isCancelled, !stopped { usage = result }
    }

    @ObservationIgnored private var tiles: [String: [CheckedContinuation<Void, Never>]] = [:]

    private func releaseTiles(_ id: String? = nil) {
        for key in id.map({ [$0] }) ?? Array(tiles.keys) {
            tiles.removeValue(forKey: key)?.forEach { $0.resume() }
        }
    }

    func localThumbnail(_ id: String) async -> Data? {
        guard !stopped, !Task.isCancelled else { return nil }
        if transfers[id] != nil {
            if let existing = await reader.data(id) { return stopped || Task.isCancelled ? nil : existing }
            if transfers[id] != nil, !Task.isCancelled {
                await withCheckedContinuation { tiles[id, default: []].append($0) }
            }
        }
        let data = await reader.data(id)
        return stopped || Task.isCancelled ? nil : data
    }

    func completedIndex() {
        guard !stopped else { return }
        if enabled && !paused && path == .ready && retry == nil {
            indexChanged()
            return
        }
        Task(priority: .utility) {
            do {
                try await trim(to: .max)
                await refreshUsage()
            } catch { LibraryIndexLog.event("media cleanup=failed", issue: true) }
        }
    }

    func indexChanged() {
        if run != nil { requested = true }
        else if retry == nil { sync() }
    }

    func connectionRestored() {
        if phase == .waiting, path == .ready { sync() }
    }

    func sync() {
        guard enabled, !paused, !stopped, run == nil else { return }
        retry?.cancel()
        retry = nil
        guard path == .ready else {
            phase = path == .metered ? .metered : .waiting
            return
        }
        phase = .checking
        run = Task(priority: .utility) { [self] in
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = client.session.configuration.protocolClasses
            config.urlCache = nil
            config.networkServiceType = .background
            config.allowsExpensiveNetworkAccess = false
            config.allowsConstrainedNetworkAccess = false
            config.httpMaximumConnectionsPerHost = 2
            config.timeoutIntervalForRequest = 30
            let source = client.isolatedClient(config)
            defer { source.invalidateSession() }
            var outcome: Phase
            do {
                requested = false
                outcome = try await pass(source)
            } catch {
                guard !Task.isCancelled else { return }
                if case ImmichError.unauthorized = error {
                    services?.handle(error)
                    outcome = .failed
                } else if ImmichClient.permitsOffline(error) {
                    outcome = .waiting
                } else if (error as? CocoaError)?.code == .fileWriteOutOfSpace {
                    outcome = .lowSpace
                } else {
                    LibraryIndexLog.event("media sync=failed code=\((error as NSError).code)", issue: true)
                    outcome = .failed
                }
            }
            guard !Task.isCancelled else { return }
            await refreshUsage()
            guard !Task.isCancelled else { return }
            run = nil
            if requested && (outcome == .current || outcome == .incomplete || outcome == .limited) {
                sync()
                return
            }
            if outcome == .current {
                if !usage.completeIndex { outcome = .incomplete }
                else if usage.photos != usage.eligiblePhotos || usage.videos != usage.eligibleVideos {
                    LibraryIndexLog.event("media sync=coverageMismatch photos=\(usage.photos)/\(usage.eligiblePhotos) " +
                        "posters=\(usage.videos)/\(usage.eligibleVideos)", issue: true)
                    outcome = .failed
                }
            }
            phase = outcome
            if outcome == .current {
                lastSync = .now
                defaults.set(lastSync, forKey: prefix + "lastSync")
            }
            if outcome == .waiting || outcome == .lowSpace || outcome == .failed {
                retry = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(outcome == .waiting ? 60 : 300)) } catch { return }
                    self?.sync()
                }
            }
        }
    }

    @discardableResult
    private func trim(to budget: Int64) async throws -> Int64 {
        var freed: Int64 = 0
        while true {
            try Task.checkCancellation()
            let removed = try await store.pruneMedia(limit: budget)
            try Task.checkCancellation()
            if budget == .max, !removed.isEmpty { services?.pipeline.evict(ids: removed.map(\.id)) }
            // The last eviction is the newest file outside the budget. Remember its exact
            // size so even the first pass after lowering a limit can skip it.
            if let last = removed.last, last.bytes > 0 {
                defaults.set(["id": last.id, "version": last.version, "size": last.bytes], forKey: prefix + "boundary")
            }
            for item in removed { freed += item.bytes }
            if removed.count < 128 { return freed }
        }
    }

    private func pass(_ source: ImmichClient) async throws -> Phase {
        try Task.checkCancellation()
        try await trim(to: .max)
        if limit != .max { try await trim(to: limit) }
        let rebuilding = rebuildShard != nil
        if rebuilding {
            phase = .rebuilding
            while let shard = rebuildShard {
                try Task.checkCancellation()
                try await store.sweepMedia(shard: shard, verify: true)
                try Task.checkCancellation()
                rebuildShard = shard == 255 ? nil : shard + 1
            }
            phase = .checking
        }
        let initial = try await store.mediaUsage()
        try Task.checkCancellation()
        usage = initial
        // Files retained across catalog gaps consume space but never appear in mediaPage.
        var remaining = max(0, limit - initial.withheldBytes)
        var stored = initial.bytes
        var cursor: MediaCandidate?
        var failures = 0
        var checked = rebuilding ? 256 : 0
        var shard = defaults.integer(forKey: prefix + "shard") & 255
        var lastReport = ContinuousClock.now
        var budgetOutcome: Phase { failures > 0 ? .failed : .limited }
        defer {
            if !Task.isCancelled {
                for transfer in transfers.values { transfer.cancel() }
                transfers.removeAll()
                releaseTiles()
            }
        }
        while true {
            try Task.checkCancellation()
            let page = try await store.mediaPage(after: cursor)
            guard let last = page.last else { break }
            cursor = last
            if checked < 256 {
                try await store.sweepMedia(shard: shard)
                shard = (shard + 1) & 255
                defaults.set(shard, forKey: prefix + "shard")
                checked += 1
            }
            var start = 0
            while start < page.count {
                try Task.checkCancellation()
                guard remaining > 0 else { return budgetOutcome }
                // Close to the limit, learn one response size before starting the next.
                let width = remaining < 2 * MediaBudget.maxFile ? 1 : 2
                let pair = page[start..<min(start + width, page.count)]
                start += pair.count
                var allowance = remaining
                var pending: [MediaCandidate] = []
                for item in pair {
                    guard allowance > 0, item.bytes <= allowance else { break }
                    if item.needsTransfer {
                        if allowance < MediaBudget.maxFile, let boundary = defaults.dictionary(forKey: prefix + "boundary"),
                           boundary["id"] as? String == item.id, boundary["version"] as? String == item.version,
                           let size = boundary["size"] as? Int64, size > allowance { break }
                        pending.append(item)
                    }
                    allowance -= item.bytes
                }
                if !pending.isEmpty {
                    let capacity = try await store.mediaCapacity()
                    try Task.checkCancellation()
                    guard capacity.available >= Int64(pending.count) * MediaBudget.maxFile else { return .lowSpace }
                    phase = .caching
                    for item in pending {
                        transfers[item.id] = Task(priority: .background) { try await ThumbnailResponse.fetch(item, client: source) }
                    }
                }
                for item in pair {
                    try Task.checkCancellation()
                    if !item.needsTransfer {
                        guard remaining >= item.bytes else { return budgetOutcome }
                        remaining -= item.bytes
                        continue
                    }
                    guard let transfer = transfers[item.id] else { return budgetOutcome }
                    defer {
                        if !Task.isCancelled {
                            transfers[item.id] = nil
                            releaseTiles(item.id)
                        }
                    }
                    let response: ThumbnailResponse
                    do { response = try await transfer.value }
                    catch {
                        try Task.checkCancellation()
                        if ImmichClient.permitsOffline(error) { throw error }
                        if case ImmichError.unauthorized = error { throw error }
                        // A missing or damaged rendition must never starve older assets.
                        if case let ImmichError.http(status, _) = error, status == 429 || status >= 500 { throw error }
                        failures += 1
                        remaining -= item.bytes
                        continue
                    }
                    try Task.checkCancellation()
                    let bytes = response.image.map { Int64($0.data.count) } ?? item.bytes
                    guard remaining >= bytes else {
                        defaults.set(["id": item.id, "version": item.version, "size": bytes], forKey: prefix + "boundary")
                        return budgetOutcome
                    }
                    let ticket = lease
                    let published = try await store.publishMedia(item, image: response.image, validator: response.validator, lease: ticket)
                    try Task.checkCancellation()
                    guard published else {
                        // An index mutation also invalidates the cursor for the rest of this page.
                        requested = true
                        return .incomplete
                    }
                    remaining -= bytes
                    stored += bytes - item.bytes
                    if stored > limit {
                        stored -= try await trim(to: limit)
                    }
                    if item.bytes > 0, response.image != nil { services?.pipeline.evict(ids: [item.id]) }
                }
                if lastReport.duration(to: .now) >= .seconds(2) {
                    await refreshUsage()
                    lastReport = .now
                }
            }
        }
        if failures > 0 {
            LibraryIndexLog.event("media sync=failed renditions=\(failures)", issue: true)
            return .failed
        }
        return usage.completeIndex ? .current : .incomplete
    }
}
