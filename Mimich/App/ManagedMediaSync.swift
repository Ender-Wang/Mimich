import AVFoundation
import Foundation
import UniformTypeIdentifiers
import Network
import Observation

private struct TransferTooLarge: Error { let size: Int64 }

private struct MediaResponse: Sendable {
    let image: MediaImage?
    let validator: String

    @concurrent static func fetch(_ item: MediaCandidate, client: ImmichClient, limit: Int64) async throws -> Self {
        var request: URLRequest
        switch item.quality {
        case .poster, .thumbnail: request = client.thumbnailRequest(item.id, size: .thumbnail)
        case .preview: request = client.thumbnailRequest(item.id, size: .preview)
        case .full: request = client.thumbnailRequest(item.id, size: .fullsize)
        case .original: request = client.originalRequest(item.id)
        case .playback: request = try client.request("assets/\(item.id)/video/playback")
        }
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if !item.validator.isEmpty { request.setValue(item.validator, forHTTPHeaderField: "If-None-Match") }
        let bound = TransferByteLimit(limit)
        let (file, response): (URL, URLResponse)
        do { (file, response) = try await client.download(for: request, delegate: bound) }
        catch {
            if bound.exceeded.withLock({ $0 }) { throw TransferTooLarge(size: bound.observedLength.withLock { $0 }) }
            throw error
        }
        let staged = MediaDownload(file)
        defer { withExtendedLifetime(staged) {} }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 304, !item.validator.isEmpty { return Self(image: nil, validator: item.validator) }
        if http.statusCode == 401 { throw ImmichError.unauthorized(nil) }
        guard http.statusCode == 200 else { throw ImmichError.http(http.statusCode, nil) }
        let size = Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        guard size <= limit else { throw TransferTooLarge(size: size) }
        guard let mime = http.mimeType, size > 0, http.expectedContentLength < 0 || http.expectedContentLength == size,
              let url = http.url else { throw URLError(.badServerResponse) }
        let validator = http.value(forHTTPHeaderField: "ETag") ?? ""
        let delivered = try MediaQuality.deliveredQuality(item.quality, finalURL: url)
        if item.movie {
            guard let type = UTType(mimeType: mime), type.conforms(to: .movie),
                  let ext = type.preferredFilenameExtension else { throw URLError(.cannotDecodeContentData) }
            let movie = MediaDownload(file.appendingPathExtension(ext))
            try FileManager.default.moveItem(at: file, to: movie.url)
            let asset = AVURLAsset(url: movie.url, options: [
                AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)
            ])
            guard try await asset.load(.isPlayable), try await !asset.loadTracks(withMediaType: .video).isEmpty
            else { throw URLError(.cannotDecodeContentData) }
            let payload = try MediaImage(movie: movie, bytes: size, suffix: "." + ext, delivered: delivered)
            return Self(image: payload, validator: validator)
        }
        guard mime.hasPrefix("image/") || mime == "application/octet-stream" else { throw URLError(.cannotDecodeContentData) }
        let payload = try MediaImage(Data(contentsOf: file, options: .mappedIfSafe), download: staged, delivered: delivered)
        return Self(image: payload, validator: validator)
    }
}

/// Share one observation per visible asset across windows and transition snapshots.
/// Batch metadata reads without decoding media or invalidating unrelated thumbnails.
@MainActor final class MediaIndicators {
    @MainActor @Observable final class Item {
        fileprivate(set) var quality: MediaQuality?
        @ObservationIgnored fileprivate var references = 0
    }

    private let store: LibraryIndexStore
    private var visible: [String: Item] = [:]
    private var pending: Set<String> = []
    private var worker: Task<Void, Never>?

    init(store: LibraryIndexStore) { self.store = store }

    func attach(_ id: String) -> Item {
        let item = visible[id] ?? Item()
        item.references += 1
        visible[id] = item
        if item.references == 1 { refresh(id) }
        return item
    }

    func detach(_ id: String) {
        guard let item = visible[id] else { return }
        item.references -= 1
        if item.references == 0 {
            visible[id] = nil
            pending.remove(id)
        }
    }

    func refresh(_ id: String? = nil) {
        if let id {
            guard visible[id] != nil else { return }
            pending.insert(id)
        } else {
            pending.formUnion(visible.keys)
        }
        guard worker == nil, !pending.isEmpty else { return }
        worker = Task {
            defer { worker = nil }
            while !pending.isEmpty {
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                let batch = pending
                pending.removeAll()
                let hits = try? await store.offlineQualities(Array(batch))
                for id in batch where !pending.contains(id) {
                    visible[id]?.quality = hits?[id]
                }
            }
        }
    }

    func stop() {
        worker?.cancel()
        pending.removeAll()
        for item in visible.values { item.quality = nil }
        visible.removeAll()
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
    private(set) var selection: MediaSelection
    private(set) var resetting = false
    @ObservationIgnored private var selectionRevision = 0
    @ObservationIgnored private var retryFallbacks = false
    private(set) var lastSync: Date?
    private let store: LibraryIndexStore
    private let prefix: String
    private let client: ImmichClient
    private let defaults: UserDefaults
    nonisolated let reader: MediaReader
    let indicators: MediaIndicators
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
    @ObservationIgnored private var transfers: [String: (video: Bool, small: Bool, task: Task<MediaResponse, Error>)] = [:]
    @ObservationIgnored private weak var services: AccountServices?

    init(store: LibraryIndexStore, client: ImmichClient, defaults: UserDefaults = .standard) {
        self.store = store
        self.client = client
        indicators = MediaIndicators(store: store)
        reader = MediaReader(store: store) { [indicators] id in
            Task { @MainActor in indicators.refresh(id) }
        }
        self.defaults = defaults
        let key = "media.\(store.mediaDirectory.lastPathComponent)."
        prefix = key
        let photo = defaults.string(forKey: key + "photo")
        let video = defaults.string(forKey: key + "video")
        selection = MediaSelection(photo: MediaQuality.photos.first { $0.name == photo } ?? .thumbnail,
                                   video: MediaQuality.videos.first { $0.name == video } ?? .poster)
        enabled = defaults.bool(forKey: key + "enabled")
        paused = defaults.bool(forKey: key + "paused")
        lastSync = defaults.object(forKey: key + "lastSync") as? Date
        let saved = defaults.object(forKey: key + "limit") as? Int ?? 5
        limitGB = (0...1_000_000).contains(saved) ? saved : 5
        phase = !enabled ? .off : paused ? .paused : .waiting
    }

    private let localPipelines = NSHashTable<ImagePipeline>.weakObjects()

    func registerLocalPipeline(_ pipeline: ImagePipeline) { localPipelines.add(pipeline) }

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
        indicators.stop()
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
        for transfer in transfers.values { transfer.task.cancel() }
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

    func changeQuality(_ quality: MediaQuality, video: Bool) async {
        guard !stopped, !resetting, phase != .clearing,
              (video ? MediaQuality.videos : MediaQuality.photos).contains(quality),
              quality != (video ? selection.video : selection.photo) else { return }
        resetting = true
        selectionRevision += 1
        for transfer in transfers.values where transfer.video == video { transfer.task.cancel() }
        do {
            let ids = try await store.resetMedia(video: video)
            #if DEBUG
            if Self.traceMedia {
                if video { videoResets += 1 } else { photoResets += 1 }
            }
            #endif
            if video { selection.video = quality } else { selection.photo = quality }
            defaults.set(quality.name, forKey: prefix + (video ? "video" : "photo"))
            defaults.removeObject(forKey: prefix + "lastSync")
            defaults.removeObject(forKey: prefix + "boundary")
            lastSync = nil
            if let pipeline = services?.pipeline { await pipeline.evictDecoded(ids: ids) }
            for pipeline in localPipelines.allObjects { await pipeline.evictDecoded(ids: ids) }
            await refreshUsage()
            resetting = false
            if run == nil { sync() } else { requested = true }
        } catch {
            resetting = false
            LibraryIndexLog.event("media quality reset=failed", issue: true)
            phase = .failed
        }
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
    private static let traceMedia = ProcessInfo.processInfo.environment["MIMICH_TRACE_MEDIA"] == "1"
    @ObservationIgnored private var photoResets = 0
    @ObservationIgnored private var videoResets = 0
    @ObservationIgnored private var evictedFiles = 0
    @ObservationIgnored private var evictedBytes: Int64 = 0

    var diagnosticSummary: String {
        func estimate(_ bytes: Int64?) -> String { bytes.map(String.init) ?? "pending" }
        return """
        media sync status=\(phase) enabled=\(enabled) paused=\(paused) quality=\(selection.photo.name)/\(selection.video.name)
        media coverage photos=\(usage.photos)/\(usage.eligiblePhotos) videos=\(usage.videos)/\(usage.eligibleVideos) fallbacks=\(usage.fallbacks)
        media estimates photoBytesPer1000=\(estimate(usage.thumbnails.estimate(for: 1000))) videoBytesPer100=\(estimate(usage.posters.estimate(for: 100))) libraryBytes=\(estimate(usage.estimatedTotal))
        media storage bytes=\(usage.bytes) limitGB=\(limitGB == 0 ? "unlimited" : String(limitGB)) remainingBytes=\(usage.remaining(limit: limit)) availableBytes=\(usage.allowance(limit: limit))
        media session photoResets=\(photoResets) videoResets=\(videoResets) evictedFiles=\(evictedFiles) evictedBytes=\(evictedBytes)
        """
    }
    #endif

    func refreshUsage() async {
        indicators.refresh()
        if let result = try? await store.mediaUsage(selection: selection), !Task.isCancelled, !stopped { usage = result }
    }

    @ObservationIgnored private var tiles: [String: [CheckedContinuation<Void, Never>]] = [:]

    private func releaseTiles(_ id: String? = nil) {
        for key in id.map({ [$0] }) ?? Array(tiles.keys) {
            tiles.removeValue(forKey: key)?.forEach { $0.resume() }
        }
    }

    func localThumbnail(_ id: String) async -> Data? { await localImage(id)?.data }

    func localImage(_ id: String) async -> MediaArtwork? {
        guard !stopped, !Task.isCancelled else { return nil }
        // A visible tile can join a thumbnail or poster download, but should never wait for a large file.
        if transfers["0" + id]?.small == true {
            if let existing = await reader.image(id) { return stopped || Task.isCancelled ? nil : existing }
            if transfers["0" + id]?.small == true, !Task.isCancelled {
                await withCheckedContinuation { tiles[id, default: []].append($0) }
            }
        }
        let data = await reader.image(id)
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
        indicators.refresh()
        if run != nil { requested = true }
        else if retry == nil { sync() }
    }

    func connectionRestored() {
        if phase == .waiting, path == .ready { sync() }
    }

    func sync(retryFallbacks: Bool = false) {
        guard enabled, !paused, !stopped, run == nil, !resetting else { return }
        self.retryFallbacks = retryFallbacks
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
                if !usage.completeIndex || usage.fallbacks > 0 { outcome = .incomplete }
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
            for item in removed { indicators.refresh(item.id) }
            try Task.checkCancellation()
            if budget == .max, !removed.isEmpty { services?.pipeline.evict(ids: removed.map(\.id)) }
            // The last eviction is the newest file outside the budget. Remember its exact
            // size so even the first pass after lowering a limit can skip it.
            if let last = removed.last, last.bytes > 0 {
                defaults.set(["id": last.id, "version": last.version, "size": last.bytes, "role": last.role], forKey: prefix + "boundary")
            }
            for item in removed {
                freed += item.bytes
                #if DEBUG
                // Removed assets have zero budget cost. Count only storage-limit evictions.
                if Self.traceMedia, item.bytes > 0 {
                    evictedFiles += 1
                    evictedBytes += item.bytes
                }
                #endif
            }
            if removed.count < 128 { return freed }
        }
    }

    private func pass(_ source: ImmichClient) async throws -> Phase {
        let revision = selectionRevision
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
        let initial = try await store.mediaUsage(selection: selection)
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
                for transfer in transfers.values { transfer.task.cancel() }
                transfers.removeAll()
                releaseTiles()
            }
        }
        while true {
            try Task.checkCancellation()
            guard revision == selectionRevision else { return .incomplete }
            let page = try await store.mediaPage(after: cursor, selection: selection, retryFallbacks: retryFallbacks)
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
                guard revision == selectionRevision else { return .incomplete }
                // Larger files use a single bounded download. Keep the two-slot fast path for thumbnails.
                let small = page[start..<min(start + 2, page.count)].allSatisfy { $0.quality.small }
                let width = small && remaining >= 2 * MediaBudget.maxFile ? 2 : 1
                let pair = page[start..<min(start + width, page.count)]
                start += pair.count
                var allowance = remaining
                var pending: [MediaCandidate] = []
                for item in pair {
                    guard allowance > 0, item.bytes <= allowance else { break }
                    if item.needsTransfer {
                        if let boundary = defaults.dictionary(forKey: prefix + "boundary"),
                           boundary["role"] as? String == item.role,
                           boundary["id"] as? String == item.id, boundary["version"] as? String == item.version,
                           let size = boundary["size"] as? Int64, size > allowance { break }
                        pending.append(item)
                    }
                    allowance -= item.bytes
                }
                if !pending.isEmpty {
                    let capacity = try await store.mediaCapacity()
                    try Task.checkCancellation()
                    guard revision == selectionRevision else { return .incomplete }
                    let bound = small ? MediaBudget.maxFile : min(remaining, capacity.available)
                    guard bound > 0, capacity.available >= Int64(pending.count) * bound else { return .lowSpace }
                    phase = .caching
                    for item in pending {
                        let task = Task(priority: .background) { try await MediaResponse.fetch(item, client: source, limit: bound) }
                        transfers[item.transferKey] = (item.video, item.quality.small, task)
                    }
                }
                for item in pair {
                    try Task.checkCancellation()
                    if !item.needsTransfer {
                        guard remaining >= item.bytes else { return budgetOutcome }
                        remaining -= item.bytes
                        continue
                    }
                    guard let transfer = transfers[item.transferKey]?.task else { return budgetOutcome }
                    defer {
                        if !Task.isCancelled {
                            transfers[item.transferKey] = nil
                            releaseTiles(item.id)
                        }
                    }
                    let response: MediaResponse
                    do { response = try await transfer.value }
                    catch {
                        try Task.checkCancellation()
                        if revision != selectionRevision { continue }
                        if let excess = error as? TransferTooLarge, !item.quality.small {
                            guard excess.size > remaining else { return .lowSpace }
                            defaults.set(["id": item.id, "version": item.version, "role": item.role, "size": excess.size],
                                         forKey: prefix + "boundary")
                            return budgetOutcome
                        }
                        if ImmichClient.permitsOffline(error) { throw error }
                        if case ImmichError.unauthorized = error { throw error }
                        // A missing or damaged rendition must never starve older assets.
                        if case let ImmichError.http(status, _) = error, status == 429 || status >= 500 { throw error }
                        failures += 1
                        remaining -= item.bytes
                        continue
                    }
                    try Task.checkCancellation()
                    let bytes = response.image?.bytes ?? item.bytes
                    guard remaining >= bytes else {
                        defaults.set(["id": item.id, "version": item.version, "role": item.role, "size": bytes], forKey: prefix + "boundary")
                        return budgetOutcome
                    }
                    let ticket = lease
                    let published = try await store.publishMedia(item, image: response.image, validator: response.validator, lease: ticket)
                    if published, response.image != nil { indicators.refresh(item.id) }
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
