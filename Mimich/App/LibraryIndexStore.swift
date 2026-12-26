import Foundation
import SQLite3
import Synchronization

/// Debug-only index lifecycle events. Log fixed labels and counts, never keys, URLs or raw errors.
enum LibraryIndexLog {
    static func event(_ message: @autoclosure () -> String) {
        #if DEBUG
        print("index \(message())")
        #endif
    }
}

/// Only these fields may cross the disk boundary. Never serialize a server response or an AssetItem.
struct IndexedAsset: Codable, Equatable, Sendable {
    let id: String
    let owner: String
    let video: Bool
    let favorite: Bool
    let ratio: Double
    var projection: String
    var taken: Date?
    var added: Date?
    var duration: Int?
    var liveVideo: String?
    var stackCount: Int?
    var thumbhash: String?
    var serverRevision: String?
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
        case photos = "photos-taken-desc-v1", videos = "videos-desc-v1"
        // The account's ungrouped timeline has different membership from the shared Photos grid.
        case library = "owned-timeline-v1"
    }

    struct Coverage: Sendable {
        var assets = 0
        var videos = 0
        var bytes: Int64 = 0
        var checked: [String: Date] = [:]
        var knownMonths = 0
        var lastSync: Date?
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

    private let directory: URL
    nonisolated let pauseKey: String
    private let binding: String
    private let owner: String
    private var retired = false
    private var lastOpening: [Feed: ContinuousClock.Instant] = [:]

    init(authorization: UUID, account: String, owner: String, base: URL = URL.applicationSupportDirectory) {
        directory = base.appending(path: "Mimich/LibraryIndex/\(authorization.uuidString)", directoryHint: .isDirectory)
        pauseKey = "libraryIndex.paused.\(authorization.uuidString)"
        binding = account
        self.owner = owner
    }

    func retire() throws {
        retired = true
        UserDefaults.standard.removeObject(forKey: pauseKey)
        try removeFiles()
        LibraryIndexLog.event("retire result=removed")
    }

    private func removeFiles() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    private func open() throws -> Catalog {
        guard !retired else { throw CancellationError() }
        do {
            var folder = directory
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            return try Catalog(url: folder.appending(path: "catalog.sqlite"), binding: binding)
        } catch Catalog.Failure.incompatible {
            // Remove only this rebuildable catalog. Offline Photos has a separate authorization directory.
            try removeFiles()
            LibraryIndexLog.event("reset reason=incompatible-catalog")
            throw Catalog.Failure.incompatible
        }
    }

    /// Only reads the small month directory. Never decode the whole catalog to update progress.
    func coverage() throws -> Coverage {
        let db = try open()
        var result = Coverage()
        for row in try db.query("SELECT bucket,count,videos,checked FROM coverage WHERE feed=?", [Feed.library.rawValue]) {
            result.knownMonths += 1
            guard let count = Int(row[1]), count > 0, let checked = Double(row[3]) else { continue }
            result.assets += count
            result.videos += Int(row[2]) ?? 0
            result.checked[row[0]] = Date(timeIntervalSince1970: checked)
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
        }
    }

    func opening(_ feed: Feed, lease: IndexLease) throws -> [Opening] {
        guard lease.valid, !Task.isCancelled else { return [] }
        let db = try open()
        let units = try db.query("""
            SELECT bucket, count, lease FROM coverage WHERE feed=? ORDER BY bucket DESC LIMIT 2
            """, [feed.rawValue])
        var budget = feed == .photos ? 500 : 250
        var result: [Opening] = []
        for unit in units {
            guard let count = Int(unit[1]), count > 0, count <= budget else { break }
            let data = try db.query("""
                SELECT a.payload, a.revision, m.taken FROM membership m JOIN assets a ON a.id=m.asset
                WHERE m.feed=? AND m.bucket=? ORDER BY m.ordinal LIMIT ?
                """, [feed.rawValue, unit[0], String(count + 1)])
            let decoder = JSONDecoder()
            let rows = try data.map { row in
                var item = try decoder.decode(IndexedAsset.self, from: Data(row[0].utf8))
                item.serverRevision = row[1].isEmpty ? nil : row[1]
                // Timeline buckets and video search can report different wall-clock dates.
                item.taken = Double(row[2]).map(Date.init(timeIntervalSinceReferenceDate:))
                return item
            }
            guard rows.count == count, rows.allSatisfy({ $0.owner == owner && !$0.id.isEmpty && $0.ratio > 0 }) else {
                LibraryIndexLog.event("read source=\(feed) stop=invalid-rows")
                break
            }
            result.append(Opening(rows: rows, key: unit[0], verified: unit[2] == lease.id))
            budget -= count
        }
        return lease.valid ? result : []
    }

    /// A complete directory authorizes removal of vanished months. A lazy month fetch never does.
    /// SQLite's rollback journal keeps the previous generation readable until the entire batch commits.
    func publish(_ feed: Feed, units: [Unit], directory: [String: Int]? = nil,
                 rebuilding: Bool = false, started: ContinuousClock.Instant? = nil, lease: IndexLease) throws {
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
                    if let count = directory[pair[0]], Int(pair[1]) == count || pair[1] == "0" {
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
            let previous = try db.statement("SELECT bucket FROM membership WHERE feed=? AND asset=?")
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
                    if row.projection == "unknown" || row.added == nil || feed == .library {
                        try richer.execute([row.id]) { fields in
                            guard let old = try? JSONDecoder().decode(IndexedAsset.self, from: Data(fields[0].utf8)) else { return }
                            if row.projection == "unknown" { summary.projection = old.projection }
                            if row.added == nil { summary.added = old.added }
                            if feed == .library { summary.stackCount = old.stackCount }
                        }
                    }
                    let payload = String(decoding: try encoder.encode(summary), as: UTF8.self)
                    var oldBucket: String?
                    try previous.execute([name, row.id]) { oldBucket = $0[0] }
                    if let oldBucket {
                        try db.run("INSERT OR REPLACE INTO coverage(feed,bucket,count,lease) VALUES(?,?,0,'')", [name, oldBucket])
                    }
                    try save.execute([row.id, payload, row.serverRevision ?? ""])
                    let taken = row.taken.map { String($0.timeIntervalSinceReferenceDate) } ?? ""
                    try member.execute([name, unit.key, String(ordinal), row.id, taken])
                }
            }
            try db.run("INSERT OR REPLACE INTO generations VALUES(?,?,?)",
                       [name, UUID().uuidString, String(Date().timeIntervalSince1970)])
        }
        if let started { lastOpening[feed] = started }
    }

    func invalidate(_ ids: Set<String>?) throws {
        guard !retired else { return }
        let db = try open()
        try db.transaction(nil) {
            if let ids {
                let dirty = try db.statement("""
                    UPDATE coverage SET count=0,lease='' WHERE (feed,bucket) IN
                    (SELECT feed,bucket FROM membership WHERE asset=?)
                    """)
                for id in ids { try dirty.execute([id]) }
                try db.run("DELETE FROM membership WHERE (feed,bucket) IN (SELECT feed,bucket FROM coverage WHERE count=0)")
            } else {
                try db.run("DELETE FROM coverage")
            }
            try db.run("UPDATE identity SET epoch=epoch+1")
        }
    }
}

/// Confined to a single actor call. No open connection or prepared statement survives retirement.
private final class Catalog {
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
