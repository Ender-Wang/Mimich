import Foundation
import Observation

/// One metadata pass per account, independent of window lifetimes, grid filters and media downloads.
@MainActor @Observable
final class LibraryIndexSync {
    enum Phase { case idle, checking, indexing, paused, current, incomplete, failed }
    enum Indicator { case progress, paused, warning, complete }

    private(set) var phase: Phase = .idle
    private(set) var coverage = LibraryIndexStore.Coverage()
    private(set) var total: Int?
    private(set) var skipped = 0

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
        case .idle, .checking, .indexing: .progress
        case .paused: .paused
        case .incomplete, .failed: .warning
        case .current: .complete
        }
    }

    func start(services: AccountServices, lease: IndexLease) {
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

    private func run(_ lease: IndexLease, recheckAll: Bool) async throws {
        LibraryIndexLog.event("background phase=checking")
        if recheckAll { try await store.requestFullCheck(lease: lease) }
        try await snapshot()
        // A partner-inclusive grid or a stack cover cannot establish complete ownership or counts.
        let query = TimelineQuery(withPartners: false, withStacked: false)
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
            recent.contains(bucket.timeBucket) || (coverage.checked[bucket.timeBucket] ?? .distantPast) < cutoff
        }
        // Finish missing history before rechecking same-count older months. Each commit is a checkpoint.
        let missing = pending.filter { coverage.checked[$0.timeBucket] == nil }
        let rechecks = pending.filter { coverage.checked[$0.timeBucket] != nil }
        LibraryIndexLog.event("background total=\(count) months=\(months.count) missing=\(missing.count) rechecking=\(rechecks.count)")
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
            if month.count != bucket.count || month.items.contains(where: { services.hiddenAssetIDs.contains($0.id) }) {
                unit = .init(key: key, rows: nil)
            } else {
                unit = month.unit
            }
            try await store.publish(.library, units: [unit], lease: lease)
            try await snapshot()
            if unit.rows == nil { skipped += 1 }
            await Task.yield()
        }
        try Task.checkCancellation()
        skipped = coverage.knownMonths - coverage.checked.count
        if skipped == 0, coverage.assets == count {
            let saved = try await store.finishSync(lease: lease)
            try Task.checkCancellation()
            coverage = saved
            phase = .current
        } else {
            phase = .incomplete
        }
        LibraryIndexLog.event("background phase=\(phase) assets=\(coverage.assets) total=\(count) skipped=\(skipped)")
    }
}
