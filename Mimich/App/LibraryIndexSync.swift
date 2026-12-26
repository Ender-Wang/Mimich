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
    private(set) var cardsTotal = 0
    private(set) var cardsCompleted = 0
    private(set) var accepted: Set<LibraryCard> = []
    private(set) var checkingCard: LibraryCard?
    private(set) var failedCards: Set<LibraryCard> = []
    private(set) var publication = 0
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
        accepted.removeAll()
        checkingCard = nil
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
        checkingCard = nil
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
        cardsTotal = 0
        cardsCompleted = 0
        failedCards.removeAll()
        checkingCard = nil
        collectionFailures = 0
        total = nil
        task = Task(priority: .utility) {
            do {
                try await run(lease, recheckAll: recheckAll)
            } catch {
                guard !Task.isCancelled, lease.valid else { return }
                phase = .failed
                checkingCard = nil
                LibraryIndexLog.event("background phase=failed", issue: true)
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

    private func syncCollections(_ services: AccountServices, lease: IndexLease, force: Bool) async throws {
        if let bootstrap = services.bootstrapTask {
            await bootstrap.value
            try Task.checkCancellation()
            if force || services.albumsLoadError != nil { await services.reloadAlbums() }
            try Task.checkCancellation()
            if force || !services.exploreTagsLoaded { await services.loadExploreTags(refresh: true) }
            try Task.checkCancellation()
            if force || !services.sharing.data.finished || services.sharing.backgroundError != nil {
                await services.sharing.reload()
            }
        }
        try Task.checkCancellation()
        guard lease.valid else { throw CancellationError() }
        if services.bootstrapTask != nil, !services.exploreTagsLoaded, !services.exploreTagsEnabled {
            collectionFailures += 1
            LibraryIndexLog.event("collections preferences=unavailable", issue: true)
        }
        let cards = LibraryCard.enabled(in: services)
        try await store.save(cards.map(\.rawValue), kind: .enabledCards, lease: lease)
        cardsTotal = cards.count
        accepted.formIntersection(cards)
        defer { if !Task.isCancelled { checkingCard = nil } }
        for card in cards {
            guard lease.valid, !Task.isCancelled else { throw CancellationError() }
            checkingCard = card
            do {
                let count = try await sync(card, services: services, lease: lease, force: force)
                guard lease.valid, !Task.isCancelled else { throw CancellationError() }
                accepted.insert(card)
                cardsCompleted += 1
                LibraryIndexLog.event("collections card=\(card.rawValue) count=\(count) completed=\(cardsCompleted)/\(cards.count)")
            } catch {
                guard lease.valid, !Task.isCancelled else { throw CancellationError() }
                accepted.remove(card)
                failedCards.insert(card)
                collectionFailures += 1
                LibraryIndexLog.event("collections card=\(card.rawValue) result=failed", issue: true)
                services.handle(error)
            }
        }
        publication += 1
        LibraryIndexLog.event("collections albums=\(albumsIndexed) total=\(albumsTotal) cards=\(cardsCompleted)/\(cards.count) failures=\(collectionFailures)")
    }

    private func sync(_ card: LibraryCard, services: AccountServices, lease: IndexLease, force: Bool) async throws -> Int {
        switch card {
        case .recentlyTaken:
            try await syncCameraInfo(lease, version: services.version)
            fallthrough
        case .favorites, .recentlyAdded:
            guard let query = card.selection(GridArrangement()),
                  let directory = try await store.localDirectory(query, lease: lease) else {
                throw URLError(.cannotParseResponse)
            }
            return directory.reduce(0) { $0 + $1.count }
        case .places: return coverage.locations
        case .albums: return try await syncAlbums(services, lease: lease, force: force)
        case .archive, .trash:
            return try await syncRestricted(card, services: services, lease: lease, force: force)
        case .people:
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
            return people.count
        case .folders:
            let paths = try await client.explorePaths()
            try await store.save(paths, kind: .folders, lease: lease)
            return paths.count
        case .tags:
            guard services.exploreTagsLoaded else { throw URLError(.cannotLoadFromNetwork) }
            try await store.save(services.exploreTags, kind: .tags, lease: lease)
            return services.exploreTags.count
        case .memories:
            var cards: [IndexedMemory] = []
            var page = 1
            var seen = Set<String>()
            while true {
                try Task.checkCancellation()
                let batch = try await client.exploreMemories(page: page, scope: .all)
                let fresh = batch.filter { seen.insert($0.id).inserted }
                cards += fresh.compactMap { IndexedMemory($0, owner: owner, hidden: services.hiddenAssetIDs) }
                if batch.count < MemoryScope.pageSize { break }
                guard !fresh.isEmpty else { throw URLError(.cannotParseResponse) }
                page += 1
            }
            // A short foreground page must never replace this complete snapshot.
            try await store.save(cards, kind: .memories, key: "complete", lease: lease)
            return cards.count
        case .partners, .sharedLinks:
            let error = card == .partners ? services.sharing.data.partnersLoadError : services.sharing.linksLoadError
            guard error == nil else { throw URLError(.cannotLoadFromNetwork) }
            let summaries = services.sharing.summaries(card)
            try await store.save(summaries, kind: card == .partners ? .partners : .sharedLinks, lease: lease)
            return summaries.count
        }
    }

    private func syncRestricted(_ card: LibraryCard, services: AccountServices, lease: IndexLease,
                                force: Bool) async throws -> Int {
        guard let query = card.restrictedQuery else { throw URLError(.badURL) }
        let buckets = try await client.timeBuckets(query)
        let saved = try await store.cached(IndexedCardTimeline.self, kind: .restrictedTimeline, key: card.rawValue,
                                           lease: lease) ?? IndexedCardTimeline()
        let plan = try saved.plan(buckets, force: force)
        var result = IndexedCardTimeline()
        result.cursor = plan.cursor
        var seen = Set<String>()
        for bucket in buckets {
            try Task.checkCancellation()
            let key = bucket.timeBucket
            var tiles = saved.months[key] ?? []
            if plan.refresh.contains(key) {
                let columns = try await client.timeBucket(key, query)
                guard columns.id.count == bucket.count, columns.ownerId?.count == bucket.count,
                      columns.visibility?.count == bucket.count else { throw URLError(.cannotParseResponse) }
                let items = try await LibraryIndex.Month.validatedItems(columns)
                tiles = items.compactMap { IndexedCardTimeline.Tile($0, card: card, owner: owner) }
            }
            result.counts[key] = bucket.count
            result.months[key] = tiles.filter { !services.hiddenAssetIDs.contains($0.id) && seen.insert($0.id).inserted }
        }
        try await store.save(result, kind: .restrictedTimeline, key: card.rawValue, lease: lease)
        LibraryIndexLog.event("collections card=\(card.rawValue) months=\(buckets.count) refreshed=\(plan.refresh.count)")
        return seen.count
    }

    private func syncAlbums(_ services: AccountServices, lease: IndexLease, force: Bool) async throws -> Int {
        guard services.albumsLoadError == nil else { throw URLError(.cannotLoadFromNetwork) }
        let albums = services.albums.filter { $0.shared || ($0.albumOwner?.id ?? $0.ownerId) == owner }
        albumsTotal = albums.count
        let shared = albums.filter(\.shared).map { IndexedShare(id: $0.id, title: $0.albumName) }
        try await store.save(shared, kind: .sharedAlbums, lease: lease)
        var failure: Error?
        for album in albums {
            guard lease.valid, !Task.isCancelled else { throw CancellationError() }
            do {
                let key = album.shared ? "shared:" + album.id : IndexedCollection.key(album.id)
                let revision = IndexedCollection.revision(album)
                if !force, album.updatedAt != nil,
                   let existing = try? await store.cached(IndexedCollection.self, kind: .collection, key: key, lease: lease),
                   existing.revision == revision {
                    albumsIndexed += 1
                    continue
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
                        guard item.visibility == "timeline", (album.shared || item.ownerId == owner),
                              !services.hiddenAssetIDs.contains(item.id), seen.insert(item.id).inserted else { return nil }
                        return item.id
                    }
                }
                guard services.albums.contains(where: {
                    $0.id == album.id && $0.shared == album.shared && IndexedCollection.revision($0) == revision
                }) else { throw CancellationError() }
                result.directory = result.months.mapValues(\.count)
                try await store.save(result, kind: .collection, key: key, lease: lease)
                albumsIndexed += 1
            } catch {
                try Task.checkCancellation()
                failure = error
            }
        }
        if let failure { throw failure }
        return albumsIndexed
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
            try await syncCollections(services, lease: lease, force: recheckAll)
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
            "locations=\(coverage.locations) stacks=\(coverage.stacks) processedMonths=\(checkedThisPass) reusedMonths=\(months.count - pending.count)", issue: phase == .incomplete)
    }
}
