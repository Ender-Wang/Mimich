import CryptoKit
import Foundation
import ImageIO

struct MediaSelection: Sendable, Equatable {
    var photo: MediaQuality = .thumbnail
    var video: MediaQuality = .poster
}

/// Keep the poster and playable requests adjacent in capture order.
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
    let quality: MediaQuality
    let movie: Bool
    let generation: String
    let fallback: Bool
    var role: String { movie ? "1" : "0" }
    var transferKey: String { role + id }
}

struct MediaUsage: Sendable {
    struct Breakdown: Sendable {
        var count = 0
        var bytes: Int64 = 0
        var current = 0
        var currentBytes: Int64 = 0
        var byQuality: [MediaQuality: Int64] = [:]

        func estimate(for items: Int) -> Int64? {
            if items == 0 { return 0 }
            guard current > 0 else { return nil }
            return Int64((Double(currentBytes) / Double(current) * Double(items)).rounded())
        }
    }

    var thumbnails = Breakdown()
    var posters = Breakdown()
    var photos: Int { thumbnails.current }
    var videos: Int { posters.current }
    var eligiblePhotos = 0
    var eligibleVideos = 0
    var bytes: Int64 { thumbnails.bytes + posters.bytes }
    var withheldBytes: Int64 = 0
    var free: Int64 = 0
    var available: Int64 = 0
    var completeIndex = false
    var fallbacks = 0
    var estimatedTotal: Int64? {
        guard let photo = thumbnails.estimate(for: eligiblePhotos),
              let video = posters.estimate(for: eligibleVideos) else { return nil }
        return photo + video
    }

    func remaining(limit: Int64) -> Int64 {
        limit == .max ? available : max(0, limit - bytes)
    }

    func allowance(limit: Int64) -> Int64 {
        max(0, min(limit - bytes, available))
    }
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

/// URLSession owns a temporary download until we move it. Unpublished or cancelled
/// transfers release the temporary file, including results never consumed by the sync.
/// A borrowed range file stays with the queue until publication or explicit removal.
final class MediaDownload: Sendable {
    let url: URL
    let quality: MediaQuality?
    let byteCount: Int?
    private let removeOnDeinit: Bool

    init(_ url: URL, quality: MediaQuality? = nil, byteCount: Int? = nil, removeOnDeinit: Bool = true) {
        self.url = url
        self.quality = quality
        self.byteCount = byteCount
        self.removeOnDeinit = removeOnDeinit
    }
    deinit { if removeOnDeinit { try? FileManager.default.removeItem(at: url) } }
}

struct MediaImage: Sendable {
    let data: Data?
    let download: MediaDownload?
    let bytes: Int64
    let width: Int
    let height: Int
    let digest: String
    let suffix: String
    let delivered: MediaQuality?

    init(_ data: Data, download: MediaDownload? = nil, delivered: MediaQuality? = nil) throws {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0,
              let _ = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 512,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary), CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw URLError(.cannotDecodeContentData)
        }
        self.data = download == nil ? data : nil
        self.download = download
        self.delivered = delivered
        bytes = Int64(data.count)
        self.width = width
        self.height = height
        suffix = ""
        digest = SHA256.hash(data: data).description
    }

    init(movie: MediaDownload, bytes: Int64, suffix: String, delivered: MediaQuality) throws {
        data = nil
        self.bytes = bytes
        download = movie
        self.delivered = delivered
        self.suffix = suffix
        width = 0
        height = 0
        digest = try Self.digest(at: movie.url)
    }

    static func digest(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return hash.finalize().description
    }
}


/// Serialize eligibility checks and publication with catalog mutations. The attached database
/// survives a catalog reset and is never needed for ordinary metadata queries.
extension LibraryIndexStore {
    private var inventory: URL { mediaDirectory.appending(path: "media.sqlite") }
    private var files: URL { mediaDirectory.appending(path: "thumbnails", directoryHint: .isDirectory) }

    private func mediaDB(create: Bool) throws -> Catalog? {
        let exists = FileManager.default.fileExists(atPath: inventory.path)
        guard exists || create else { return nil }
        let db = try open()
        if exists {
            try db.run("ATTACH DATABASE ? AS media", [inventory.path])
            guard try db.query("SELECT binding FROM media.scope", []) == [[binding]] else { throw Catalog.Failure.invalid }
            let version = try db.query("PRAGMA media.user_version", []).first?.first
            if version == "2" { return db }
            // Discard older development stores only after verifying the account binding.
            guard version == "0" || version == "1" else { throw Catalog.Failure.incompatible }
            try db.run("DETACH DATABASE media")
            try clearMedia()
            guard create else { return nil }
        }

        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        var directory = mediaDirectory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try db.run("ATTACH DATABASE ? AS media", [inventory.path])
        try db.transaction(nil) {
            try db.run("CREATE TABLE media.scope(binding TEXT PRIMARY KEY)")
            try db.run("INSERT INTO media.scope VALUES(?)", [binding])
            try db.run("""
                CREATE TABLE media.images(
                    asset TEXT, file TEXT UNIQUE, version TEXT, bytes INTEGER, digest TEXT,
                    width INTEGER, height INTEGER, validator TEXT, validated REAL, video INTEGER NOT NULL,
                    movie INTEGER DEFAULT 0, requested INTEGER, delivered INTEGER, PRIMARY KEY(asset,movie))
                """)
            try db.run("CREATE TABLE media.generations(video INTEGER PRIMARY KEY, token TEXT)")
            try db.run("PRAGMA media.user_version=2")
        }
        return db
    }

    private static let sourceVersion = "json_array(a.revision,json_extract(a.payload,'$.thumbhash'))"
    private static let owned = "facets f JOIN assets a ON a.id=f.asset"
    private static let complete = "EXISTS(SELECT 1 FROM generations WHERE feed='last-sync-media')"

    /// File names are local random identifiers, never supplied by the server.
    private func file(_ key: String) throws -> URL {
        let parts = key.split(separator: ".", omittingEmptySubsequences: false)
        guard let first = parts.first, UUID(uuidString: String(first)) != nil,
              parts.count == 1 || (parts.count == 2 && !parts[1].isEmpty && parts[1].allSatisfy({ $0.isLetter || $0.isNumber }))
        else { throw Catalog.Failure.invalid }
        return files.appending(path: String(key.prefix(2))).appending(path: key)
    }

    func mediaCapacity() throws -> (free: Int64, available: Int64) {
        let location = FileManager.default.fileExists(atPath: mediaDirectory.path) ? mediaDirectory : .applicationSupportDirectory
        return try mediaSpace?(location) ?? MediaBudget.capacity(at: location)
    }

    /// Rotate the ticket in the same transaction that stops serving old files.
    /// A late completion cannot publish even after switching back to the old quality.
    func resetMedia(video: Bool) throws -> [String] {
        guard let db = try mediaDB(create: false) else { return [] }
        let type = video ? "1" : "0"
        let rows = try db.query("SELECT asset,file FROM media.images WHERE video=?", [type])
        try db.transaction(nil) {
            try db.run("INSERT OR REPLACE INTO media.generations VALUES(?,?)", [type, UUID().uuidString])
            try db.run("DELETE FROM media.images WHERE video=?", [type])
        }
        for row in rows {
            if let url = try? file(row[1]) { try? FileManager.default.removeItem(at: url) }
        }
        return rows.map { $0[0] }
    }

    func mediaUsage(selection: MediaSelection = .init()) throws -> MediaUsage {
        var result = MediaUsage()
        let attached = try mediaDB(create: false)
        let db = try attached ?? open()
        let counts = try db.query("SELECT count(*),sum(video),\(Self.complete) FROM facets", [])[0]
        result.eligibleVideos = Int(counts[1]) ?? 0
        result.eligiblePhotos = (Int(counts[0]) ?? 0) - result.eligibleVideos
        result.completeIndex = counts[2] == "1"
        if let attached {
            // A playable video contributes two files but only one completed sample.
            let posterOnly = selection.video == .poster ? 1 : 0
            let groups = try attached.query("""
                WITH items AS (
                  SELECT i.asset,i.video kind,sum(i.bytes) size,f.asset IS NULL held,
                    max(i.movie=0 AND i.version=\(Self.sourceVersion) AND
                        i.delivered=CASE WHEN f.video=1 THEN \(MediaQuality.poster.rawValue) ELSE \(selection.photo.rawValue) END) still,
                    max(i.movie=1 AND i.version=\(Self.sourceVersion) AND i.delivered=\(selection.video.rawValue)) playable,
                    max(i.requested!=i.delivered) fallback
                  FROM media.images i LEFT JOIN facets f ON f.asset=i.asset LEFT JOIN assets a ON a.id=f.asset
                  GROUP BY i.asset
                )
                SELECT kind,count(*),sum(size),count(*) FILTER (WHERE still AND (kind=0 OR \(posterOnly) OR playable)),
                       sum(size) FILTER (WHERE still AND (kind=0 OR \(posterOnly) OR playable)),
                       sum(size) FILTER (WHERE held),sum(fallback) FILTER (WHERE NOT held)
                FROM items GROUP BY kind
                """, [])
            for row in groups {
                let group = MediaUsage.Breakdown(count: Int(row[1]) ?? 0, bytes: Int64(row[2]) ?? 0,
                                                 current: Int(row[3]) ?? 0, currentBytes: Int64(row[4]) ?? 0)
                switch row[0] {
                case "0": result.thumbnails = group
                case "1": result.posters = group
                default: throw Catalog.Failure.invalid
                }
                result.withheldBytes += Int64(row[5]) ?? 0
                result.fallbacks += Int(row[6]) ?? 0
            }
            for row in try attached.query("SELECT video,delivered,sum(bytes) FROM media.images GROUP BY video,delivered", []) {
                guard let quality = MediaQuality(column: row[1]) else { continue }
                if row[0] == "1" { result.posters.byQuality[quality] = Int64(row[2]) }
                else { result.thumbnails.byQuality[quality] = Int64(row[2]) }
            }
        }
        (result.free, result.available) = try mediaCapacity()
        return result
    }


    func mediaPage(after cursor: MediaCandidate?, now: Date = .now, selection: MediaSelection = .init(),
                   retryFallbacks: Bool = false) throws -> [MediaCandidate] {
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
            WITH page AS (
              SELECT f.asset,\(Self.sourceVersion) revision,f.video,m.bucket,m.taken
              FROM membership m JOIN facets f ON f.asset=m.asset JOIN assets a ON a.id=m.asset
              WHERE m.feed='\(Feed.library.rawValue)' \(condition)
              ORDER BY m.bucket DESC, CAST(m.taken AS REAL) DESC, m.asset DESC LIMIT 128
            )
            SELECT p.asset,p.revision,p.video,p.bucket,p.taken,i.bytes,i.file,i.version,i.validator,i.validated,
                   (SELECT epoch FROM identity),r.movie,i.requested,i.delivered,g.token
            FROM page p JOIN (SELECT 0 movie UNION ALL SELECT 1) r ON r.movie=0 OR (p.video=1 AND \(selection.video == .poster ? 0 : 1))
            LEFT JOIN media.images i ON i.asset=p.asset AND i.movie=r.movie
            LEFT JOIN media.generations g ON g.video=p.video
            ORDER BY p.bucket DESC, CAST(p.taken AS REAL) DESC, p.asset DESC,r.movie
            """, args)
        return try rows.map { row in
            try Task.checkCancellation()
            let size = Int64(row[5]) ?? 0
            let present = size > 0 && (try? file(row[6]).resourceValues(forKeys: [.fileSizeKey]).fileSize) == Int(size)
            let movie = row[11] == "1"
            let video = row[2] == "1"
            let quality = video ? (movie ? selection.video : .poster) : selection.photo
            let matching = present && row[1] == row[7] && MediaQuality(column: row[12]) == quality
            let fallback = matching && row[12] != row[13]
            // Validators on a redirected preview cannot revalidate the requested Full.
            let days = fallback ? 1 : 23 + (Int(row[6].prefix(2), radix: 16) ?? 0) % 8
            let due = (Double(row[9]) ?? 0) <= now.timeIntervalSince1970 - Double(days * 86400)
            return MediaCandidate(id: row[0], version: row[1], video: video, bucket: row[3],
                                  taken: row[4], epoch: row[10], bytes: size, validator: matching && !fallback ? row[8] : "",
                                  needsTransfer: !matching || due || (fallback && retryFallbacks),
                                  quality: quality, movie: movie, generation: row[14], fallback: fallback)
        }
    }

    func mediaData(_ ids: [String]) throws -> [String: Data] {
        try localImages(ids).mapValues(\.data)
    }

    /// Use only the inventory for grid badges. Actual reads and reconciliation validate files.
    /// Matching movie to video excludes posters even when the accompanying movie is missing.
    func offlineQualities(_ ids: [String]) throws -> [String: MediaQuality] {
        guard !ids.isEmpty, let db = try mediaDB(create: false) else { return [:] }
        let rows = try db.query("""
            SELECT i.asset,i.delivered,f.video
            FROM json_each(?) j JOIN facets f ON f.asset=j.value JOIN assets a ON a.id=f.asset
            JOIN media.images i ON i.asset=f.asset AND i.movie=f.video
            WHERE i.video=f.video AND i.version=\(Self.sourceVersion) AND i.bytes>0
            """, [String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)])
        var result: [String: MediaQuality] = [:]
        for row in rows {
            guard let quality = MediaQuality(column: row[1]), quality != .poster,
                  (row[2] == "1" ? MediaQuality.videos : MediaQuality.photos).contains(quality) else { continue }
            result[row[0]] = quality
        }
        return result
    }

    func localImages(_ ids: [String], onDiscard: @Sendable (String) -> Void = { _ in }) throws -> [String: MediaArtwork] {
        guard !ids.isEmpty, let db = try mediaDB(create: false) else { return [:] }
        let rows = try db.query("""
            SELECT i.asset,i.file,i.digest,i.delivered,i.bytes
            FROM json_each(?) j JOIN media.images i ON i.asset=j.value AND i.movie=0
            JOIN facets f ON f.asset=i.asset JOIN assets a ON a.id=f.asset WHERE i.version=\(Self.sourceVersion)
            """, [String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)])
        var result: [String: MediaArtwork] = [:]
        for row in rows {
            let url = try file(row[1])
            // Keep large files mapped. Rebuild verifies their full digest outside the scrolling path.
            if let quality = MediaQuality(column: row[3]),
               let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count == Int(row[4]),
               !quality.small || SHA256.hash(data: data).description == row[2] {
                result[row[0]] = MediaArtwork(data: data, quality: quality)
            } else {
                try discard(db, id: row[0], key: row[1])
                onDiscard(row[0])
            }
        }
        return result
    }

    /// Pin the exact delivered variant for a checked export. The caller verifies the
    /// digest off the catalog actor and copies the bytes into an independent file.
    func exportSource(_ id: String, revision: String?, thumbhash: String?, quality: MediaQuality)
        throws -> (file: MediaDownload, digest: String, validator: String)? {
        guard let db = try mediaDB(create: false),
              let row = try db.query("""
                SELECT i.file,i.digest,i.validator,a.revision,json_extract(a.payload,'$.thumbhash')
                FROM media.images i JOIN facets f ON f.asset=i.asset JOIN assets a ON a.id=f.asset
                WHERE i.asset=? AND i.delivered=? AND i.movie=f.video AND i.video=f.video
                  AND (i.delivered<>\(MediaQuality.original.rawValue) OR i.requested=i.delivered)
                  AND i.version=\(Self.sourceVersion) AND i.bytes>0
                """, [id, String(quality.rawValue)]).first, row[4] == (thumbhash ?? "") else { return nil }
        // Timeline buckets often omit updatedAt. In that case require a server 304 for this rendition.
        let confirmed = !row[3].isEmpty && row[3] == revision
        guard confirmed || (row[3].isEmpty && !row[2].isEmpty) else { return nil }
        let path = try file(row[0])
        var url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        if !path.pathExtension.isEmpty { url.appendPathExtension(path.pathExtension) }
        try FileManager.default.linkItem(at: path, to: url)
        return (MediaDownload(url), row[1], confirmed ? "" : row[2])
    }

    /// A hard link keeps the player's file available through eviction, without copying its bytes.
    func localMovie(_ id: String, onDiscard: @Sendable (String) -> Void = { _ in }) throws -> MediaDownload? {
        guard let db = try mediaDB(create: false), let row = try db.query("""
            SELECT i.file,i.bytes,i.delivered FROM media.images i JOIN facets f ON f.asset=i.asset JOIN assets a ON a.id=f.asset
            WHERE i.asset=? AND i.movie=1 AND f.video=1 AND i.version=\(Self.sourceVersion)
            """, [id]).first else { return nil }
        let path = try file(row[0])
        // Only confirmed missing or truncated files invalidate a saved movie.
        let size: Int?
        do {
            size = try path.resourceValues(forKeys: [.fileSizeKey]).fileSize
        } catch {
            guard Self.isMissingFile(error) else { throw error }
            size = nil
        }
        guard let size, size == Int(row[1]) else {
            try discard(db, id: id, key: row[0])
            onDiscard(id)
            return nil
        }
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appendingPathExtension(path.pathExtension)
        try FileManager.default.linkItem(at: path, to: url)
        return MediaDownload(url, quality: MediaQuality(column: row[2]), byteCount: size)
    }


    private static func isMissingFile(_ error: Error) -> Bool {
        let failure = error as NSError
        return failure.domain == NSCocoaErrorDomain &&
            (failure.code == NSFileReadNoSuchFileError || failure.code == NSFileNoSuchFileError)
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
            } else {
                for row in try db.query("SELECT file FROM media.images WHERE asset=?", [id]) {
                    try discard(db, id: id, key: row[0])
                }
            }
        }
    }

    func clearMedia() throws {
        if FileManager.default.fileExists(atPath: mediaDirectory.path) {
            try FileManager.default.removeItem(at: mediaDirectory)
        }
    }

    struct MediaRemoval: Sendable {
        let id: String
        let version: String
        let bytes: Int64
        let role: String
    }

    /// Only a finished owned pass can confirm disappearance. A missing month during
    /// a rebuild must not evict the previous month's files.
    func pruneMedia(limit: Int64) throws -> [MediaRemoval] {
        guard let db = try mediaDB(create: false) else { return [] }
        var removed: [MediaRemoval] = []
        for row in try db.query("""
            SELECT i.asset,i.file FROM media.images i LEFT JOIN facets f ON f.asset=i.asset
            WHERE f.asset IS NULL AND \(Self.complete) LIMIT 128
            """, []) {
            try Task.checkCancellation()
            try discard(db, id: row[0], key: row[1])
            removed.append(MediaRemoval(id: row[0], version: "", bytes: 0, role: "0"))
        }
        let total = try db.query("SELECT sum(bytes) FROM media.images", [])[0][0]
        var surplus = (Int64(total) ?? 0) - limit
        if surplus > 0 {
            for row in try db.query("""
                SELECT i.asset,i.file,i.bytes,i.version,i.movie FROM media.images i JOIN facets f ON f.asset=i.asset
                JOIN membership m ON m.asset=f.asset AND m.feed=f.feed
                ORDER BY m.bucket,CAST(m.taken AS REAL),m.asset,i.movie DESC LIMIT 128
                """, []) where surplus > 0 {
                try Task.checkCancellation()
                try discard(db, id: row[0], key: row[1])
                let size = Int64(row[2]) ?? 0
                removed.append(MediaRemoval(id: row[0], version: row[3], bytes: size, role: row[4]))
                surplus -= size
            }
        }
        return removed
    }

    /// Sweep a single shard between batches. Atomic writes and all maintenance
    /// share this actor, so a live temporary file cannot be mistaken for an orphan.
    func sweepMedia(shard: Int, verify: Bool = false) throws {
        let prefix = String(format: "%02X", shard)
        let folder = files.appending(path: prefix)
        let exists = FileManager.default.fileExists(atPath: folder.path)
        guard verify || exists, let db = try mediaDB(create: false) else { return }
        if verify {
            // A matching digest proves these are the same bytes decoded at publication.
            // Start from the inventory so a missing folder is also detected.
            for row in try db.query("SELECT asset,file,digest,bytes FROM media.images WHERE file GLOB ?", [prefix + "*"]) {
                try Task.checkCancellation()
                let url = try file(row[1])
                do {
                    if try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == Int(row[3]),
                       try MediaImage.digest(at: url) == row[2] {
                        continue
                    }
                } catch {
                    // URL resource queries can bridge as NSError. Only a confirmed missing
                    // file permits deletion of its record on a read error.
                    guard Self.isMissingFile(error) else { throw error }
                }
                try discard(db, id: row[0], key: row[1])
            }
        }
        guard exists else { return }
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
        let current = try db.query("SELECT token FROM media.generations WHERE video=?", [item.video ? "1" : "0"]).first?.first ?? ""
        guard item.generation == current else { return false }
        let previous = try db.query("SELECT file,validator,digest,delivered FROM media.images WHERE asset=? AND movie=?",
                                    [item.id, item.role]).first
        let date = String(Date().timeIntervalSince1970)
        guard let image else {
            guard let previous, !item.validator.isEmpty, previous[1] == item.validator,
                  FileManager.default.fileExists(atPath: try file(previous[0]).path) else { return false }
            try db.run("UPDATE media.images SET validated=? WHERE file=?", [date, previous[0]])
            return true
        }
        let delivered = image.delivered ?? item.quality
        if item.fallback, let previous, previous[2] == image.digest, MediaQuality(column: previous[3]) == delivered {
            try db.run("UPDATE media.images SET validated=? WHERE file=?", [date, previous[0]])
            return true
        }
        let key = UUID().uuidString + image.suffix
        let path = try file(key)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let staged = image.download {
            guard try mediaCapacity().free >= MediaBudget.reserve else { throw CocoaError(.fileWriteOutOfSpace) }
            try FileManager.default.moveItem(at: staged.url, to: path)
        } else if let data = image.data {
            guard try mediaCapacity().available >= image.bytes else { throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: path, options: .atomic)
        } else { throw Catalog.Failure.invalid }
        do {
            try Task.checkCancellation()
            guard lease.valid else { throw CancellationError() }
            try db.run("""
                INSERT OR REPLACE INTO media.images(asset,file,version,bytes,digest,width,height,validator,validated,video,movie,requested,delivered)
                VALUES(?,?,?,?,?,?,?,?,?,?,?,\(item.quality.rawValue),\(delivered.rawValue))
                """, [item.id, key, item.version, String(image.bytes), image.digest,
                      String(image.width), String(image.height), validator, date, item.video ? "1" : "0",
                      item.role])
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
    private var pending: [String: [CheckedContinuation<MediaArtwork?, Never>]] = [:]

    private let onDiscard: @Sendable (String) -> Void

    init(store: LibraryIndexStore, onDiscard: @escaping @Sendable (String) -> Void = { _ in }) {
        self.store = store
        self.onDiscard = onDiscard
    }

    func data(_ id: String) async -> Data? { await image(id)?.data }

    func movie(_ id: String) async -> MediaDownload? {
        try? await store.localMovie(id, onDiscard: onDiscard)
    }

    func image(_ id: String) async -> MediaArtwork? {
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
        let hits = try? await store.localImages(Array(requests.keys), onDiscard: onDiscard)
        for (id, waiters) in requests {
            for waiter in waiters { waiter.resume(returning: hits?[id]) }
        }
    }
}
