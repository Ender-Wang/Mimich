import Foundation

private extension LibraryIndexStore {
    func checkQualityStorage() throws {
        let db = try open()
        try db.run("ATTACH DATABASE ? AS media", [mediaDirectory.appending(path: "media.sqlite").path])
        let rows = try db.query("""
            SELECT typeof(requested),typeof(delivered),requested,delivered
            FROM media.images ORDER BY video
            """, [])
        precondition(rows == [["integer", "integer", "1", "1"], ["integer", "integer", "5", "5"]])
    }
}

@main struct ManagedMediaChecks {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryIndexStore(authorization: UUID(), account: "a", owner: "user", base: root,
                                      mediaSpace: { _ in (40 * MediaBudget.gb, 20 * MediaBudget.gb) })
        let lease = IndexLease()
        let still = IndexedAsset(id: "photo", owner: "user", video: false, favorite: false, ratio: 2, projection: "unknown")
        let movie = IndexedAsset(id: "video", owner: "user", video: true, favorite: false, ratio: 1, projection: "unknown")
        let newest = LibraryIndexStore.Unit(key: "2026-12", rows: [still])
        let older = LibraryIndexStore.Unit(key: "2026-11", rows: [movie])
        try await store.publish(.photos, units: [newest], lease: lease)
        let gridOnly = try await store.mediaPage(after: nil)
        precondition(gridOnly.isEmpty)
        try await store.publish(.library, units: [newest], directory: ["2026-12": 1, "2026-11": 1], lease: lease)
        let first = try await store.mediaPage(after: nil)
        precondition(first.map(\.id) == ["photo"])
        try await store.publish(.library, units: [older], lease: lease)
        let both = try await store.mediaPage(after: nil)
        precondition(both.map(\.video) == [false, true])
        let next = try await store.mediaPage(after: both.first)
        precondition(next == [both[1]])
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        let image = try MediaImage(png)
        precondition((try? MediaImage(Data("not media".utf8))) == nil)
        precondition(MediaBudget.headroom(free: 20 * MediaBudget.gb, opportunistic: 42) == 0)
        precondition(MediaBudget.headroom(free: 25 * MediaBudget.gb, opportunistic: 42) == 42)
        for candidate in both {
            let saved = try await store.publishMedia(candidate, image: image, validator: "tag", lease: lease)
            precondition(saved)
        }
        try await store.checkQualityStorage()
        let missingInfo = try await store.pendingDetails()
        precondition(Set(missingInfo.map(\.id)) == ["photo", "video"]) // Posters also need Info.
        try await store.saveDetails(["video": "Poster EXIF"], lease: lease)
        let remainingInfo = try await store.pendingDetails()
        precondition(remainingInfo.map(\.id) == ["photo"])
        let indicators = try await store.offlineQualities(["photo", "video", "missing"])
        precondition(indicators == ["photo": .thumbnail]) // A poster cannot play.
        let usage = try await store.mediaUsage()
        precondition(usage.photos == 1 && usage.videos == 1 && usage.bytes == 2 * png.count)
        let size = Int64(png.count)
        precondition(usage.thumbnails.bytes == size && usage.posters.bytes == size)
        precondition(usage.thumbnails.estimate(for: 1000) == size * 1000)
        precondition(usage.remaining(limit: size) == 0 && usage.allowance(limit: size) == 0)
        precondition(usage.remaining(limit: .max) == usage.available)
        precondition(usage.allowance(limit: 3 * size) == size)
        precondition(usage.allowance(limit: 100 * MediaBudget.gb) == 20 * MediaBudget.gb)
        let stale = try await store.mediaPage(after: nil, now: .now.addingTimeInterval(31 * 86400))
        precondition(stale.allSatisfy { $0.needsTransfer && $0.validator == "tag" })
        let validated = try await store.publishMedia(stale[0], image: nil, validator: "tag", lease: lease)
        precondition(validated)
        try await store.invalidate(["photo"])
        let gap = try await store.mediaUsage()
        precondition(gap.bytes == usage.bytes && gap.withheldBytes == size)
        precondition(gap.thumbnails.bytes == size && gap.thumbnails.count == 1 && gap.photos == 0)
        precondition(gap.thumbnails.estimate(for: 1000) == nil && gap.posters.estimate(for: 1000) == size * 1000)
        let hits = try await store.mediaData(["photo", "video"])
        precondition(hits == ["video": png])
        let gone = try await store.pruneMedia(limit: .max)
        precondition(gone.isEmpty)
        let late = try await store.publishMedia(first[0], image: image, validator: "", lease: lease)
        precondition(!late)
        try await store.publish(.library, units: [newest], lease: lease)
        let reader = MediaReader(store: store)
        let outdated = try await store.publishMedia(first[0], image: image, validator: "stale", lease: lease)
        precondition(!outdated)
        let restored = await reader.data("photo")
        precondition(restored == png)
        try await store.invalidateMedia(["photo"], remove: false)
        let staleIndicators = try await store.offlineQualities(["photo"])
        precondition(staleIndicators.isEmpty)
        let staleUsage = try await store.mediaUsage()
        precondition(staleUsage.thumbnails.current == 0 && staleUsage.thumbnails.bytes == size && staleUsage.withheldBytes == 0)
        let edited = try await store.mediaPage(after: nil)
        precondition(edited[0].needsTransfer && edited[0].validator.isEmpty && !edited[1].needsTransfer)
        let updated = try await store.publishMedia(edited[0], image: image, validator: "changed", lease: lease)
        precondition(updated)
        let evicted = try await store.pruneMedia(limit: Int64(png.count))
        precondition(evicted.map(\.id) == ["video"])
        let cancelled = IndexLease()
        cancelled.cancel()
        let denied = try await store.publishMedia(both[1], image: image, validator: "", lease: cancelled)
        precondition(!denied)
        let isolated = LibraryIndexStore(authorization: UUID(), account: "b", owner: "user", base: root)
        let foreign = await MediaReader(store: isolated).data("photo")
        precondition(foreign == nil)
        let files = FileManager.default.enumerator(at: store.mediaDirectory, includingPropertiesForKeys: nil)!
        let published = files.compactMap { $0 as? URL }.filter { UUID(uuidString: $0.lastPathComponent) != nil }
        precondition(published.count == 1)
        try Data([0]).write(to: published[0])
        let truncated = try await store.offlineQualities(["photo"])
        // Badge lookup is inventory-only. The first real read verifies the file.
        precondition(truncated == ["photo": .thumbnail])
        try Data(repeating: 0, count: png.count).write(to: published[0])
        let corrupt = await reader.data("photo")
        precondition(corrupt == nil)
        let discarded = try await store.offlineQualities(["photo"])
        precondition(discarded.isEmpty)
        let repair = try await store.mediaPage(after: nil)
        precondition(repair[0].needsTransfer)
        let repaired = try await store.publishMedia(repair[0], image: image, validator: "new", lease: lease)
        precondition(repaired)
        try await store.clearMedia()
        let retained = try await store.cached(String.self, kind: .detail, key: "video", lease: lease)
        precondition(retained == "Poster EXIF")
        let cleared = try await store.mediaUsage()
        precondition(cleared.thumbnails.estimate(for: 1000) == nil && cleared.posters.estimate(for: 1000) == nil)
        precondition(cleared.bytes == 0 && cleared.eligiblePhotos == 1 && cleared.eligibleVideos == 1)
        let rows = (0...800).map { IndexedAsset(id: "photo-\($0)", owner: "user", video: false, favorite: false,
                                               ratio: 1, projection: "unknown", taken: Date(timeIntervalSince1970: Double($0) + 0.5)) }
        try await store.publish(.library, units: [.init(key: "2026-12", rows: rows)], directory: ["2026-12": 801], lease: lease)
        var planned: [MediaCandidate] = []
        while planned.count < rows.count {
            let page = try await store.mediaPage(after: planned.last)
            precondition(!page.isEmpty && page.count <= 128)
            planned += page
        }
        precondition(planned.map(\.id) == rows.reversed().map(\.id))
        let saved = try await store.publishMedia(planned[0], image: image, validator: "", lease: lease)
        precondition(saved)
        try await store.publish(.library, units: [], directory: [:], lease: lease)
        let unconfirmed = try await store.pruneMedia(limit: .max)
        precondition(unconfirmed.isEmpty)
        _ = try await store.finishSync(lease: lease)
        let pruned = try await store.pruneMedia(limit: .max)
        precondition(pruned.map(\.id) == ["photo-800"])
        try await store.retire()
        precondition(!FileManager.default.fileExists(atPath: store.mediaDirectory.path))
        print("Managed media checks passed")
    }
}
