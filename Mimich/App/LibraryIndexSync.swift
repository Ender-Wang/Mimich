import Foundation
import Observation

/// One metadata pass per account, independent of window lifetimes, grid filters and media downloads.
@MainActor @Observable
final class LibraryIndexSync {
    enum Phase { case idle, checking, indexing, paused, current, incomplete, failed }
    enum Indicator { case waiting, progress, paused, warning, complete }

    private(set) var phase: Phase = .idle
    private(set) var coverage = LibraryIndexStore.Coverage()
    private(set) var total: Int?
    private(set) var skipped = 0
    private(set) var albumsIndexed = 0
    private(set) var albumsTotal = 0
    private(set) var collectionFailures = 0

    private let store: LibraryIndexStore
    private let owner: String
    private let client: ImmichClient
    @ObservationIgnored private weak var services: AccountServices?
    @ObservationIgnored private var lease: IndexLease?
    @ObservationIgnored private(set) var task: Task<Void, Never>?

    init(store: LibraryIndexStore, owner: String, client: ImmichClient) {
        self.store = store
        self.owner = owner
        self.client = client
    }

    var active: Bool { phase == .checking || phase == .indexing }
    var indicator: Indicator {
        switch phase {
        case .idle: .waiting
        case .checking, .indexing: .progress
        case .paused: .paused
        case .incomplete, .failed: .warning
        case .current: .complete
        }
    }

    func start(services: AccountServices, lease: IndexLease) {
        // Register even during a mutation. The next valid lease will restart the work.
        guard self.services == nil else { return }
        self.services = services
        restart(lease)
    }

    func suspend() {
        task?.cancel()
        task = nil
        lease = nil
    }

    func restart(_ lease: IndexLease) {
        guard services != nil, lease.valid else { return }
        suspend()
        self.lease = lease
        if UserDefaults.standard.bool(forKey: store.pauseKey) {
            phase = .paused
            task = Task {
                if let snapshot = try? await store.coverage(), !Task.isCancelled { coverage = snapshot }
            }
        } else {
            sync()
        }
    }

    func pause() {
        guard active else { return }
        UserDefaults.standard.set(true, forKey: store.pauseKey)
        task?.cancel()
        task = nil
        phase = .paused
        LibraryIndexLog.event("background phase=paused")
    }

    func sync(recheckAll: Bool = false) {
        guard let lease, lease.valid else { return }
        UserDefaults.standard.removeObject(forKey: store.pauseKey)
        task?.cancel()
        phase = .checking
        skipped = 0
        albumsIndexed = 0
        albumsTotal = 0
        collectionFailures = 0
        total = nil
        task = Task(priority: .utility) {
            do {
                try await run(lease, recheckAll: recheckAll)
            } catch {
                guard !Task.isCancelled, lease.valid else { return }
                phase = .failed
                LibraryIndexLog.event("background phase=failed")
                services?.handle(error)
            }
            if !Task.isCancelled { task = nil }
        }
    }

    private func snapshot() async throws {
        let saved = try await store.coverage()
        try Task.checkCancellation()
        coverage = saved
    }

    /// Each feature has its own capabilities and checkpoint. An unsupported collection must
    /// never discard the successfully indexed timeline or prevent the other collections from syncing.
    private func syncCollections(_ services: AccountServices, lease: IndexLease, force: Bool) async {
        if let bootstrap = services.bootstrapTask {
            await bootstrap.value
            guard lease.valid, !Task.isCancelled else { return }
            if force || services.albumsLoadError != nil { await services.reloadAlbums() }
            guard lease.valid, !Task.isCancelled else { return }
            if force || !services.exploreTagsLoaded { await services.loadExploreTags(refresh: true) }
            guard lease.valid, !Task.isCancelled else { return }
            if services.albumsLoadError != nil { collectionFailures += 1 }
            if !services.exploreTagsLoaded { collectionFailures += 1 }
        }
        guard lease.valid, !Task.isCancelled else { return }
        func attempt(_ work: () async throws -> Void) async {
            guard lease.valid, !Task.isCancelled else { return }
            do { try await work() }
            catch {
                guard lease.valid, !Task.isCancelled else { return }
                collectionFailures += 1
                services.handle(error)
            }
        }
        let albums = services.albums.filter { !$0.shared && ($0.albumOwner?.id ?? $0.ownerId) == owner }
        albumsTotal = albums.count
        for album in albums {
            guard lease.valid, !Task.isCancelled else { return }
            await attempt {
                let key = IndexedCollection.key(album.id)
                let revision = IndexedCollection.revision(album)
                if !force, album.updatedAt != nil,
                   let existing = try? await store.cached(IndexedCollection.self, kind: .collection, key: key, lease: lease),
                   existing.revision == revision {
                    albumsIndexed += 1
                    return
                }
                let query = TimelineQuery(visibility: nil, albumId: album.id)
                let directory = try await client.albumTimeBuckets(query, order: "desc")
                var result = IndexedCollection(revision: revision)
                var seen = Set<String>()
                for bucket in directory {
                    try Task.checkCancellation()
                    let columns = try await client.albumTimeBucket(bucket.timeBucket, query, order: "desc")
                    let month = try await LibraryIndex.Month.decode(columns, key: bucket.timeBucket, owner: owner)
                    guard month.count == bucket.count, result.months[bucket.timeBucket] == nil else {
                        throw URLError(.cannotParseResponse)
                    }
                    result.months[bucket.timeBucket] = month.items.compactMap { item in
                        guard item.ownerId == owner, item.visibility == "timeline", !services.hiddenAssetIDs.contains(item.id),
                              seen.insert(item.id).inserted else { return nil }
                        return item.id
                    }
                }
                guard services.albums.contains(where: { $0.id == album.id && !$0.shared && IndexedCollection.revision($0) == revision })
                else { return }
                try await store.save(result, kind: .collection, key: key, lease: lease)
                albumsIndexed += 1
            }
        }
        if services.features.facialRecognition {
            await attempt {
                var page = 1
                var people: [Person] = []
                var seen = Set<String>()
                while true {
                    try Task.checkCancellation()
                    let batch = try await client.people(page: page)
                    let fresh = batch.people.filter { seen.insert($0.id).inserted }
                    people += fresh.filter { !$0.isHidden }
                    guard batch.hasNextPage ?? (page * 500 < batch.total) else { break }
                    guard !fresh.isEmpty else { throw URLError(.cannotParseResponse) }
                    page += 1
                }
                try await store.save(people, kind: .people, lease: lease)
                LibraryIndexLog.event("collections people=\(people.count)")
            }
        }
        if services.explorePreferences?.folders?.enabled == true {
            await attempt {
                let paths = try await client.explorePaths()
                try await store.save(paths, kind: .folders, lease: lease)
                LibraryIndexLog.event("collections folders=\(paths.count)")
            }
        }
        if services.explorePreferences?.memories?.enabled == true {
            await attempt {
                let batch = try await client.exploreMemories(page: 1, scope: .all)
                let cards = batch.compactMap { IndexedMemory($0, owner: owner, hidden: services.hiddenAssetIDs) }
                try await store.save(cards, kind: .memories, key: "all", lease: lease)
                LibraryIndexLog.event("collections memoryPreviews=\(cards.count)")
            }
        }
        LibraryIndexLog.event("collections albums=\(albumsIndexed) total=\(albumsTotal) failures=\(collectionFailures)")
    }

    /// Publish only complete search results. Interruption or a failed page leaves the
    /// previous snapshot usable. SQLite intersects matches with the owned timeline.
    private func syncCameraInfo(_ lease: IndexLease, version: ServerVersion?) async throws {
        guard let scan = try await store.cameraScan(lease: lease) else {
            LibraryIndexLog.camera("result=reused")
            return
        }
        var created: Range<Date>?
        if case .uploads(let range) = scan { created = range }
        LibraryIndexLog.camera("phase=checking incremental=\(created != nil)")
        var matches = Set<String>()
        var page: ImmichClient.SearchPage? = total == 0 ? nil : .init(page: 1)
        var requested = Set<ImmichClient.SearchPage>()
        while let current = page {
            try Task.checkCancellation()
            guard requested.insert(current).inserted else { throw URLError(.cannotParseResponse) }
            let batch = try await client.searchRecentCameraAssets(page: current, created: created, serverVersion: version)
            for asset in batch.items where (asset.ownerId == nil || asset.ownerId == owner)
                && (asset.visibility == nil || asset.visibility == "timeline") {
                matches.insert(asset.id)
            }
            page = batch.followingPage
            if requested.count.isMultiple(of: 20) {
                LibraryIndexLog.camera("phase=checking pages=\(requested.count) matches=\(matches.count)")
            }
        }
        try await store.saveCameraMatches(matches, scan: scan, lease: lease)
        LibraryIndexLog.camera("result=saved matches=\(matches.count) incremental=\(created != nil)")
    }

    private func run(_ lease: IndexLease, recheckAll: Bool) async throws {
        LibraryIndexLog.event("background phase=checking")
        if recheckAll { try await store.requestFullCheck(lease: lease) }
        try await snapshot()
        // A partner-inclusive grid or a stack cover cannot establish complete ownership or counts.
        let query = TimelineQuery(withPartners: false, withStacked: false, withCoordinates: true)
        let buckets = try await client.timeBuckets(query)
        try Task.checkCancellation()
        var directory: [String: Int] = [:]
        var count = 0
        for bucket in buckets {
            guard !bucket.timeBucket.isEmpty, bucket.count >= 0, bucket.count <= Int.max - count,
                  directory[bucket.timeBucket] == nil else { throw URLError(.cannotParseResponse) }
            directory[bucket.timeBucket] = bucket.count
            count += bucket.count
        }
        total = count
        try await store.publish(.library, units: [], directory: directory.filter { $0.value > 0 }, lease: lease)
        try await snapshot()
        let months = buckets.filter { $0.count > 0 }
        let cutoff = Date().addingTimeInterval(-86400)
        let recent = Set(months.prefix(2).map(\.timeBucket))
        let pending = months.filter { bucket in
            coverage.counts[bucket.timeBucket] != bucket.count ||
                recent.contains(bucket.timeBucket) || (coverage.checked[bucket.timeBucket] ?? .distantPast) < cutoff
        }
        // Finish missing history before rechecking same-count older months. Each commit is a checkpoint.
        let missing = pending.filter { coverage.checked[$0.timeBucket] == nil }
        let rechecks = pending.filter { coverage.checked[$0.timeBucket] != nil }
        LibraryIndexLog.event("background total=\(count) months=\(months.count) missing=\(missing.count) rechecking=\(rechecks.count)")
        var checkedThisPass = 0
        for bucket in missing + rechecks {
            try Task.checkCancellation()
            phase = coverage.assets < count ? .indexing : .checking
            let key = bucket.timeBucket
            let columns = try await client.timeBucket(key, query)
            try Task.checkCancellation()
            let month = try await LibraryIndex.Month.decode(columns, key: key, owner: owner)
            try Task.checkCancellation()
            guard let services, lease.valid else { throw CancellationError() }
            let unit: LibraryIndexStore.Unit
            // An inconsistent summary cannot retire previously accepted data.
            guard month.count == bucket.count else { throw URLError(.cannotParseResponse) }
            if month.items.contains(where: { services.hiddenAssetIDs.contains($0.id) }) {
                unit = .init(key: key, rows: nil)
            } else {
                unit = month.unit
            }
            try await store.publish(.library, units: [unit], lease: lease)
            try await snapshot()
            if unit.rows == nil { skipped += 1 }
            checkedThisPass += 1
            if checkedThisPass.isMultiple(of: 25) || checkedThisPass == pending.count {
                LibraryIndexLog.event("background processedMonths=\(checkedThisPass)/\(pending.count) indexedAssets=\(coverage.assets)/\(count) skipped=\(skipped)")
            }
            await Task.yield()
        }
        try Task.checkCancellation()
        skipped = coverage.knownMonths - coverage.checked.count
        if skipped == 0, coverage.assets == count {
            // Stack membership is independent of month counts. Preserve the previous mapping on failure.
            let stacks: [AssetsStack] = try await client.get("stacks")
            try Task.checkCancellation()
            guard let services, lease.valid else { throw CancellationError() }
            let hidden = services.hiddenAssetIDs
            let groups = try stacks.compactMap { stack -> LibraryIndexStore.Stack? in
                let members = stack.assets.filter {
                    $0.ownerId == owner && !$0.isTrashed && $0.visibility == "timeline" && !hidden.contains($0.id)
                }.map(\.id)
                guard !members.isEmpty else { return nil }
                guard members.contains(stack.primaryAssetId) else { throw URLError(.cannotParseResponse) }
                return .init(cover: stack.primaryAssetId, members: members)
            }
            try await store.replaceStacks(groups, lease: lease)
            phase = .checking
            do {
                try await syncCameraInfo(lease, version: services.version)
            } catch {
                try Task.checkCancellation()
                guard lease.valid else { throw CancellationError() }
                collectionFailures += 1
                LibraryIndexLog.camera("result=failed")
                services.handle(error)
            }
            await syncCollections(services, lease: lease, force: recheckAll)
            try Task.checkCancellation()
            let saved = try await store.finishSync(lease: lease)
            try Task.checkCancellation()
            coverage = saved
            phase = collectionFailures == 0 ? .current : .incomplete
        } else {
            phase = .incomplete
        }
        LibraryIndexLog.event("background phase=\(phase) assets=\(coverage.assets) total=\(count) skipped=\(skipped) " +
            "photos=\(coverage.assets - coverage.videos) videos=\(coverage.videos) " +
            "takenMonths=\(coverage.checked.count)/\(coverage.knownMonths) addedMonths=\(coverage.uploadMonths) " +
            "locations=\(coverage.locations) stacks=\(coverage.stacks) processedMonths=\(checkedThisPass) reusedMonths=\(months.count - pending.count)")
    }
}
