import Foundation
import SQLite3
import Synchronization

/// Debug-only index lifecycle events. Log fixed labels and counts, never keys, URLs or raw errors.
enum LibraryIndexLog {
    #if DEBUG
    static let tracing = ProcessInfo.processInfo.environment["MIMICH_TRACE_INDEX"] == "1"
    #endif

    static func event(_ message: @autoclosure () -> String, issue: Bool = false) {
        #if DEBUG
        guard issue || tracing else { return }
        print("index \(message())")
        #endif
    }
}

/// Only these fields may cross the disk boundary. Never serialize a server response or an AssetItem.
struct IndexedAsset: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let owner: String
    let video: Bool
    var favorite: Bool
    let ratio: Double
    var projection: String
    var taken: Date?
    var added: Date?
    var duration: Int?
    var liveVideo: String?
    var stackCount: Int?
    var thumbhash: String?
    var serverRevision: String?
    var latitude: Double?
    var longitude: Double?
    var city: String?
    var country: String?
}

/// Collection order comes from the collection endpoint. Joining through the owned catalog
/// on every read drops anything that has since left the visible timeline.
struct IndexedCollection: Codable, Sendable {
    enum Child: Hashable, Sendable {
        case person(String), tag(String), folder(String)

        var key: String {
            switch self {
            case .person(let id): "person:" + id
            case .tag(let id): "tag:" + id
            case .folder(let path): "folder:" + path
            }
        }
    }

    var revision: String?
    var months: [String: [String]] = [:]
    // The rail is complete even when only a few of its months have been visited.
    var directory: [String: Int]?

    static func key(_ id: String) -> String { "album:" + id }
    static func person(_ id: String, sort: String) -> String { "person:" + id + ":" + sort }
    static func tag(_ id: String, sort: String) -> String { "tag:" + id + ":" + sort }
    static func folder(_ path: String) -> String { "folder:" + path }
}

/// A request captures its lease before going to the network. Revocation is synchronous across windows.
final class IndexLease: Sendable {
    let id = UUID().uuidString
    private let active = Mutex(true)
    var valid: Bool { active.withLock { $0 } }
    func cancel() { active.withLock { $0 = false } }
}

actor LibraryIndexStore {
    enum Feed: String, Sendable {
        case photos = "photos-taken-desc-v1", photosOldest = "photos-taken-asc-v1"
        case added = "photos-added-desc-v1", addedOldest = "photos-added-asc-v1"
        case videos = "videos-desc-v1", videosOldest = "videos-asc-v1"
        // The account's ungrouped timeline has different membership from the shared Photos grid.
        case library = "owned-timeline-v1"

        var ascending: Bool { self == .photosOldest || self == .addedOldest || self == .videosOldest }
        var byUpload: Bool { self == .added || self == .addedOldest }
        var isVideoPage: Bool { self == .videos || self == .videosOldest }

        var reversedPhotos: Feed? {
            switch self {
            case .photos: .photosOldest
            case .photosOldest: .photos
            case .added: .addedOldest
            case .addedOldest: .added
            default: nil
            }
        }
    }

    struct Coverage: Sendable {
        var assets = 0
        var videos = 0
        var bytes: Int64 = 0
        var checked: [String: Date] = [:]
        var counts: [String: Int] = [:]
        var locations = 0
        var stacks = 0
        var details = 0
        var knownMonths = 0
        var uploadMonths = 0
        var lastSync: Date?

        func historicalChecks(_ months: [String], now: Date = .now) -> Set<String> {
            let cutoff = now.addingTimeInterval(-86400)
            let due = months.dropFirst(2).filter { key in
                guard let date = checked[key] else { return false }
                return date.timeIntervalSince1970 > 0 && date < cutoff
            }
            return Set(due.sorted { (checked[$0]!, $0) < (checked[$1]!, $1) }.prefix(2))
        }
    }

    struct Unit: Sendable {
        let key: String
        /// nil records a coverage gap. No partner details or counts are saved.
        let rows: [IndexedAsset]?
    }

    struct Opening: Sendable {
        let rows: [IndexedAsset]
        let key: String
        let verified: Bool
    }

    nonisolated let mediaDirectory: URL
    nonisolated let placeChoicesURL: URL
    nonisolated let downloadHistoryURL: URL
    nonisolated var downloadPartials: URL { downloadHistoryURL.deletingPathExtension() }
    nonisolated let downloadFolderKey: String
    enum TransferDirection: String { case uploads, downloads }

    nonisolated func transferLimit(_ direction: TransferDirection) -> Int {
        let value = UserDefaults.standard.integer(forKey: downloadFolderKey + "." + direction.rawValue)
        return TransferLimit.range.contains(value) ? value : TransferLimit.defaultValue
    }

    nonisolated func saveTransferLimit(_ value: Int, for direction: TransferDirection) {
        UserDefaults.standard.set(TransferLimit.clamped(value), forKey: downloadFolderKey + "." + direction.rawValue)
    }
    let mediaSpace: (@Sendable (URL) throws -> (free: Int64, available: Int64))?
    private let directory: URL
    nonisolated let pauseKey: String
    let binding: String
    private let owner: String
    private var retired = false
    private var lastOpening: [Feed: ContinuousClock.Instant] = [:]

    init(authorization: UUID, account: String, owner: String, base: URL = URL.applicationSupportDirectory,
         mediaBase: URL? = nil, mediaSpace: (@Sendable (URL) throws -> (free: Int64, available: Int64))? = nil) {
        self.mediaSpace = mediaSpace
        downloadHistoryURL = base.appending(path: "Mimich/Downloads/\(authorization.uuidString).json")
        downloadFolderKey = "downloads.folder.\(authorization.uuidString)"
        placeChoicesURL = base.appending(path: "Mimich/PlaceChoices/\(authorization.uuidString).json")
        mediaDirectory = (mediaBase ?? base).appending(path: "Mimich/Media/\(authorization.uuidString)", directoryHint: .isDirectory)
        directory = base.appending(path: "Mimich/LibraryIndex/\(authorization.uuidString)", directoryHint: .isDirectory)
        pauseKey = "libraryIndex.paused.\(authorization.uuidString)"
        binding = account
        self.owner = owner
    }

    func retire() throws {
        retired = true
        UserDefaults.standard.removeObject(forKey: pauseKey)
        UserDefaults.standard.removeObject(forKey: pauseKey + ".places")
        UserDefaults.standard.removeObject(forKey: downloadFolderKey)
        UserDefaults.standard.removeObject(forKey: downloadFolderKey + ".options")
        for direction in ["uploads", "downloads"] {
            UserDefaults.standard.removeObject(forKey: downloadFolderKey + "." + direction)
        }
        if FileManager.default.fileExists(atPath: downloadPartials.path) {
            try FileManager.default.removeItem(at: downloadPartials)
        }
        if FileManager.default.fileExists(atPath: downloadHistoryURL.path) {
            try FileManager.default.removeItem(at: downloadHistoryURL)
        }
        if FileManager.default.fileExists(atPath: placeChoicesURL.path) {
            try FileManager.default.removeItem(at: placeChoicesURL)
        }
        for key in ["enabled", "paused", "limit", "lastSync", "boundary", "shard", "photo", "video"] {
            UserDefaults.standard.removeObject(forKey: "media.\(mediaDirectory.lastPathComponent).\(key)")
        }
        if FileManager.default.fileExists(atPath: mediaDirectory.path) {
            try FileManager.default.removeItem(at: mediaDirectory)
        }
        try removeFiles()
        LibraryIndexLog.event("retire result=removed")
    }

    private func removeFiles() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    func open() throws -> Catalog {
        guard !retired else { throw CancellationError() }
        do {
            var folder = directory
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Even writing the same backup flag posts a filesystem notification on each catalog read.
            folder.removeCachedResourceValue(forKey: .isExcludedFromBackupKey)
            if try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup != true {
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try folder.setResourceValues(values)
            }
            return try Catalog(url: folder.appending(path: "catalog.sqlite"), binding: binding)
        } catch Catalog.Failure.incompatible {
            // Remove only the rebuildable catalog. Managed media has its own inventory.
            try removeFiles()
            LibraryIndexLog.event("reset reason=incompatible-catalog", issue: true)
            throw Catalog.Failure.incompatible
        }
    }

    /// Count indexed rows without decoding asset or detail payloads.
    func coverage() throws -> Coverage {
        let db = try open()
        var result = Coverage()
        for row in try db.query("SELECT bucket,count,videos,checked FROM coverage WHERE feed=?", [Feed.library.rawValue]) {
            result.knownMonths += 1
            guard let count = Int(row[1]), count > 0, let checked = Double(row[3]) else { continue }
            result.assets += count
            result.counts[row[0]] = count
            result.videos += Int(row[2]) ?? 0
            result.checked[row[0]] = Date(timeIntervalSince1970: checked)
        }
        let stats = try db.query("""
            SELECT (SELECT count(*) FROM coordinates), (SELECT count(*) FROM stackMembers WHERE asset=cover),
                   (SELECT count(DISTINCT strftime('%Y-%m-01',added,'unixepoch')) FROM facets),
                   (SELECT count(*) FROM metadata m JOIN facets f ON f.asset=m.key WHERE m.kind='detail')
            """, [])
        if let row = stats.first {
            result.locations = Int(row[0]) ?? 0
            result.stacks = Int(row[1]) ?? 0
            result.uploadMonths = Int(row[2]) ?? 0
            result.details = Int(row[3]) ?? 0
        }
        if let last = try db.query("SELECT validated FROM generations WHERE feed='last-sync'", []).first,
           let seconds = Double(last[0]) {
            result.lastSync = Date(timeIntervalSince1970: seconds)
        }
        let url = directory.appending(path: "catalog.sqlite")
        result.bytes = Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        return result
    }

    func finishSync(lease: IndexLease) throws -> Coverage {
        let db = try open()
        try db.transaction(lease) {
            // Build upload-month totals during the background pass. The launch
            // path never needs to scan or decode the entire asset catalog.
            // Replacing a capture month cascades to just its upload totals.
            let missing = try db.query("""
                SELECT bucket FROM coverage c WHERE feed=? AND count>0 AND NOT EXISTS
                    (SELECT 1 FROM uploadMonths u WHERE u.feed=c.feed AND u.taken=c.bucket)
                """, [Feed.library.rawValue])
            let aggregate = try db.statement("""
                INSERT INTO uploadMonths(feed,taken,bucket,count)
                SELECT m.feed,m.bucket,coalesce(strftime('%Y-%m-01',
                    json_extract(a.payload,'$.added') + \(Date.timeIntervalBetween1970AndReferenceDate), 'unixepoch'),''),COUNT(*)
                FROM membership m JOIN assets a ON a.id=m.asset
                WHERE m.feed=? AND m.bucket=? GROUP BY 1,2,3
                """)
            for month in missing {
                guard lease.valid, !Task.isCancelled else { throw CancellationError() }
                try aggregate.execute([Feed.library.rawValue, month[0]])
            }
            try db.run("DELETE FROM metadata WHERE kind='detail' AND key NOT IN (SELECT asset FROM facets)")
            try db.run("DELETE FROM stackMembers WHERE asset NOT IN (SELECT asset FROM facets)")
            try db.run("INSERT OR REPLACE INTO generations VALUES('last-sync-media','',0)")
            try db.run("INSERT OR REPLACE INTO generations VALUES('last-sync','',?)",
                       [String(Date().timeIntervalSince1970)])
        }
        return try coverage()
    }

    /// Keep saved metadata usable while making every month due, even after a pause or relaunch.
    func requestFullCheck(lease: IndexLease) throws {
        let db = try open()
        try db.transaction(lease) {
            try db.run("UPDATE coverage SET checked=0 WHERE feed=?", [Feed.library.rawValue])
            try db.run("UPDATE metadata SET expires=0 WHERE kind IN ('membership','detail')")
        }
    }

    /// Only date destinations and layout weights. Owned totals can seed the rail
    /// even before a particular Photos order has been opened, never grid membership.
    func railDirectory(_ feed: Feed, lease: IndexLease) throws -> [(id: String, count: Int)] {
        guard let reversed = feed.reversedPhotos, lease.valid, !Task.isCancelled else { return [] }
        let db = try open()
        let owned = feed.byUpload
            ? try db.query("SELECT bucket,SUM(count) FROM uploadMonths WHERE bucket<>'' GROUP BY bucket", [])
            : try db.query("SELECT bucket,count FROM coverage WHERE feed=? AND count>0", [Feed.library.rawValue])
        let weights = Dictionary(uniqueKeysWithValues: owned.map { ($0[0], Int($0[1]) ?? 0) })
        // A saved grid directory also includes stack and sharing decisions.
        // Reversing it is safe for month keys but never for asset rows.
        var rows = try db.query("SELECT bucket,count FROM coverage WHERE feed=?", [feed.rawValue])
        if rows.isEmpty { rows = try db.query("SELECT bucket,count FROM coverage WHERE feed=?", [reversed.rawValue]) }
        if rows.isEmpty { rows = owned }
        guard lease.valid, !Task.isCancelled else { return [] }
        return rows.sorted { feed.ascending ? $0[0] < $1[0] : $0[0] > $1[0] }.map { row in
            let count = Int(row[1]) ?? 0
            return (row[0], count > 0 ? count : max(1, weights[row[0]] ?? 0))
        }
    }

    func opening(_ feed: Feed, lease: IndexLease, allowLayoutPrefix: Bool = false) throws -> [Opening] {
        guard lease.valid, !Task.isCancelled else { return [] }
        let db = try open()
        let units = try db.query("""
            SELECT bucket, count, lease FROM coverage WHERE feed=? ORDER BY bucket \(feed.ascending ? "ASC" : "DESC") LIMIT 2
            """, [feed.rawValue])
        var budget = feed.isVideoPage ? 250 : 500
        var result: [Opening] = []
        for unit in units {
            guard budget > 0, let total = Int(unit[1]), total > 0 else { break }
            // A prefix can establish layout, never complete membership or a paging cursor.
            let partial = total > budget
            guard !partial || (allowLayoutPrefix && !feed.isVideoPage) else { break }
            let count = min(total, budget)
            let data = try db.query("""
                SELECT a.payload, a.revision, m.taken FROM membership m JOIN assets a ON a.id=m.asset
                WHERE m.feed=? AND m.bucket=? ORDER BY m.ordinal LIMIT ?
                """, [feed.rawValue, unit[0], String(partial ? count : count + 1)])
            let decoder = JSONDecoder()
            let rows = try data.map { row in
                var item = try decoder.decode(IndexedAsset.self, from: Data(row[0].utf8))
                item.serverRevision = row[1].isEmpty ? nil : row[1]
                // Timeline buckets and video search can report different wall-clock dates.
                item.taken = Double(row[2]).map(Date.init(timeIntervalSinceReferenceDate:))
                return item
            }
            guard rows.count == count, rows.allSatisfy({ $0.owner == owner && !$0.id.isEmpty && $0.ratio > 0 }) else {
                LibraryIndexLog.event("read source=\(feed) stop=invalid-rows", issue: true)
                break
            }
            result.append(Opening(rows: rows, key: unit[0], verified: !partial && unit[2] == lease.id))
            budget -= count
        }
        return lease.valid && !Task.isCancelled ? result : []
    }

    /// A complete directory authorizes removal of vanished months. A lazy month fetch never does.
    /// SQLite's rollback journal keeps the previous generation readable until the entire batch commits.
    func publish(_ feed: Feed, units: [Unit], directory: [String: Int]? = nil,
                 rebuilding: Bool = false, refreshDetails: Bool = false, started: ContinuousClock.Instant? = nil, lease: IndexLease) throws {
        guard lease.valid else { throw CancellationError() }
        // A second window can finish refreshing while the first waits for a scroll to end.
        if let started, let last = lastOpening[feed], started < last { return }
        let name = feed.rawValue
        let db = try open()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try db.transaction(lease) {
            if rebuilding {
                guard let directory, Set(units.map(\.key)) == Set(directory.keys) else { throw Catalog.Failure.invalid }
                try db.run("DELETE FROM coverage WHERE feed=?", [name])
            }
            if let directory {
                let existing = try db.query("SELECT bucket,count FROM coverage WHERE feed=?", [name])
                var unchanged = Set<String>()
                for pair in existing {
                    // A revised count schedules a refetch. Keep the last accepted month until it commits.
                    if let target = directory[pair[0]] {
                        if Int(pair[1]) != target {
                            try db.run("UPDATE coverage SET checked=0,lease='' WHERE feed=? AND bucket=?", [name, pair[0]])
                        }
                        unchanged.insert(pair[0])
                    } else {
                        try db.run("DELETE FROM coverage WHERE feed=? AND bucket=?", [name, pair[0]])
                    }
                }
                let gap = try db.statement("INSERT INTO coverage(feed,bucket,count,lease) VALUES(?,?,0,'')")
                for key in directory.keys where !unchanged.contains(key) { try gap.execute([name, key]) }
            }
            // Delete all old positions first so moves and swaps are order independent.
            for unit in units {
                try db.run("DELETE FROM coverage WHERE feed=? AND bucket=?", [name, unit.key])
            }
            let save = try db.statement("""
                INSERT INTO assets(id,payload,revision,changes) VALUES(?,?,?,1)
                ON CONFLICT(id) DO UPDATE SET payload=excluded.payload,
                    revision=coalesce(nullif(excluded.revision,''),assets.revision), changes=changes+1
                WHERE assets.payload<>excluded.payload OR (excluded.revision<>'' AND assets.revision<>excluded.revision)
                """)
            let member = try db.statement("INSERT INTO membership VALUES(?,?,?,?,?)")
            let position = try db.statement("INSERT INTO coordinates VALUES(?,?,?,?,?,?)")
            let facet = try db.statement("INSERT INTO facets VALUES(?,?,?,?,?,?,?)")
            let previous = try db.statement("SELECT bucket FROM membership WHERE feed=? AND asset=?")
            let refreshDetail = try db.statement("UPDATE metadata SET expires=0 WHERE kind='detail' AND key=?")
            let richer = try db.statement("SELECT payload FROM assets WHERE id=?")
            var seen = Set<String>()
            for unit in units {
                let rows = unit.rows ?? []
                guard directory == nil || directory?[unit.key] != nil,
                      unit.rows == nil || directory == nil || directory?[unit.key] == rows.count else { throw Catalog.Failure.invalid }
                let videos = feed == .library ? rows.count(where: \.video) : 0
                try db.run("INSERT INTO coverage(feed,bucket,count,lease,videos,checked) VALUES(?,?,?,?,?,?)",
                           [name, unit.key, String(rows.count), lease.id, String(videos), String(Date().timeIntervalSince1970)])
                for (ordinal, row) in rows.enumerated() {
                    guard lease.valid, !Task.isCancelled else { throw CancellationError() }
                    guard row.owner == owner, !row.id.isEmpty, row.ratio.isFinite, row.ratio > 0,
                          seen.insert(row.id).inserted else { throw Catalog.Failure.invalid }
                    var summary = row
                    summary.serverRevision = nil
                    var changed = false
                    try richer.execute([row.id]) { fields in
                        guard let old = try? JSONDecoder().decode(IndexedAsset.self, from: Data(fields[0].utf8)) else { return }
                        if row.projection == "unknown" { summary.projection = old.projection }
                        if row.added == nil { summary.added = old.added }
                        if feed == .library {
                            summary.stackCount = old.stackCount
                            changed = summary != old
                        } else {
                            summary.latitude = old.latitude
                            summary.longitude = old.longitude
                            summary.city = old.city
                            summary.country = old.country
                        }
                    }
                    if changed { try refreshDetail.execute([row.id]) }
                    let payload = String(decoding: try encoder.encode(summary), as: UTF8.self)
                    var oldBucket: String?
                    try previous.execute([name, row.id]) { oldBucket = $0[0] }
                    if let oldBucket {
                        try db.run("INSERT OR REPLACE INTO coverage(feed,bucket,count,lease) VALUES(?,?,0,'')", [name, oldBucket])
                    }
                    try save.execute([row.id, payload, row.serverRevision ?? ""])
                    let taken = row.taken.map { String($0.timeIntervalSinceReferenceDate) } ?? ""
                    try member.execute([name, unit.key, String(ordinal), row.id, taken])
                    if feed == .library {
                        try facet.execute([name, row.id, unit.key, String(ordinal),
                                           summary.added.map { String($0.timeIntervalSince1970) } ?? "",
                                           row.video ? "1" : "0", row.favorite ? "1" : "0"])
                        if let lat = row.latitude, let lon = row.longitude, (-90...90).contains(lat), (-180...180).contains(lon) {
                            try position.execute([name, row.id, String(lat), String(lon), row.city ?? "", row.country ?? ""])
                        }
                    }
                }
                if feed == .library, refreshDetails {
                    try db.run("""
                        UPDATE metadata SET expires=0 WHERE kind='detail'
                        AND key IN (SELECT asset FROM facets WHERE bucket=?)
                        """, [unit.key])
                }
            }
            if feed == .library { try db.run("DELETE FROM generations WHERE feed='last-sync-media'") }
            try db.run("INSERT OR REPLACE INTO generations VALUES(?,?,?)",
                       [name, UUID().uuidString, String(Date().timeIntervalSince1970)])
        }
        if let started { lastOpening[feed] = started }
    }

    struct Selection: Equatable, Sendable {
        var feed: Feed = .photos
        var favorites = false
        var camera = false
        var videos: Bool?
        var missingLocation = false

        fileprivate var bucket: String {
            feed.byUpload ? "strftime('%Y-%m-01', f.added, 'unixepoch')" : "f.bucket"
        }

        fileprivate var filter: String {
            var conditions = ["(s.cover IS NULL OR s.cover=f.asset)"]
            if feed.byUpload { conditions.append("typeof(f.added) IN ('real','integer')") }
            if favorites { conditions.append("f.favorite=1") }
            if camera { conditions.append("f.asset IN (SELECT asset FROM cameraInfo WHERE present=1)") }
            if let videos { conditions.append(videos ? "f.video=1" : "f.video=0") }
            if missingLocation { conditions.append("NOT EXISTS (SELECT 1 FROM coordinates WHERE asset=f.asset)") }
            return conditions.joined(separator: " AND ")
        }
    }

    // Recheck membership and the version observed before the fetch inside the write transaction.
    func saveDetails<T: Encodable & Sendable>(_ details: [String: T], versions: [String: String]? = nil,
                                              lease: IndexLease) throws {
        guard !details.isEmpty else { return }
        let db = try open()
        try db.transaction(lease) {
            let insert = try db.statement("""
                INSERT OR REPLACE INTO metadata(kind,key,payload,expires)
                SELECT 'detail',a.id,?,? FROM assets a JOIN facets f ON f.asset=a.id
                WHERE a.id=? AND (?='' OR a.changes=CAST(? AS INTEGER))
                """)
            let encoder = JSONEncoder()
            let expiry = String(Date().addingTimeInterval(86400).timeIntervalSince1970)
            for (id, detail) in details {
                guard lease.valid, !Task.isCancelled else { throw CancellationError() }
                let version = versions?[id] ?? ""
                if versions != nil && version.isEmpty { continue }
                try insert.execute([String(decoding: try encoder.encode(detail), as: UTF8.self), expiry, id, version, version])
            }
        }
    }

    /// An expired detail is a refresh checkpoint. Its last good value stays available offline.
    func pendingDetails() throws -> [(id: String, version: String)] {
        try open().query("""
            SELECT f.asset,a.changes FROM facets f JOIN assets a ON a.id=f.asset
            LEFT JOIN metadata m ON m.kind='detail' AND m.key=f.asset
            WHERE m.key IS NULL OR m.expires=0 OR NOT EXISTS (SELECT 1 FROM cameraInfo c WHERE c.asset=f.asset) OR
                (m.expires<=? AND f.bucket IN (SELECT bucket FROM coverage WHERE feed=? ORDER BY bucket DESC LIMIT 2))
            ORDER BY f.bucket DESC,f.ordinal
            """, [String(Date().timeIntervalSince1970), Feed.library.rawValue]).map { ($0[0], $0[1]) }
    }

    /// A confirmed edit must update both the filter and the hearts in saved tiles.
    func updateFavorites(_ ids: [String], value: Bool) throws {
        let db = try open()
        let keys = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        try db.transaction(nil) {
            try db.run("UPDATE facets SET favorite=? WHERE asset IN (SELECT value FROM json_each(?))",
                       [value ? "1" : "0", keys])
            try db.run("""
                UPDATE assets SET payload=json_set(payload,'$.favorite',json(?)),changes=changes+1
                WHERE id IN (SELECT value FROM json_each(?))
                """, [value ? "true" : "false", keys])
        }
    }

    /// A failed replacement leaves the previous grouping intact.
    struct Stack: Sendable {
        let cover: String
        let members: [String]
    }

    func replaceStacks(_ stacks: [Stack], lease: IndexLease) throws {
        let db = try open()
        try db.transaction(lease) {
            try db.run("DELETE FROM stackMembers")
            let save = try db.statement("""
                INSERT INTO stackMembers SELECT asset,?,? FROM facets WHERE asset=?
                AND EXISTS (SELECT 1 FROM facets WHERE asset=?)
                """)
            for stack in stacks {
                guard !stack.cover.isEmpty, stack.members.contains(stack.cover) else { throw Catalog.Failure.invalid }
                for member in stack.members {
                    guard lease.valid, !Task.isCancelled else { throw CancellationError() }
                    try save.execute([stack.cover, String(stack.members.count), member, stack.cover])
                }
            }
            try db.run("INSERT OR REPLACE INTO generations VALUES('stacks','',?)", [String(Date().timeIntervalSince1970)])
        }
    }

    /// Only the owned facet table supplies local membership. A previously visited shared feed
    /// cannot bring a removed item back into the library. Return nil until grouping is available.
    func localDirectory(_ selection: Selection, lease: IndexLease) throws -> [(id: String, count: Int)]? {
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        let db = try open()
        guard try !db.query("SELECT 1 FROM generations WHERE feed='stacks'", []).isEmpty else { return nil }
        if selection.camera, try !db.query("""
            SELECT 1 FROM facets f WHERE NOT EXISTS (SELECT 1 FROM cameraInfo c WHERE c.asset=f.asset) LIMIT 1
            """, []).isEmpty { return nil }
        if selection.camera || selection.favorites || selection.videos != nil {
            // A missing month cannot establish a complete filtered rail or an empty result.
            if try !db.query("SELECT 1 FROM coverage WHERE feed=? AND count=0 LIMIT 1", [Feed.library.rawValue]).isEmpty {
                return nil
            }
        }
        let rows = try db.query("""
            SELECT \(selection.bucket),count(*) FROM facets f LEFT JOIN stackMembers s ON f.asset=s.asset
            WHERE \(selection.filter) GROUP BY 1 ORDER BY 1 \(selection.feed.ascending ? "ASC" : "DESC")
            """, [])
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        return rows.compactMap { row in
            guard !row[0].isEmpty, let count = Int(row[1]) else { return nil }
            return (row[0], count)
        }
    }

    static let localPageSize = 500

    func localRows(_ selection: Selection, month: String, offset: Int = 0, limit: Int = localPageSize,
                   lease: IndexLease) throws -> [IndexedAsset] {
        guard lease.valid, !Task.isCancelled, offset >= 0, (1...Self.localPageSize).contains(limit) else { throw CancellationError() }
        let db = try open()
        let direction = selection.feed.ascending ? "ASC" : "DESC"
        let capture = selection.feed.ascending ? "f.bucket ASC,f.ordinal DESC" : "f.bucket DESC,f.ordinal ASC"
        // Prefer the server's exact rank when upload and capture times collide.
        let order = selection.feed.byUpload
            ? "f.added \(direction), CAST(m.taken AS REAL) \(direction), exact.ordinal IS NULL, exact.ordinal, \(capture)"
            : capture
        let rows = try db.query("""
            SELECT a.payload,m.taken,s.size,a.revision,f.favorite FROM facets f
            JOIN membership m ON m.feed=f.feed AND m.asset=f.asset
            JOIN assets a ON a.id=f.asset
            LEFT JOIN stackMembers s ON f.asset=s.asset
            LEFT JOIN membership exact ON exact.feed=? AND exact.asset=f.asset AND exact.bucket=?
            WHERE \(selection.bucket)=? AND \(selection.filter)
                AND EXISTS (SELECT 1 FROM generations WHERE feed='stacks')
            ORDER BY \(order) LIMIT ? OFFSET ?
            """, [selection.feed.rawValue, month, month, String(limit), String(offset)])
        let decoder = JSONDecoder()
        return try rows.map { fields in
            guard lease.valid, !Task.isCancelled else { throw CancellationError() }
            var row = try decoder.decode(IndexedAsset.self, from: Data(fields[0].utf8))
            guard row.owner == owner, !row.id.isEmpty, row.ratio > 0 else { throw Catalog.Failure.invalid }
            row.taken = Double(fields[1]).map(Date.init(timeIntervalSinceReferenceDate:))
            row.stackCount = Int(fields[2])
            row.favorite = fields[4] == "1"
            row.serverRevision = fields[3].isEmpty ? nil : fields[3]
            return row
        }
    }

    /// The same owned rows back search, the map date range and a cluster's grid.
    /// Keep these queries independent of the network and of shared collection membership.
    struct LocalFilter: Sendable {
        var favorites = false
        var camera = false
        var after: Date?
        var before: Date?
        var video: Bool?
        var city = ""
        var country = ""
        var bounds: [Double]?
        var oldest = false
    }

    func filteredAssets(_ filter: LocalFilter, members: Set<String>? = nil, lease: IndexLease) throws -> [String] {
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        var conditions = ["1"]
        var values: [String] = []
        func match(_ expression: String, _ value: String) {
            conditions.append(expression)
            values.append(value)
        }
        if filter.favorites { conditions.append("f.favorite=1") }
        if filter.camera { conditions.append("f.asset IN (SELECT asset FROM cameraInfo WHERE present=1)") }
        if let video = filter.video { conditions.append(video ? "f.video=1" : "f.video=0") }
        if !filter.city.isEmpty { match("c.city=? COLLATE NOCASE", filter.city) }
        if !filter.country.isEmpty { match("c.country=? COLLATE NOCASE", filter.country) }
        if let date = filter.after { match("m.taken!='' AND CAST(m.taken AS REAL)>=CAST(? AS REAL)", String(date.timeIntervalSinceReferenceDate)) }
        if let date = filter.before { match("m.taken!='' AND CAST(m.taken AS REAL)<CAST(? AS REAL)", String(date.timeIntervalSinceReferenceDate)) }
        if let bounds = filter.bounds {
            guard bounds.count == 4 else { return [] }
            match("c.lon>=CAST(? AS REAL)", String(bounds[0]))
            match("c.lat>=CAST(? AS REAL)", String(bounds[1]))
            match("c.lon<=CAST(? AS REAL)", String(bounds[2]))
            match("c.lat<=CAST(? AS REAL)", String(bounds[3]))
        }
        if let members {
            guard !members.isEmpty else { return [] }
            match("f.asset IN (SELECT value FROM json_each(?))", String(decoding: try JSONEncoder().encode(members), as: UTF8.self))
        }
        let order = filter.oldest ? "f.bucket ASC,f.ordinal DESC" : "f.bucket DESC,f.ordinal"
        let rows = try open().query("""
            SELECT f.asset FROM facets f JOIN membership m ON m.feed=f.feed AND m.asset=f.asset
            LEFT JOIN coordinates c ON c.asset=f.asset
            WHERE \(conditions.joined(separator: " AND ")) ORDER BY \(order)
            """, values)
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        return rows.map { $0[0] }
    }

    func locationMonths(favorites: Bool, lease: IndexLease) throws -> [(String, Int)] {
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        return try open().query("""
            SELECT f.bucket,COUNT(*) FROM coordinates c JOIN facets f ON f.asset=c.asset
            WHERE (?='0' OR f.favorite=1) GROUP BY f.bucket
            """, [favorites ? "1" : "0"]).map { ($0[0], Int($0[1]) ?? 0) }
    }

    struct Location: Sendable {
        let id: String
        let latitude: Double
        let longitude: Double
        let city: String?
        let country: String?
    }

    func locations(favorites: Bool, lease: IndexLease) throws -> [Location] {
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        return try open().query("""
            SELECT c.asset,lat,lon,city,country FROM coordinates c JOIN facets f ON f.asset=c.asset
            WHERE (?='0' OR f.favorite=1) ORDER BY f.bucket DESC,f.ordinal
            """, [favorites ? "1" : "0"]).compactMap { row in
            guard let latitude = Double(row[1]), let longitude = Double(row[2]) else { return nil }
            return Location(id: row[0], latitude: latitude, longitude: longitude,
                            city: row[3].isEmpty ? nil : row[3], country: row[4].isEmpty ? nil : row[4])
        }
    }

    enum Record: String, Sendable {
        case albums, tags, folders, people, memories, detail, place, collection
        case restrictedTimeline, partners, sharedLinks, sharedAlbums, enabledCards, membership
    }

    // These records share SQLite pages. Measure their UTF-8 content only when Storage is visible.
    func metadataBytes(_ kind: Record, lease: IndexLease) throws -> Int64? {
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        let rows = try open().query("""
            SELECT coalesce(sum(length(CAST(key AS BLOB)) + length(CAST(payload AS BLOB))), 0)
            FROM metadata WHERE kind IN (?, ?)
            """, [kind.rawValue, kind == .place ? "placeStatus" : kind.rawValue])
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        return rows.first?.first.flatMap(Int64.init)
    }

    func cached<T: Decodable & Sendable>(_ type: T.Type, kind: Record, key: String = "", lease: IndexLease) throws -> T? {
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        let db = try open()
        let rows = try db.query("""
            SELECT payload FROM metadata WHERE kind=? AND key=? AND (kind IN ('detail','place') OR expires>?)
                AND (kind!='detail' OR EXISTS (SELECT 1 FROM facets WHERE asset=metadata.key))
            """, [kind.rawValue, key, String(Date().timeIntervalSince1970)])
        guard let payload = rows.first?.first, lease.valid else { return nil }
        return try JSONDecoder().decode(type, from: Data(payload.utf8))
    }

    func save<T: Encodable & Sendable>(_ value: T, kind: Record, key: String = "", lease: IndexLease,
                                      children: [IndexedCollection.Child]? = nil) throws {
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        let db = try open()
        let payload = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        let now = Date().timeIntervalSince1970
        let expiry: Double
        switch kind {
        case .enabledCards, .people, .tags, .folders: expiry = Date.distantFuture.timeIntervalSince1970
        case .detail, .membership: expiry = now + 86400 // Refresh deadline. Keep the accepted IDs readable offline.
        case .place: expiry = now + 90 * 86400 // Refresh deadline only. Keep the last successful name readable.
        default: expiry = now + 7 * 86400
        }
        try db.transaction(lease) {
            if kind == .detail, try db.query("SELECT 1 FROM facets WHERE asset=?", [key]).isEmpty { return }
            if let children {
                let prefix: String
                switch kind {
                case .people: prefix = "person:"
                case .tags: prefix = "tag:"
                case .folders: prefix = "folder:"
                default: throw Catalog.Failure.invalid
                }
                let retained = String(decoding: try JSONEncoder().encode(children.map(\.key)), as: UTF8.self)
                try db.run("""
                    DELETE FROM metadata WHERE kind='membership' AND key LIKE ?
                    AND key NOT IN (SELECT value FROM json_each(?))
                    """, [prefix + "%", retained])
            }
            if kind != .membership && kind != .place {
                try db.run("DELETE FROM metadata WHERE expires<=? AND kind NOT IN ('membership','detail','place')", [String(now)])
            }
            try db.run("INSERT OR REPLACE INTO metadata VALUES(?,?,?,?)", [kind.rawValue, key, payload, String(expiry)])
            if kind == .place {
                try db.run("DELETE FROM metadata WHERE kind='placeStatus' AND key=?", [key])
                return
            }
            guard kind != .detail, kind != .collection, kind != .membership else { return }
            try db.run("""
                DELETE FROM metadata WHERE rowid IN
                  (SELECT rowid FROM metadata WHERE kind=? ORDER BY expires DESC LIMIT -1 OFFSET 2000)
                """, [kind.rawValue])
        }
    }

    func freshMembershipKeys(lease: IndexLease) throws -> Set<String> {
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        return try Set(open().query("SELECT key FROM metadata WHERE kind='membership' AND expires>?",
                                    [String(Date().timeIntervalSince1970)]).map { $0[0] })
    }

    /// One complete ID list supplies both sort axes. A missing record differs from a verified empty list.
    func indexedMembership(_ child: IndexedCollection.Child, byUpload: Bool, lease: IndexLease) throws -> IndexedCollection? {
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        let db = try open()
        guard let payload = try db.query("SELECT payload FROM metadata WHERE kind='membership' AND key=?",
                                         [child.key]).first?.first else { return nil }
        let selection = Selection(feed: byUpload ? .added : .photos)
        let order = byUpload ? "f.added DESC, CAST(m.taken AS REAL) DESC, f.bucket DESC, f.ordinal" : "f.bucket DESC, f.ordinal"
        let folder = if case .folder = child { true } else { false }
        let rows = try db.query("""
            SELECT \(selection.bucket), f.asset FROM json_each(?) j
            JOIN facets f ON f.asset=j.value
            JOIN membership m ON m.feed=f.feed AND m.asset=f.asset
            LEFT JOIN stackMembers s ON f.asset=s.asset
            WHERE \(folder ? "1" : selection.filter)
            ORDER BY \(folder ? "j.key" : order)
            """, [payload])
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        var result = IndexedCollection()
        for row in rows { result.months[row[0], default: []].append(row[1]) }
        return result
    }

    /// A collection can only reference the current owned timeline. Never persist copies of its assets.
    func members(_ ids: [String], lease: IndexLease) throws -> [IndexedAsset] {
        guard !ids.isEmpty, lease.valid, !Task.isCancelled else { return [] }
        let ordered = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        let rows = try open().query("""
            SELECT a.payload,m.taken FROM json_each(?) j JOIN facets f ON f.asset=j.value
            JOIN membership m ON m.feed=f.feed AND m.asset=f.asset JOIN assets a ON a.id=f.asset ORDER BY j.key
            """, [ordered])
        let decoder = JSONDecoder()
        return try rows.map { fields in
            guard lease.valid, !Task.isCancelled else { throw CancellationError() }
            var item = try decoder.decode(IndexedAsset.self, from: Data(fields[0].utf8))
            guard item.owner == owner else { throw Catalog.Failure.invalid }
            item.taken = Double(fields[1]).map(Date.init(timeIntervalSinceReferenceDate:))
            return item
        }
    }

    func updateDirectory(key: String, counts: [String: Int], lease: IndexLease) throws {
        var collection = try cached(IndexedCollection.self, kind: .collection, key: key, lease: lease) ?? IndexedCollection()
        collection.months = collection.months.filter { counts[$0.key] == $0.value.count }
        collection.directory = counts
        try save(collection, kind: .collection, key: key, lease: lease)
    }

    func updateCollection(key: String, month: String, ids: [String], lease: IndexLease) throws {
        var collection = try cached(IndexedCollection.self, kind: .collection, key: key, lease: lease) ?? IndexedCollection()
        if let directory = collection.directory, directory[month] == nil { return }
        collection.months[month] = ids
        try save(collection, kind: .collection, key: key, lease: lease)
    }

    func clearMetadata() throws {
        try open().run("DELETE FROM metadata WHERE kind IN ('detail','place','placeStatus')")
    }

    func invalidate(_ ids: Set<String>?) throws {
        guard !retired else { return }
        let db = try open()
        try db.transaction(nil) {
            if let ids {
                let clearUploads = try db.statement("""
                    DELETE FROM uploadMonths WHERE taken IN
                        (SELECT bucket FROM membership WHERE feed=? AND asset=?)
                    """)
                let dirty = try db.statement("""
                    UPDATE coverage SET count=0,lease='' WHERE (feed,bucket) IN
                    (SELECT feed,bucket FROM membership WHERE asset=?)
                    """)
                let clearDetails = try db.statement("DELETE FROM metadata WHERE kind='detail' AND key=?")
                for id in ids {
                    try clearDetails.execute([id])
                    try clearUploads.execute([Feed.library.rawValue, id])
                    try dirty.execute([id])
                }
                try db.run("DELETE FROM membership WHERE (feed,bucket) IN (SELECT feed,bucket FROM coverage WHERE count=0)")
                // Keep ID-only collection memberships. Their join excludes removed rows immediately.
                // Place results are shared by exact lookup key. Only the links from removed coordinates disappear.
                try db.run("DELETE FROM metadata WHERE kind IN ('albums','memories','restrictedTimeline','sharedAlbums')")
            } else {
                try db.run("DELETE FROM coverage")
                try db.run("DELETE FROM cameraInfo")
                try db.run("DELETE FROM generations WHERE feed IN ('stacks','last-sync')")
                try db.run("DELETE FROM metadata")
            }
            try db.run("DELETE FROM generations WHERE feed='last-sync-media'")
            try db.run("UPDATE identity SET epoch=epoch+1")
        }
    }
}

/// Confined to a single actor call. No open connection or prepared statement survives retirement.
final class Catalog {
    enum Failure: Error { case incompatible, invalid, storage }
    private let db: OpaquePointer

    init(url: URL, binding: String) throws {
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw Failure.storage
        }
        db = handle
        try run("PRAGMA foreign_keys=ON")
        let version = try query("PRAGMA user_version", []).first?.first
        if version == "0" {
            try transaction(nil) {
                try run("CREATE TABLE identity(binding TEXT PRIMARY KEY, epoch INTEGER)")
                try run("INSERT INTO identity VALUES(?,0)", [binding])
                try run("CREATE TABLE generations(feed TEXT PRIMARY KEY, generation TEXT, validated REAL)")
                try run("CREATE TABLE coverage(feed TEXT,bucket TEXT,count INTEGER,lease TEXT,videos INTEGER,checked REAL,PRIMARY KEY(feed,bucket))")
                try run("CREATE TABLE assets(id TEXT PRIMARY KEY,payload TEXT,revision TEXT,changes INTEGER)")
                try run("""
                    CREATE TABLE membership(feed TEXT,bucket TEXT,ordinal INTEGER,asset TEXT REFERENCES assets(id),taken TEXT,
                        PRIMARY KEY(feed,bucket,ordinal), UNIQUE(feed,asset),
                        FOREIGN KEY(feed,bucket) REFERENCES coverage(feed,bucket) ON DELETE CASCADE)
                    """)
                try run("CREATE INDEX membership_asset ON membership(asset)")
                try run("CREATE TABLE detached(id TEXT PRIMARY KEY)")
                try run("""
                    CREATE TRIGGER detach AFTER DELETE ON membership
                    BEGIN INSERT OR IGNORE INTO detached VALUES(OLD.asset); END
                    """)
                try run("PRAGMA user_version=2")
            }
        } else {
            guard version == "1" || version == "2", try query("SELECT binding FROM identity", []) == [[binding]] else { throw Failure.incompatible }
            if version == "1" {
                try transaction(nil) {
                    try run("ALTER TABLE coverage ADD COLUMN videos INTEGER")
                    try run("ALTER TABLE coverage ADD COLUMN checked REAL")
                    try run("PRAGMA user_version=2")
                }
            }
        }
        try run("""
            CREATE TABLE IF NOT EXISTS uploadMonths(feed TEXT,taken TEXT,bucket TEXT,count INTEGER,
                PRIMARY KEY(feed,taken,bucket), FOREIGN KEY(feed,taken) REFERENCES coverage(feed,bucket) ON DELETE CASCADE)
            """)
        try run("""
            CREATE TABLE IF NOT EXISTS metadata(kind TEXT,key TEXT,payload TEXT,expires REAL,
                PRIMARY KEY(kind,key))
            """)
        try run("""
            CREATE TRIGGER IF NOT EXISTS expireChangedDetail AFTER UPDATE OF payload,revision ON assets
            WHEN OLD.revision<>NEW.revision OR json_extract(OLD.payload,'$.thumbhash') IS NOT json_extract(NEW.payload,'$.thumbhash')
            BEGIN DELETE FROM metadata WHERE kind='detail' AND key=NEW.id; END
            """)
        try run("""
            CREATE INDEX IF NOT EXISTS metadata_expiry ON metadata(kind,expires)
            """)
        try run("""
            CREATE TABLE IF NOT EXISTS coordinates(feed TEXT,asset TEXT PRIMARY KEY,lat REAL,lon REAL,city TEXT,country TEXT,
                FOREIGN KEY(feed,asset) REFERENCES membership(feed,asset) ON DELETE CASCADE)
            """)
        try run("""
            CREATE TABLE IF NOT EXISTS stackMembers(asset TEXT PRIMARY KEY,cover TEXT,size INTEGER)
            """)
        try run("""
            CREATE TABLE IF NOT EXISTS facets(feed TEXT,asset TEXT PRIMARY KEY,bucket TEXT,ordinal INTEGER,added REAL,video INTEGER,favorite INTEGER,
                FOREIGN KEY(feed,asset) REFERENCES membership(feed,asset) ON DELETE CASCADE)
            """)
        try run("""
            CREATE TABLE IF NOT EXISTS cameraInfo(asset TEXT PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,present INTEGER)
            """)
        try run("""
            CREATE TRIGGER IF NOT EXISTS indexDetailCamera AFTER INSERT ON metadata WHEN NEW.kind='detail'
            BEGIN
                INSERT OR REPLACE INTO cameraInfo VALUES(NEW.key,
                    length(trim(coalesce(json_extract(NEW.payload,'$.exif.make'),'') ||
                                coalesce(json_extract(NEW.payload,'$.exif.model'),''),char(9,10,13,32)))>0);
            END
            """)
        try run("""
            CREATE TRIGGER IF NOT EXISTS removeDetailCamera AFTER DELETE ON metadata WHEN OLD.kind='detail'
            BEGIN DELETE FROM cameraInfo WHERE asset=OLD.key; END
            """)
        try run("CREATE INDEX IF NOT EXISTS byCapture ON facets(bucket,ordinal)")
        try run("CREATE INDEX IF NOT EXISTS metadataExpiry ON metadata(expires)")
        try run("CREATE INDEX IF NOT EXISTS byUploadMonth ON facets(strftime('%Y-%m-01',added,'unixepoch'),added)")
        // Upgrade existing checkpoints once. Missing GPS data is refreshed by the next background pass.
        if try query("SELECT 1 FROM generations WHERE feed='facets-v1'", []).isEmpty {
            try transaction(nil) {
                try run("""
                    INSERT INTO facets SELECT m.feed,m.asset,m.bucket,m.ordinal,
                        coalesce(json_extract(a.payload,'$.added') + \(Date.timeIntervalBetween1970AndReferenceDate),''),
                        json_extract(a.payload,'$.video'),json_extract(a.payload,'$.favorite')
                    FROM membership m JOIN assets a ON a.id=m.asset WHERE m.feed=?
                    """, [LibraryIndexStore.Feed.library.rawValue])
                try run("UPDATE coverage SET checked=0 WHERE feed=?", [LibraryIndexStore.Feed.library.rawValue])
                try run("INSERT INTO generations VALUES('facets-v1','',0)")
            }
        }
    }

    deinit { sqlite3_close(db) }

    func transaction(_ lease: IndexLease?, _ work: () throws -> Void) throws {
        try run("BEGIN IMMEDIATE")
        do {
            try work()
            try run("DELETE FROM assets WHERE id IN (SELECT id FROM detached) AND NOT EXISTS (SELECT 1 FROM membership WHERE asset=assets.id)")
            try run("DELETE FROM detached")
            guard lease?.valid != false, lease == nil || !Task.isCancelled else { throw CancellationError() }
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    func statement(_ sql: String) throws -> Statement { try Statement(db, sql) }
    func run(_ sql: String, _ args: [String] = []) throws { try statement(sql).execute(args) }
    func query(_ sql: String, _ args: [String]) throws -> [[String]] {
        var result: [[String]] = []
        try statement(sql).execute(args) { result.append($0) }
        return result
    }

    final class Statement {
        private let pointer: OpaquePointer
        init(_ db: OpaquePointer, _ sql: String) throws {
            var value: OpaquePointer?
            let code = sqlite3_prepare_v2(db, sql, -1, &value, nil)
            guard code == SQLITE_OK, let value else { throw Self.error(code) }
            pointer = value
        }

        deinit { sqlite3_finalize(pointer) }

        private static func error(_ code: Int32) -> Failure {
            code == SQLITE_CORRUPT || code == SQLITE_NOTADB ? .incompatible : .storage
        }

        func execute(_ args: [String], row: (([String]) -> Void)? = nil) throws {
            defer { sqlite3_reset(pointer) }
            for (i, arg) in args.enumerated() {
                let code = sqlite3_bind_text(pointer, Int32(i + 1), arg, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                guard code == SQLITE_OK else { throw Self.error(code) }
            }
            while true {
                switch sqlite3_step(pointer) {
                case SQLITE_DONE: return
                case SQLITE_ROW:
                    row?((0..<sqlite3_column_count(pointer)).map { sqlite3_column_text(pointer, $0).map { String(cString: $0) } ?? "" })
                case let code: throw Self.error(code)
                }
            }
        }
    }
}
