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
        let catalog = root.appending(path: "Mimich/LibraryIndex/\(authorization.uuidString)/catalog.sqlite")
        var folder = catalog.deletingLastPathComponent()
        func isExcluded() throws -> Bool {
            try catalog.deletingLastPathComponent().resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
        }
        let initiallyExcluded = try isExcluded()
        precondition(initiallyExcluded)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = false
        try folder.setResourceValues(flags)
        let clearedFlag = try isExcluded()
        precondition(!clearedFlag)
        _ = try await store.coverage()
        let repairedFlag = try isExcluded()
        precondition(repairedFlag, "Reopening an existing catalog must restore missing backup exclusion")

        // Recreate the pre-background coverage schema with both saved months still present.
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
        let directory = [first.key: 801, second.key: 1, "2011-06": 5]
        try await store.publish(.photos, units: [large], directory: directory, lease: lease)
        let bounded = try await store.opening(.photos, lease: lease)
        precondition(bounded.isEmpty)
        let rail = try await store.railDirectory(.photos, lease: lease)
        precondition(rail.map(\.id) == [first.key, second.key, "2011-06"])
        let reverse = try await store.railDirectory(.photosOldest, lease: lease)
        precondition(reverse.map(\.id) == rail.map(\.id).reversed())
        let prefix = try await store.opening(.photos, lease: lease, allowLayoutPrefix: true)
        precondition(prefix.count == 1 && !prefix[0].verified && prefix[0].rows == Array(large.rows!.prefix(500)))
        for feed in [LibraryIndexStore.Feed.photosOldest, .added, .addedOldest] {
            try await store.publish(feed, units: [first, second], directory: months, lease: lease)
            let ordered = try await store.opening(feed, lease: IndexLease())
            let oldest = feed == .photosOldest || feed == .addedOldest
            precondition(ordered.map(\.key) == (oldest ? [second.key, first.key] : [first.key, second.key]))
            precondition(ordered.allSatisfy { !$0.verified })
            let restored = try await store.railDirectory(feed, lease: lease)
            precondition(restored.map(\.id) == ordered.map(\.key))
        }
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
        let videoMonths = try await store.railDirectory(.videos, lease: lease)
        precondition(videoMonths.isEmpty)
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
        // The owned projection can drive an unvisited range without ever saving a shared grid.
        var cover = asset("primary")
        cover.latitude = 31
        cover.longitude = 121
        cover.city = "Shanghai"
        var clip = asset("clip")
        clip = IndexedAsset(id: clip.id, owner: "user", video: true, favorite: true, ratio: 1,
                            projection: "flat", added: Date(timeIntervalSince1970: 0))
        let batch = Unit(key: first.key, rows: [cover, asset("secondary"), clip])
        try await store.publish(.library, units: [batch], directory: [first.key: 3], lease: current)
        let waiting = try await store.localDirectory(.init(), lease: current)
        precondition(waiting == nil)
        try await store.replaceStacks([.init(cover: cover.id, members: [cover.id, "secondary"])], lease: current)
        let local = try await reopened.localDirectory(.init(), lease: current)
        precondition(local?.count == 1 && local?.first?.count == 2)
        let page = try await store.localRows(.init(), month: first.key, limit: 1, lease: current)
        precondition(page.first?.id == cover.id && page.first?.stackCount == 2)
        let following = try await store.localRows(.init(), month: first.key, offset: 1, lease: current)
        precondition(following.map(\.id) == ["clip"])
        let oldest = try await store.localRows(.init(feed: .photosOldest), month: first.key, lease: current)
        precondition(oldest.map(\.id) == ["clip", cover.id])
        let byUpload = try await store.localRows(.init(feed: .added), month: "1970-01-01", lease: current)
        precondition(byUpload.map(\.id) == [cover.id, "clip"])
        try await checkMembership(store, reopened: reopened, lease: current, month: first.key)
        let onlyVideos = try await store.localRows(.init(favorites: true, videos: true, missingLocation: true),
                                                    month: first.key, lease: current)
        precondition(onlyVideos.map(\.id) == ["clip"])
        let camera = LibraryIndexStore.Selection(camera: true)
        let unscanned = try await store.localDirectory(camera, lease: current)
        precondition(unscanned == nil)
        let cameraDetail = ["exif": ["model": "Camera"]]
        let plainDetail = ["exif": ["make": " \n"]]
        try await store.saveDetails(["primary": cameraDetail, "secondary": cameraDetail,
                                     "outside": cameraDetail, "clip": plainDetail], lease: current)
        let covered = try await reopened.coverage()
        precondition(covered.assets == 3 && covered.details == 3)
        let cachedCamera = try await reopened.localRows(camera, month: first.key, lease: current)
        precondition(cachedCamera.map(\.id) == ["primary"])
        let cameraVideos = try await store.localDirectory(.init(camera: true, videos: true), lease: current)
        precondition(cameraVideos?.isEmpty == true)
        try await store.updateFavorites(["primary"], value: true)
        let favorites = try await reopened.localRows(.init(favorites: true, videos: false), month: first.key, lease: current)
        precondition(favorites.map(\.id) == ["primary"] && favorites[0].favorite)
        try await store.updateFavorites(["primary"], value: false)
        let unfavorited = try await store.localRows(.init(favorites: true, videos: false), month: first.key, lease: current)
        precondition(unfavorited.isEmpty)
        let revoked = IndexLease()
        revoked.cancel()
        do {
            try await store.saveDetails(["primary": plainDetail], lease: revoked)
            preconditionFailure("A revoked camera scan committed")
        } catch is CancellationError {}
        let retainedCamera = try await store.localDirectory(camera, lease: current)
        precondition(retainedCamera?.first?.count == 1)
        let extra = Unit(key: second.key, rows: [asset("camera-new")])
        try await store.publish(.library, units: [extra], lease: current)
        let pending = try await reopened.pendingDetails()
        precondition(pending.map(\.id) == ["camera-new"])
        try await store.saveDetails(["camera-new": cameraDetail], lease: current)
        var edited = asset("camera-new")
        edited.taken = Date(timeIntervalSince1970: 1234)
        let editedMonth = Unit(key: second.key, rows: [edited])
        try await store.publish(.library, units: [editedMonth], lease: current)
        let changed = try await reopened.pendingDetails()
        precondition(changed.map(\.id) == ["camera-new"])
        try await store.saveDetails(["camera-new": plainDetail], versions: ["camera-new": pending[0].version], lease: current)
        let outstanding = try await store.pendingDetails()
        precondition(outstanding.count == 1, "A stale response cannot complete a changed asset")
        try await store.saveDetails(["camera-new": cameraDetail], lease: current)
        try await store.publish(.library, units: [editedMonth], refreshDetails: true, lease: current)
        let rotated = try await store.pendingDetails()
        precondition(rotated.map(\.id) == ["camera-new"])
        try await store.requestFullCheck(lease: current)
        let dueDetails = try await store.pendingDetails()
        precondition(dueDetails.count == 4)
        let previous = try await reopened.cached([String: [String: String]].self, kind: .detail, key: "primary", lease: current)
        precondition(previous == cameraDetail)
        var rotation = LibraryIndexStore.Coverage()
        let now = Date(timeIntervalSince1970: 1_000_000)
        let rotationMonths = ["recent", "next", "older", "oldest", "last", "fresh"]
        rotation.checked = ["recent": .init(timeIntervalSince1970: 1), "older": .init(timeIntervalSince1970: 3),
                            "oldest": .init(timeIntervalSince1970: 2), "last": .init(timeIntervalSince1970: 4), "fresh": now]
        precondition(rotation.historicalChecks(rotationMonths, now: now) == ["older", "oldest"])
        rotation.checked["older"] = now
        rotation.checked["oldest"] = now
        precondition(rotation.historicalChecks(rotationMonths, now: now) == ["last"])
        let additional = try await reopened.localRows(camera, month: second.key, lease: current)
        precondition(additional.map(\.id) == ["camera-new"])
        try await store.publish(.library, units: [], directory: [first.key: 3], lease: current)
        let pruned = try await store.finishSync(lease: current)
        precondition(pruned.assets == 3 && pruned.details == 3)
        try await store.publish(.library, units: [extra], lease: current)
        let returned = try await store.cached([String: [String: String]].self, kind: .detail, key: "camera-new", lease: current)
        precondition(returned == nil, "Removed metadata must not reappear on reimport")
        let positions = try await store.locations(favorites: false, lease: current)
        precondition(positions.count == 1 && positions.first?.city == "Shanghai")
        precondition(sqlite3_open(catalog.path, &handle) == SQLITE_OK)
        let seedPlaces = """
            WITH RECURSIVE keys(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM keys WHERE i<10000)
            INSERT INTO metadata SELECT 'place','old-'||i,'"saved"',unixepoch()+86400+i FROM keys
            """
        precondition(sqlite3_exec(handle, seedPlaces, nil, nil, nil) == SQLITE_OK)
        precondition(sqlite3_close(handle) == SQLITE_OK)
        try await store.save("Park", kind: .place, key: "location", lease: current)
        let oldestPlace = try await reopened.cached(String.self, kind: .place, key: "old-1", lease: current)
        precondition(oldestPlace == "saved", "A new GPS result must not evict the first 10,000")
        let restoredPlace = try await reopened.cached(String.self, kind: .place, key: "location", lease: current)
        let isolatedPlace = try await other.cached(String.self, kind: .place, key: "location", lease: current)
        precondition(restoredPlace == "Park" && isolatedPlace == nil)
        try await store.save("EXIF", kind: .detail, key: cover.id, lease: current)
        try await store.save("Foreign", kind: .detail, key: "outside", lease: current)
        let foreign = try await store.cached(String.self, kind: .detail, key: "outside", lease: current)
        precondition(foreign == nil)
        let key = "person:test"
        try await store.updateCollection(key: key, month: first.key, ids: ["clip", "outside", cover.id], lease: current)
        try await store.updateCollection(key: key, month: second.key, ids: ["secondary"], lease: current)
        let collectionCounts = [first.key: 3, second.key: 1, "unvisited": 5]
        try await store.updateDirectory(key: key, counts: collectionCounts, lease: current)
        try await store.saveDetails(["camera-new": cameraDetail], lease: current)
        let beforeClear = try await reopened.localDirectory(camera, lease: current)
        precondition(beforeClear?.contains { $0.id == second.key } == true)
        try await store.clearMetadata()
        let clearedCamera = try await reopened.localDirectory(camera, lease: current)
        precondition(clearedCamera == nil, "Clearing Info must remove the derived camera filter")
        let details = try await store.cached(String.self, kind: .detail, key: cover.id, lease: current)
        let place = try await store.cached(String.self, kind: .place, key: "location", lease: current)
        let group = try await reopened.cached(IndexedCollection.self, kind: .collection, key: key, lease: current)
        precondition(place == nil && details == nil && group?.months.count == 2)
        try await store.saveDetails(["primary": cameraDetail, "clip": plainDetail, "secondary": plainDetail,
                                     "camera-new": plainDetail], lease: current)
        let rebuiltCamera = try await reopened.localDirectory(camera, lease: current)
        precondition(rebuiltCamera?.map(\.id) == [first.key])
        precondition(group?.directory == collectionCounts && group?.months["unvisited"] == nil)
        let partnerOnly = try await store.members(["outside"], lease: current)
        precondition(partnerOnly.isEmpty)
        let members = try await store.members(group?.months[first.key] ?? [], lease: current)
        precondition(members.map(\.id) == ["clip", cover.id])
        do {
            try await store.replaceStacks([.init(cover: "absent", members: ["secondary"])], lease: current)
            preconditionFailure("Invalid stack replaced valid grouping")
        } catch {}
        let unchanged = try await store.localDirectory(.init(), lease: current)
        precondition(unchanged?.first?.count == 2)
        try await store.publish(.library, units: [], directory: [first.key: 4], lease: current)
        let retained = try await store.localDirectory(.init(), lease: current)
        precondition(retained?.first?.count == 2)
        try await store.save("preview", kind: .restrictedTimeline, key: "archive", lease: current)
        try await store.save("Park", kind: .place, key: "location", lease: current)
        try await store.invalidate([cover.id])
        let sharedPlace = try await store.cached(String.self, kind: .place, key: "location", lease: current)
        precondition(sharedPlace == "Park", "A targeted edit must preserve shared coordinate results")
        let restricted = try await store.cached(String.self, kind: .restrictedTimeline, key: "archive", lease: current)
        precondition(restricted == nil)
        let cleared = try await store.localDirectory(.init(), lease: current)
        let emptyLocations = try await store.locations(favorites: false, lease: current)
        precondition(cleared?.isEmpty == true && emptyLocations.isEmpty)
        let removed = try await store.members([cover.id], lease: current)
        precondition(removed.isEmpty)
        let retainedIDs = try await store.cached(IndexedCollection.self, kind: .collection, key: key, lease: current)
        precondition(retainedIDs?.months.count == 2)
        try await store.updateDirectory(key: key, counts: [second.key: 2], lease: current)
        try await store.updateCollection(key: key, month: first.key, ids: ["late"], lease: current)
        let updated = try await store.cached(IndexedCollection.self, kind: .collection, key: key, lease: current)
        precondition(updated?.months.isEmpty == true && updated?.directory == [second.key: 2])
        try await store.invalidate(nil)
        let forgotten = try await store.cached(IndexedCollection.self, kind: .collection, key: key, lease: current)
        precondition(forgotten == nil)
        // The same complete catalog can span many more capture months than upload months.
        let history = (0..<148).map { n in
            let key = String(format: "%04d-%02d-01", 2011 + n / 12, 1 + n % 12)
            var row = asset("history-\(n)")
            row.added = Date(timeIntervalSince1970: Double(n % 9 * 31 * 86400))
            return Unit(key: key, rows: [row])
        }
        let counts = Dictionary(uniqueKeysWithValues: history.map { ($0.key, 1) })
        try await store.publish(.library, units: history, directory: counts, lease: current)
        try await store.replaceStacks([], lease: current)
        let complete = try await store.finishSync(lease: current)
        precondition(complete.assets == 148 && complete.checked.count == 148 && complete.uploadMonths == 9)
        for feed in [LibraryIndexStore.Feed.photos, .photosOldest, .added, .addedOldest] {
            let directory = try await reopened.localDirectory(.init(feed: feed), lease: current)
            let expected = feed == .added || feed == .addedOldest ? 9 : 148
            precondition(directory?.count == expected && directory?.reduce(0, { $0 + $1.count }) == 148)
        }
        try await store.retire()
        precondition(!FileManager.default.fileExists(atPath: catalog.deletingLastPathComponent().path))
        do {
            try await store.publish(.photos, units: [first], lease: current)
            preconditionFailure("Retired account")
        } catch is CancellationError {}
        print("Library index checks passed")
    }

    static func checkMembership(_ store: LibraryIndexStore, reopened: LibraryIndexStore,
                                lease: IndexLease, month: String) async throws {
        let person = IndexedCollection.Child.person("same")
        let tag = IndexedCollection.Child.tag("same")
        let folder = IndexedCollection.Child.folder("/photos")
        let missing = try await store.indexedMembership(person, byUpload: false, lease: lease)
        precondition(missing == nil)
        let ids = ["clip", "secondary", "primary"]
        for child in [person, tag, folder] {
            try await store.save(ids, kind: .membership, key: child.key, lease: lease)
        }
        let fresh = try await reopened.freshMembershipKeys(lease: lease)
        precondition(fresh == [person.key, tag.key, folder.key])
        let taken = try await reopened.indexedMembership(person, byUpload: false, lease: lease)
        let added = try await reopened.indexedMembership(tag, byUpload: true, lease: lease)
        let files = try await reopened.indexedMembership(folder, byUpload: false, lease: lease)
        precondition(taken?.months == [month: ["primary", "clip"]])
        precondition(added?.months == ["1970-01-01": ["primary", "clip"]])
        precondition(files?.months == [month: ids])
        try await store.requestFullCheck(lease: lease)
        let due = try await reopened.freshMembershipKeys(lease: lease)
        precondition(due.isEmpty)
        let cancelled = IndexLease()
        cancelled.cancel()
        do {
            try await store.save([String](), kind: .membership, key: person.key, lease: cancelled)
            preconditionFailure("Revoked membership replaced the accepted result")
        } catch is CancellationError {}
        try await store.save([String](), kind: .tags, lease: lease, children: [])
        let removed = try await reopened.indexedMembership(tag, byUpload: false, lease: lease)
        let retained = try await reopened.indexedMembership(person, byUpload: false, lease: lease)
        precondition(removed == nil && retained?.months == taken?.months)
        try await store.save([String](), kind: .membership, key: person.key, lease: lease)
        let empty = try await reopened.indexedMembership(person, byUpload: false, lease: lease)
        precondition(empty?.months.isEmpty == true)
    }
}
