import Foundation
import SQLite3

struct OfflinePhoto: Codable, Identifiable, Sendable {
    let id: String
    let date: Date?
    let isVideo: Bool
    let isFavorite: Bool
    var imageName: String?
    var previewName: String?
    var playbackName: String?
    var assetRevision: String?
}

actor OfflinePhotoStore {
    static let pageSize = 120
    static let limit = 800
    static let byteBudget: Int64 = 2 << 30

    enum Scope: String, CaseIterable, Identifiable {
        case photos, videos, favorites
        var id: Self { self }

        var title: LocalizedStringResource {
            switch self {
            case .photos: "Photos"
            case .videos: "Videos"
            case .favorites: "Favorites"
            }
        }

        var predicate: String {
            switch self {
            case .photos: ""
            case .videos: "WHERE json_extract(CAST(payload AS TEXT), '$.isVideo')"
            case .favorites: "WHERE json_extract(CAST(payload AS TEXT), '$.isFavorite')"
            }
        }
    }

    struct Snapshot: Sendable {
        let directory: URL
        let date: Date
        let count: Int
        let previewCount: Int
        let playbackCount: Int

        func file(_ name: String?) -> URL? {
            guard let name, name == URL(filePath: name).lastPathComponent,
                  UUID(uuidString: URL(filePath: name).deletingPathExtension().lastPathComponent) != nil else { return nil }
            return directory.appending(path: name)
        }
    }

    struct Draft: Sendable {
        let revision: UUID
        let directory: URL
    }

    private let root: URL
    private var revision = UUID()
    private var mutations = Set<UUID>()
    private var retired = false
    private var draft: Draft?
    nonisolated var placeCacheFile: URL { root.appending(path: "places-v1.json") }

    init(authorization: UUID, base: URL = URL.applicationSupportDirectory) {
        root = base.appending(path: "Mimmich/Offline/\(authorization.uuidString)", directoryHint: .isDirectory)
    }

    func snapshot() throws -> Snapshot? {
        guard !writesBlocked, let id = try? String(contentsOf: pointer, encoding: .utf8), UUID(uuidString: id) != nil else { return nil }
        let directory = root.appending(path: id, directoryHint: .isDirectory)
        return try database(at: directory, readOnly: true) { db in
            guard let info = try read(db, "SELECT payload FROM snapshot LIMIT 1").first else { return nil }
            let metadata = try JSONDecoder().decode(Index.self, from: info)
            guard metadata.count == 0 || metadata.buckets?.isEmpty == false else { return nil }
            return Snapshot(directory: directory, date: metadata.date, count: metadata.count,
                            previewCount: metadata.previewCount ?? 0, playbackCount: metadata.playbackCount ?? 0)
        }
    }

    func page(_ snapshot: Snapshot, in scope: Scope = .photos, from offset: Int = 0) throws -> [OfflinePhoto] {
        guard !writesBlocked, isCurrent(snapshot) else { return [] }
        let start = max(0, min(offset, Self.limit))
        return try database(at: snapshot.directory, readOnly: true) { db in
            let decoder = JSONDecoder()
            return try read(db, "SELECT payload FROM photos \(scope.predicate) ORDER BY position LIMIT \(Self.pageSize) OFFSET \(start)")
                .map { try decoder.decode(OfflinePhoto.self, from: $0) }
        }
    }

    func coveredBuckets(in snapshot: Snapshot) throws -> [String: [String]]? {
        guard !writesBlocked, isCurrent(snapshot) else { return nil }
        return try database(at: snapshot.directory, readOnly: true) { db in
            guard let metadata = try read(db, "SELECT payload FROM snapshot LIMIT 1").first else { return nil }
            return try JSONDecoder().decode(Index.self, from: metadata).buckets
        }
    }

    func begin() throws -> Draft {
        guard !writesBlocked, draft == nil else { throw CancellationError() }
        let directory = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let current = try? String(contentsOf: pointer, encoding: .utf8)
        for child in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            where UUID(uuidString: child.lastPathComponent) != nil && child.lastPathComponent != current {
            try FileManager.default.removeItem(at: child)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let next = Draft(revision: revision, directory: directory)
        draft = next
        return next
    }

    func requireDiskHeadroom(in candidate: Draft, transferLimit: Int64) throws {
        try check(candidate)
        let available = try candidate.directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        guard let available, Int64(available) >= transferLimit + (512 << 20) else { throw StoreError.diskFull }
    }

    func keep(_ source: URL, in candidate: Draft, suffix: String) throws -> String {
        try check(candidate)
        let key = UUID().uuidString + suffix
        try FileManager.default.moveItem(at: source, to: candidate.directory.appending(path: key))
        return key
    }

    func publish(_ rows: [OfflinePhoto], in candidate: Draft, buckets: [String: [String]]) throws -> Snapshot {
        try check(candidate)
        let ids = Set(rows.map(\.id))
        let coveredIDs = buckets.values.flatMap { $0 }
        guard rows.count <= Self.limit, ids.count == rows.count, coveredIDs.count == rows.count,
              Set(coveredIDs) == ids else { throw StoreError.invalidSnapshot }
        let oldID = try? String(contentsOf: pointer, encoding: .utf8)
        let date = Date()
        let previewCount = rows.count(where: { $0.previewName != nil })
        let playbackCount = rows.count(where: { $0.playbackName != nil })
        try database(at: candidate.directory, readOnly: false) { db in
            try execute(db, "BEGIN IMMEDIATE")
            try execute(db, "CREATE TABLE snapshot(payload BLOB NOT NULL); CREATE TABLE photos(position INTEGER PRIMARY KEY, payload BLOB NOT NULL)")
            let encoder = JSONEncoder()
            let index = Index(date: date, count: rows.count, previewCount: previewCount, playbackCount: playbackCount, buckets: buckets)
            try insert(db, "INSERT INTO snapshot VALUES (?)", rows: [encoder.encode(index)])
            try insert(db, "INSERT INTO photos VALUES (NULL, ?)", rows: rows.map { try encoder.encode($0) })
            try execute(db, "COMMIT")
        }
        try Data(candidate.directory.lastPathComponent.utf8).write(to: pointer, options: .atomic)
        draft = nil
        if let oldID, UUID(uuidString: oldID) != nil, oldID != candidate.directory.lastPathComponent {
            try? FileManager.default.removeItem(at: root.appending(path: oldID))
        }
        return Snapshot(directory: candidate.directory, date: date, count: rows.count, previewCount: previewCount, playbackCount: playbackCount)
    }

    func discard(_ candidate: Draft) {
        guard draft?.directory == candidate.directory else { return }
        draft = nil
        try? FileManager.default.removeItem(at: candidate.directory)
    }

    func reject(_ candidate: Draft) throws {
        guard draft?.directory == candidate.directory else { return }
        try clear()
    }

    func reject(_ snapshot: Snapshot) throws {
        guard isCurrent(snapshot) else { return }
        try clear()
    }

    func clear() throws {
        revision = UUID()
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
        draft = nil
    }

    func retire() throws {
        retired = true
        try clear()
    }

    /// Invalidate before any request that can change the visibility or rendition of cached assets.
    func beginMutation() throws -> UUID {
        try clear()
        let token = UUID()
        mutations.insert(token)
        return token
    }

    func endMutation(_ token: UUID) { mutations.remove(token) }

    private var writesBlocked: Bool { retired || !mutations.isEmpty }

    private var pointer: URL { root.appending(path: "current") }

    private func isCurrent(_ snapshot: Snapshot) -> Bool {
        (try? String(contentsOf: pointer, encoding: .utf8)) == snapshot.directory.lastPathComponent
    }

    private struct Index: Codable {
        let date: Date
        let count: Int
        let previewCount: Int?
        let playbackCount: Int?
        let buckets: [String: [String]]?
    }

    private enum StoreError: LocalizedError {
        case invalidSnapshot, disk, diskFull
        var errorDescription: String? {
            switch self {
            case .invalidSnapshot: String(localized: "Immich returned an incomplete offline snapshot.")
            case .disk: String(localized: "Couldn’t read or write the offline index.")
            case .diskFull: String(localized: "Free up disk space before saving offline media.")
            }
        }
    }

    private func check(_ candidate: Draft) throws {
        guard !writesBlocked, revision == candidate.revision, draft?.directory == candidate.directory else { throw CancellationError() }
    }

    private func database<Result>(at directory: URL, readOnly: Bool, _ operation: (OpaquePointer) throws -> Result) throws -> Result {
        var handle: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        let status = sqlite3_open_v2(directory.appending(path: "index.sqlite").path, &handle, flags, nil)
        defer { sqlite3_close(handle) }
        guard status == SQLITE_OK, let handle else { throw StoreError.disk }
        return try operation(handle)
    }

    private func execute(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw StoreError.disk }
    }

    private func statement<Result>(_ db: OpaquePointer, _ sql: String, _ operation: (OpaquePointer) throws -> Result) throws -> Result {
        var statement: OpaquePointer?
        let status = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        guard status == SQLITE_OK, let statement else { throw StoreError.disk }
        return try operation(statement)
    }

    private func insert(_ db: OpaquePointer, _ sql: String, rows: [Data]) throws {
        try statement(db, sql) { statement in
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            for row in rows {
                let status = row.withUnsafeBytes { sqlite3_bind_blob(statement, 1, $0.baseAddress, Int32($0.count), transient) }
                guard status == SQLITE_OK, sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.disk }
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
            }
        }
    }

    private func read(_ db: OpaquePointer, _ sql: String) throws -> [Data] {
        try statement(db, sql) { statement in
            var rows: [Data] = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_DONE: return rows
                case SQLITE_ROW:
                    guard let bytes = sqlite3_column_blob(statement, 0) else { throw StoreError.disk }
                    rows.append(Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0))))
                default: throw StoreError.disk
                }
            }
        }
    }
}
