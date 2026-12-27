import CryptoKit
import Foundation
import ImageIO

/// Orders match the ungrouped Date Taken feed. A single asset owns its thumbnail or video poster.
struct MediaCandidate: Sendable, Equatable {
    let id: String
    let version: String
    let video: Bool
    let bucket: String
    let taken: String
    let epoch: String
    let bytes: Int64
    let validator: String
    let needsTransfer: Bool
}

struct MediaUsage: Sendable {
    var photos = 0
    var videos = 0
    var eligiblePhotos = 0
    var eligibleVideos = 0
    var bytes: Int64 = 0
    var free: Int64 = 0
    var available: Int64 = 0
    var completeIndex = false
}

enum MediaBudget {
    static let gb: Int64 = 1_000_000_000
    static let reserve = 20 * gb
    static let maxFile: Int64 = 8 << 20

    static func headroom(free: Int64, opportunistic: Int64) -> Int64 {
        max(0, min(free - reserve, opportunistic))
    }

    static func capacity(at directory: URL) throws -> (free: Int64, available: Int64) {
        var volume = directory
        volume.removeAllCachedResourceValues()
        let values = try volume.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeAvailableCapacityForOpportunisticUsageKey])
        let free = Int64(values.volumeAvailableCapacity ?? 0)
        return (free, headroom(free: free, opportunistic: values.volumeAvailableCapacityForOpportunisticUsage ?? free))
    }
}

struct MediaImage: Sendable {
    let data: Data
    let width: Int
    let height: Int
    let digest: String

    init(_ data: Data) throws {
        guard !data.isEmpty, data.count <= MediaBudget.maxFile,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...8192).contains(width),
              let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...8192).contains(height),
              let _ = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 512,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary), CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw URLError(.cannotDecodeContentData)
        }
        self.data = data
        self.width = width
        self.height = height
        digest = SHA256.hash(data: data).description
    }
}

/// Serialize eligibility checks and publication with catalog mutations. The attached database
/// survives a catalog reset and is never needed for ordinary metadata queries.
extension LibraryIndexStore {
    private var inventory: URL { mediaDirectory.appending(path: "media.sqlite") }
    private var files: URL { mediaDirectory.appending(path: "thumbnails", directoryHint: .isDirectory) }

    private func mediaDB(create: Bool) throws -> Catalog? {
        if !create && !FileManager.default.fileExists(atPath: inventory.path) { return nil }
        let db = try open()
        if create && !FileManager.default.fileExists(atPath: files.path) {
            try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
            var directory = mediaDirectory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
        }
        try db.run("ATTACH DATABASE ? AS media", [inventory.path])
        if create {
            try db.run("CREATE TABLE IF NOT EXISTS media.scope(binding TEXT PRIMARY KEY)")
            try db.run("INSERT INTO media.scope SELECT ? WHERE NOT EXISTS (SELECT 1 FROM media.scope)", [binding])
            try db.run("""
                CREATE TABLE IF NOT EXISTS media.images(
                    asset TEXT PRIMARY KEY, file TEXT UNIQUE, version TEXT, bytes INTEGER, digest TEXT,
                    width INTEGER, height INTEGER, validator TEXT, validated REAL)
                """)
        }
        guard try db.query("SELECT binding FROM media.scope", []) == [[binding]] else { throw Catalog.Failure.invalid }
        return db
    }

    private static let sourceVersion = "json_array(a.revision,json_extract(a.payload,'$.thumbhash'))"
    private static let owned = "facets f JOIN assets a ON a.id=f.asset"
    private static let complete = "EXISTS(SELECT 1 FROM generations WHERE feed='last-sync-media')"

    /// File names are local random identifiers, never supplied by the server.
    private func file(_ key: String) throws -> URL {
        guard UUID(uuidString: key) != nil else { throw Catalog.Failure.invalid }
        return files.appending(path: String(key.prefix(2))).appending(path: key)
    }

    func mediaCapacity() throws -> (free: Int64, available: Int64) {
        let location = FileManager.default.fileExists(atPath: mediaDirectory.path) ? mediaDirectory : .applicationSupportDirectory
        return try mediaSpace?(location) ?? MediaBudget.capacity(at: location)
    }

    func mediaUsage() throws -> MediaUsage {
        var result = MediaUsage()
        let attached = try mediaDB(create: false)
        let db = try attached ?? open()
        let counts = try db.query("SELECT count(*),sum(video),\(Self.complete) FROM facets", [])[0]
        result.eligibleVideos = Int(counts[1]) ?? 0
        result.eligiblePhotos = (Int(counts[0]) ?? 0) - result.eligibleVideos
        result.completeIndex = counts[2] == "1"
        if let attached {
            let saved = try attached.query("""
                SELECT count(*),sum(f.video),(SELECT sum(bytes) FROM media.images)
                FROM \(Self.owned) JOIN media.images i ON i.asset=f.asset WHERE i.version=\(Self.sourceVersion)
                """, [])[0]
            result.videos = Int(saved[1]) ?? 0
            result.photos = (Int(saved[0]) ?? 0) - result.videos
            result.bytes = Int64(saved[2]) ?? 0
        }
        (result.free, result.available) = try mediaCapacity()
        return result
    }

    func mediaPage(after cursor: MediaCandidate?, now: Date = .now) throws -> [MediaCandidate] {
        try Task.checkCancellation()
        guard let db = try mediaDB(create: true) else { return [] }
        // Index only the owned feed, and only on first use of automatic caching.
        try db.run("""
            CREATE INDEX IF NOT EXISTS mediaCapture ON membership(bucket,CAST(taken AS REAL),asset)
            WHERE feed='\(Feed.library.rawValue)'
            """)
        let condition = cursor == nil ? "" : "AND (m.bucket, CAST(m.taken AS REAL), m.asset) < (?, CAST(? AS REAL), ?)"
        let args = cursor.map { [$0.bucket, $0.taken, $0.id] } ?? []
        let rows = try db.query("""
            SELECT f.asset,\(Self.sourceVersion),f.video,m.bucket,m.taken,i.bytes,i.file,i.version,i.validator,i.validated,
                   (SELECT epoch FROM identity)
            FROM membership m JOIN facets f ON f.asset=m.asset JOIN assets a ON a.id=m.asset
            LEFT JOIN media.images i ON i.asset=m.asset
            WHERE m.feed='\(Feed.library.rawValue)' \(condition)
            ORDER BY m.bucket DESC, CAST(m.taken AS REAL) DESC, m.asset DESC LIMIT 128
            """, args)
        return try rows.map { row in
            try Task.checkCancellation()
            let size = Int64(row[5]) ?? 0
            let present = size > 0 && (try? file(row[6]).resourceValues(forKeys: [.fileSizeKey]).fileSize) == Int(size)
            let matching = present && row[1] == row[7]
            // Stagger the first historical recheck after a bulk import.
            let days = 23 + (Int(row[6].prefix(2), radix: 16) ?? 0) % 8
            let due = (Double(row[9]) ?? 0) <= now.timeIntervalSince1970 - Double(days * 86400)
            return MediaCandidate(id: row[0], version: row[1], video: row[2] == "1", bucket: row[3],
                                  taken: row[4], epoch: row[10], bytes: size, validator: matching ? row[8] : "",
                                  needsTransfer: !matching || due)
        }
    }

    func mediaData(_ ids: [String]) throws -> [String: Data] {
        guard !ids.isEmpty, let db = try mediaDB(create: false) else { return [:] }
        let rows = try db.query("""
            SELECT i.asset,i.file,i.digest FROM json_each(?) j JOIN media.images i ON i.asset=j.value
            JOIN facets f ON f.asset=i.asset JOIN assets a ON a.id=f.asset WHERE i.version=\(Self.sourceVersion)
            """, [String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)])
        var result: [String: Data] = [:]
        for row in rows {
            let url = try file(row[1])
            if let data = try? Data(contentsOf: url, options: .mappedIfSafe), SHA256.hash(data: data).description == row[2] {
                result[row[0]] = data
            } else {
                try discard(db, id: row[0], key: row[1])
            }
        }
        return result
    }

    private func discard(_ db: Catalog, id: String, key: String) throws {
        let path = try file(key)
        try db.run("DELETE FROM media.images WHERE asset=? AND file=?", [id, key])
        try? FileManager.default.removeItem(at: path)
    }

    func invalidateMedia(_ ids: Set<String>, remove: Bool) throws {
        guard let db = try mediaDB(create: false) else { return }
        for id in ids {
            if !remove {
                // An edit may keep the same thumbhash. Never validate the old file as the new edit.
                try db.run("UPDATE media.images SET version='',validator='',validated=0 WHERE asset=?", [id])
            } else if let key = try db.query("SELECT file FROM media.images WHERE asset=?", [id]).first?.first {
                try discard(db, id: id, key: key)
            }
        }
    }

    func clearMedia() throws {
        if FileManager.default.fileExists(atPath: mediaDirectory.path) {
            try FileManager.default.removeItem(at: mediaDirectory)
        }
    }

    /// Only a finished owned pass can confirm disappearance. A missing month during
    /// a rebuild must not evict the previous month's files.
    func pruneMedia(limit: Int64) throws -> [String] {
        guard let db = try mediaDB(create: false) else { return [] }
        var removed: [String] = []
        for row in try db.query("""
            SELECT i.asset,i.file FROM media.images i LEFT JOIN facets f ON f.asset=i.asset
            WHERE f.asset IS NULL AND \(Self.complete) LIMIT 128
            """, []) {
            try Task.checkCancellation()
            try discard(db, id: row[0], key: row[1])
            removed.append(row[0])
        }
        let total = try db.query("SELECT sum(bytes) FROM media.images", [])[0][0]
        var surplus = (Int64(total) ?? 0) - limit
        if surplus > 0 {
            for row in try db.query("""
                SELECT i.asset,i.file,i.bytes FROM media.images i JOIN facets f ON f.asset=i.asset
                JOIN membership m ON m.asset=f.asset AND m.feed=f.feed
                ORDER BY m.bucket,CAST(m.taken AS REAL),m.asset LIMIT 128
                """, []) where surplus > 0 {
                try Task.checkCancellation()
                try discard(db, id: row[0], key: row[1])
                removed.append(row[0])
                surplus -= Int64(row[2]) ?? 0
            }
        }
        return removed
    }

    /// Sweep a single shard between batches. Atomic writes and all maintenance
    /// share this actor, so a live temporary file cannot be mistaken for an orphan.
    func sweepMedia(shard: Int) throws {
        let folder = files.appending(path: String(format: "%02X", shard))
        guard FileManager.default.fileExists(atPath: folder.path), let db = try mediaDB(create: false) else { return }
        let contents = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let lookup = try db.statement("SELECT 1 FROM media.images WHERE file=?")
        for path in contents {
            try Task.checkCancellation()
            var known = false
            try lookup.execute([path.lastPathComponent]) { _ in known = true }
            if !known { try FileManager.default.removeItem(at: path) }
        }
    }

    /// A nil image represents HTTP 304. Publish only if this exact source is still eligible.
    func publishMedia(_ item: MediaCandidate, image: MediaImage?, validator: String, lease: IndexLease) throws -> Bool {
        try Task.checkCancellation()
        guard lease.valid, let db = try mediaDB(create: false),
              try db.query("SELECT \(Self.sourceVersion),(SELECT epoch FROM identity) FROM \(Self.owned) WHERE f.asset=?",
                           [item.id]) == [[item.version, item.epoch]]
        else { return false }
        let previous = try db.query("SELECT file,validator FROM media.images WHERE asset=?", [item.id]).first
        let date = String(Date().timeIntervalSince1970)
        guard let image else {
            guard let previous, !item.validator.isEmpty, previous[1] == item.validator,
                  FileManager.default.fileExists(atPath: try file(previous[0]).path) else { return false }
            try db.run("UPDATE media.images SET validated=? WHERE asset=?", [date, item.id])
            return true
        }
        guard try mediaCapacity().available >= image.data.count else { throw CocoaError(.fileWriteOutOfSpace) }
        let key = UUID().uuidString
        let path = try file(key)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try image.data.write(to: path, options: .atomic)
        do {
            try Task.checkCancellation()
            guard lease.valid else { throw CancellationError() }
            try db.run("""
                INSERT OR REPLACE INTO media.images(asset,file,version,bytes,digest,width,height,validator,validated)
                VALUES(?,?,?,?,?,?,?,?,?)
                """, [item.id, key, item.version, String(image.data.count), image.digest,
                      String(image.width), String(image.height), validator, date])
        } catch {
            try? FileManager.default.removeItem(at: path)
            throw error
        }
        if let previous, let url = try? file(previous[0]) { try? FileManager.default.removeItem(at: url) }
        return true
    }
}

/// Merge simultaneous tile lookups into one indexed query. No full-library manifest at launch.
actor MediaReader {
    private let store: LibraryIndexStore
    private var pending: [String: [CheckedContinuation<Data?, Never>]] = [:]

    init(store: LibraryIndexStore) { self.store = store }

    func data(_ id: String) async -> Data? {
        guard !Task.isCancelled, FileManager.default.fileExists(atPath: store.mediaDirectory.path) else { return nil }
        return await withCheckedContinuation { continuation in
            if pending.isEmpty {
                Task {
                    try? await Task.sleep(for: .milliseconds(2))
                    await flush()
                }
            }
            pending[id, default: []].append(continuation)
        }
    }

    private func flush() async {
        let requests = pending
        pending.removeAll()
        let hits = try? await store.mediaData(Array(requests.keys))
        for (id, waiters) in requests {
            for waiter in waiters { waiter.resume(returning: hits?[id]) }
        }
    }
}
