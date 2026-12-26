import Foundation
import SQLite3

@main struct LibraryIndexChecks {
    typealias Unit = LibraryIndexStore.Unit

    static func asset(_ id: String, owner: String = "user") -> IndexedAsset {
        IndexedAsset(id: id, owner: owner, video: false, favorite: false, ratio: 2,
                     projection: "equirectangular", added: Date(timeIntervalSince1970: 10), serverRevision: "r1")
    }

    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let authorization = UUID()
        let store = LibraryIndexStore(authorization: authorization, account: "host|user", owner: "user", base: root)
        let lease = IndexLease()
        let months = ["2026-12": 1, "2026-11": 1]
        let first = Unit(key: "2026-12", rows: [asset("a")])
        let second = Unit(key: "2026-11", rows: [asset("b")])
        try await store.publish(.photos, units: [first, second], directory: months, lease: lease)
        let live = try await store.opening(.photos, lease: lease)
        precondition(live.count == 2 && live.allSatisfy(\.verified))
        // Recreate the pre-background coverage schema with both saved months still present.
        let catalog = root.appending(path: "Mimich/LibraryIndex/\(authorization.uuidString)/catalog.sqlite")
        var handle: OpaquePointer?
        precondition(sqlite3_open(catalog.path, &handle) == SQLITE_OK)
        let downgrade = "ALTER TABLE coverage DROP COLUMN videos; ALTER TABLE coverage DROP COLUMN checked; PRAGMA user_version=1"
        precondition(sqlite3_exec(handle, downgrade, nil, nil, nil) == SQLITE_OK)
        precondition(sqlite3_close(handle) == SQLITE_OK)
        let reopened = LibraryIndexStore(authorization: authorization, account: "host|user", owner: "user", base: root)
        let cold = try await reopened.opening(.photos, lease: IndexLease())
        precondition(cold.allSatisfy { !$0.verified } && cold.flatMap(\.rows) == [asset("a"), asset("b")])
        let other = LibraryIndexStore(authorization: UUID(), account: "other|user", owner: "user", base: root)
        try await other.publish(.photos, units: [Unit(key: "other", rows: [asset("a")])], lease: lease)
        let isolated = try await other.opening(.photos, lease: lease)
        precondition(isolated.map(\.key) == ["other"])

        // A duplicate arriving at the end of a rebuild must roll back the whole replacement.
        do {
            try await store.publish(.photos, units: [second, Unit(key: first.key, rows: second.rows)],
                                    directory: months, rebuilding: true, lease: lease)
            preconditionFailure("Duplicate membership")
        } catch {}
        let afterFailure = try await store.opening(.photos, lease: lease)
        precondition(afterFailure.flatMap(\.rows) == cold.flatMap(\.rows))
        var sparse = asset("b")
        sparse.added = nil
        sparse.serverRevision = nil
        sparse.projection = "unknown"
        try await store.publish(.photos, units: [Unit(key: first.key, rows: [sparse]), Unit(key: second.key, rows: first.rows)],
                                directory: months, lease: lease)
        let swap = try await store.opening(.photos, lease: lease)
        precondition(swap.flatMap(\.rows) == [asset("b"), asset("a")])
        try await store.publish(.photos, units: [second], lease: lease)
        let moved = try await store.opening(.photos, lease: lease)
        precondition(moved.isEmpty, "A move must leave a gap before the older month")
        try await store.publish(.photos, units: [first, second], directory: months, rebuilding: true, lease: lease)
        try await store.publish(.photos, units: [Unit(key: first.key, rows: nil)], lease: lease)
        let gap = try await store.opening(.photos, lease: lease)
        precondition(gap.isEmpty)
        let large = Unit(key: first.key, rows: (0..<801).map { asset(String($0)) })
        try await store.publish(.photos, units: [large], directory: [first.key: 801], lease: lease)
        let bounded = try await store.opening(.photos, lease: lease)
        precondition(bounded.isEmpty)
        let full = Unit(key: first.key, rows: (0..<500).map { asset(String($0)) })
        let newest = ContinuousClock.now
        try await store.publish(.photos, units: [full, second], started: newest, lease: lease)
        try await store.publish(.photos, units: [first], started: newest - .seconds(1), lease: lease)
        let exact = try await store.opening(.photos, lease: lease)
        precondition(exact.count == 1 && exact[0].rows == full.rows)
        try await store.publish(.photos, units: [first], directory: [first.key: 1], lease: lease)
        var video = asset("a")
        video.taken = Date(timeIntervalSince1970: 1_000)
        try await store.publish(.videos, units: [Unit(key: "first", rows: [video])], lease: lease)
        let photoRead = try await store.opening(.photos, lease: lease)
        let videoRead = try await store.opening(.videos, lease: lease)
        precondition(photoRead.flatMap(\.rows) == first.rows && videoRead.flatMap(\.rows) == [video])
        lease.cancel()
        try await store.invalidate(["a"])
        do {
            try await store.publish(.photos, units: [first], lease: lease)
            preconditionFailure("Stale writer")
        } catch is CancellationError {}
        let current = IndexLease()
        for feed in [LibraryIndexStore.Feed.photos, .videos] {
            let cleared = try await store.opening(feed, lease: current)
            precondition(cleared.isEmpty)
        }
        try await store.publish(.photos, units: [second], directory: [second.key: 1], lease: current)
        try await store.publish(.photos, units: [], directory: [:], lease: current)
        let empty = try await store.opening(.photos, lease: current)
        precondition(empty.isEmpty)
        try Data("unreadable".utf8).write(to: catalog)
        do {
            _ = try await store.opening(.photos, lease: current)
            preconditionFailure("Corrupt catalog was accepted")
        } catch {}
        try await store.publish(.photos, units: [first], lease: current)
        let repaired = try await store.opening(.photos, lease: current)
        precondition(repaired.flatMap(\.rows) == first.rows)
        try await store.retire()
        precondition(!FileManager.default.fileExists(atPath: catalog.deletingLastPathComponent().path))
        do {
            try await store.publish(.photos, units: [first], lease: current)
            preconditionFailure("Retired account")
        } catch is CancellationError {}
        print("Library index checks passed")
    }
}
