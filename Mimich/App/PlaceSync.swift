import Foundation
import Observation

// Corrections belong to an asset, never to every photo sharing the same coordinate.
private struct PlaceChoice: Codable, Equatable, Sendable {
    let coordinateID: String
    let location: PlaceLocation
}

struct PlaceSelection: Sendable {
    let points: [String: PlaceCoordinate]
    let reference: PlaceCoordinate
    let country: String?
    let radius: Double
    let automatic: String?
    let correctedCount: Int
    fileprivate let revision: UUID
    fileprivate let leaseID: String
    fileprivate let previous: [String: PlaceChoice]
}

// Coordinates and revisions belong to the catalog. Reconstruct links from those rows so a
// second persistent list of asset IDs can never outlive deletion or a catalog replacement.
private struct PlacePlan: Sendable {
    struct Link: Sendable {
        let key: String
        let point: PlaceCoordinate
        let country: String?
        let revision: String
        let city: String
    }

    var links: [String: Link] = [:]
    var members: [String: [String]] = [:]
    var order: [String] = []
    // Asset links share a coordinate prefix. The selected variant can change without losing the others.
    var targets: [String: String] = [:]
    var countryHints: [String: String] = [:]
    var pool: [String: PlaceLocation] = [:]
    var due: Set<String> = []
    var refreshing = 0
    var countries: [String: String] = [:]
    var cities: [String: [String: String]] = [:]
    var misses: Set<String> = []
    var resolved = 0
    var unmatched = 0

    mutating func finishRefresh(_ key: String) {
        if due.remove(key) != nil { refreshing -= members[key]?.count ?? 0 }
    }

    mutating func accept(_ location: PlaceLocation, key: String) {
        guard let ids = members[key] else { return }
        // A marker can discover a different country from the catalog. Do not replace an
        // indexed asset's chosen language with the marker's unrelated variant.
        if countryHints[key] != nil, targets[key] != key + location.language { return }
        if countryHints[key] == nil, !location.countryCode.isEmpty { countryHints[key] = location.countryCode }
        targets[key] = key + location.language
        finishRefresh(key)
        let previous = pool.updateValue(location, forKey: key)
        if previous == nil { resolved += ids.count }
        if misses.remove(key) != nil { unmatched -= ids.count }
        for id in ids {
            guard let link = links[id], let country = link.country else { continue }
            if let name = location.country, countries[country] == nil || countries[country] == previous?.country {
                countries[country] = name
            }
            if let city = location.city, !link.city.isEmpty,
               cities[country]?[link.city] == nil || cities[country]?[link.city] == previous?.city {
                cities[country, default: [:]][link.city] = city
            }
        }
    }

    @concurrent static func load(store: LibraryIndexStore, lease: IndexLease, preferences: PhotonPreferences,
                                 original: PhotonPreferences, reviewBefore: Date?, rebuildStarted: Date?) async throws -> PlacePlan {
        let (rows, saved) = try await store.placeRows(lease)
        let scope = try PhotonCacheScope(preferences)
        var plan = PlacePlan()
        var codes: [String: String] = [:]
        let decoder = JSONDecoder()
        var matches: [String: (location: PlaceLocation, deadline: Double)] = [:]
        var misses: Set<String> = []
        var legacy: Set<String> = []
        for row in saved {
            try Task.checkCancellation()
            let key = row[1]
            if !key.hasPrefix("v2:") { legacy.insert(key) }
            // A rebuild bypasses earlier negative results, but a new empty response
            // counts as checked even when we retain a previous successful name.
            if row[0] == "placeStatus" {
                if let rebuildStarted, (Double(row[3]) ?? 0) - 86400 < rebuildStarted.timeIntervalSince1970 { continue }
                misses.insert(key)
            }
            else if let location = try? decoder.decode(PlaceLocation.self, from: Data(row[2].utf8)) {
                matches[key] = (location, Double(row[3]) ?? 0)
                if key.hasPrefix("v2:"), !location.countryCode.isEmpty, key.hasSuffix(":" + location.language) {
                    plan.countryHints[String(key.dropLast(location.language.count))] = location.countryCode
                }
            }
        }
        let sources = original == preferences ? [preferences] : [original, preferences]
        for row in rows {
            try Task.checkCancellation()
            guard let point = PlaceCoordinate(latitude: Double(row[1]), longitude: Double(row[2])) else { continue }
            let country = row[3].isEmpty ? nil : row[3]
            if let country, codes[country] == nil {
                codes[country] = PhotonPreferences.countryCode(country) ?? ""
            }
            let code = country.flatMap { codes[$0] }.flatMap { $0.isEmpty ? nil : $0 }
            let key = scope.prefix(point)
            if let code { plan.countryHints[key] = code }
            // Read the running build's keys in place. Only this in-memory plan interprets
            // the original 30-day deadline as a refresh 90 days after the lookup.
            if !legacy.isEmpty {
                for source in sources where source.endpoint == preferences.endpoint && source.enabled {
                    for hint in code == nil || source.localCountries.isEmpty ? [nil] : [code, nil] {
                        let old = try source.legacyCacheKey(point, countryCode: hint)
                        guard legacy.remove(old) != nil else { continue }
                        if let match = matches[old] {
                            let target = key + match.location.language
                            if matches[target] == nil { matches[target] = (match.location, match.deadline + 60 * 86400) }
                            if plan.countryHints[key] == nil, !match.location.countryCode.isEmpty {
                                plan.countryHints[key] = match.location.countryCode
                            }
                        } else if misses.contains(old) {
                            misses.insert(key + source.effectiveLanguage(hint))
                        }
                    }
                }
            }
            plan.links[row[0]] = Link(key: key, point: point, country: country, revision: row[4], city: row[5])
            if plan.members[key] == nil { plan.order.append(key) }
            plan.members[key, default: []].append(row[0])
        }
        let now = Date().timeIntervalSince1970
        for key in plan.order {
            try Task.checkCancellation()
            let target = key + preferences.effectiveLanguage(plan.countryHints[key])
            plan.targets[key] = target
            if let match = matches[target] {
                plan.accept(match.location, key: key)
                let cutoff = rebuildStarted ?? (match.location.landmark == false ? reviewBefore : nil)
                let review = cutoff.map {
                    match.deadline - 90 * 86400 < $0.timeIntervalSince1970
                } == true
                if (match.deadline <= now || review), !misses.contains(target) {
                    plan.due.insert(key)
                    plan.refreshing += plan.members[key]?.count ?? 0
                }
            } else if misses.contains(target) {
                plan.misses.insert(key)
                plan.unmatched += plan.members[key]?.count ?? 0
            }
        }
        return plan
    }
}

extension LibraryIndexStore {
    // This file is outside the rebuildable index. All windows share this actor.
    fileprivate func placeChoices(_ lease: IndexLease) throws -> [String: PlaceChoice] {
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        guard FileManager.default.fileExists(atPath: placeChoicesURL.path) else { return [:] }
        return try JSONDecoder().decode([String: PlaceChoice].self, from: Data(contentsOf: placeChoicesURL))
    }

    fileprivate func savePlaceChoice(_ name: PlaceLocation?, selection: PlaceSelection,
                                     lease: IndexLease) throws -> [String: PlaceChoice] {
        let db = try open()
        var choices = try placeChoices(lease)
        let coordinates = try db.statement("""
            SELECT printf('%!.17g',c.lat),printf('%!.17g',c.lon)
            FROM coordinates c JOIN facets f ON f.asset=c.asset WHERE c.asset=?
            """)
        for (id, expected) in selection.points {
            guard lease.valid, !Task.isCancelled, choices[id] == selection.previous[id] else { throw CancellationError() }
            var current: PlaceCoordinate?
            try coordinates.execute([id]) { current = PlaceCoordinate(latitude: Double($0[0]), longitude: Double($0[1])) }
            guard current == expected else { throw CancellationError() }
            choices[id] = name.map { PlaceChoice(coordinateID: PhotonCacheScope.coordinateID(expected), location: $0) }
        }
        let data = try JSONEncoder().encode(choices)
        try FileManager.default.createDirectory(at: placeChoicesURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        try data.write(to: placeChoicesURL, options: .atomic)
        return choices
    }

    // Only a completed index can establish that the last asset at a coordinate has gone.
    // A temporary gap during a rebuild or a language switch must never evict saved names.
    func pruneDetachedPlaces(lease: IndexLease) throws {
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        let db = try open()
        let cutoff = String(Date().timeIntervalSince1970)
        let due = try db.query("""
            SELECT key FROM metadata WHERE kind='place' AND key GLOB 'v2:*' AND expires<=?
            AND EXISTS(SELECT 1 FROM generations WHERE feed='last-sync-media')
            """, [cutoff])
        guard !due.isEmpty else { return }
        var retained = Set<String>()
        for row in try db.query("SELECT DISTINCT printf('%!.17g',lat),printf('%!.17g',lon) FROM coordinates", []) {
            try Task.checkCancellation()
            if let point = PlaceCoordinate(latitude: Double(row[0]), longitude: Double(row[1])) {
                retained.insert(PhotonCacheScope.coordinateID(point))
            }
        }
        try db.transaction(lease) {
            let remove = try db.statement("DELETE FROM metadata WHERE kind='place' AND key=? AND expires<=?")
            for row in due {
                let parts = row[0].split(separator: ":", maxSplits: 3)
                if parts.count == 4, !retained.contains(String(parts[1])) { try remove.execute([row[0], cutoff]) }
            }
        }
    }

    fileprivate func placeRows(_ lease: IndexLease) throws -> ([[String]], [[String]]) {
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        let db = try open()
        let rows = try db.query("""
            SELECT c.asset,printf('%!.17g',c.lat),printf('%!.17g',c.lon),c.country,a.changes,c.city
            FROM coordinates c JOIN facets f ON f.asset=c.asset JOIN assets a ON a.id=c.asset
            ORDER BY f.bucket DESC,f.ordinal
            """, [])
        let saved = try db.query("""
            SELECT kind,key,payload,expires FROM metadata WHERE kind='place' OR (kind='placeStatus' AND expires>?)
            """, [String(Date().timeIntervalSince1970)])
        return (rows, saved)
    }

    fileprivate func currentPlace(_ id: String, revision: String, lease: IndexLease) throws -> Bool {
        guard lease.valid, !Task.isCancelled else { throw CancellationError() }
        return try !open().query("""
            SELECT 1 FROM assets a JOIN coordinates c ON c.asset=a.id JOIN facets f ON f.asset=a.id
            WHERE a.id=? AND a.changes=?
            """, [id, revision]).isEmpty
    }

    fileprivate func noPlace(_ key: String, lease: IndexLease) throws {
        let db = try open()
        try db.transaction(lease) {
            try db.run("INSERT OR REPLACE INTO metadata VALUES('placeStatus',?,'none',?)",
                       [key, String(Date().addingTimeInterval(86400).timeIntervalSince1970)])
        }
    }
}

@MainActor @Observable
final class PlaceSync {
    private struct Options: Codable {
        var endpoint: String
        var automatic = false
        var manual = false
        var paused = false
        var failures = 0
        var retry: Date?
        var serverDeadline: Date?
        var lastFailure: String?
        var originalLookup: PhotonPreferences?
        var reviewBefore: Date?
        var rebuildStarted: Date?
    }

    private let store: LibraryIndexStore
    private let photon: PhotonPlaceLookup
    private var original: PhotonPreferences
    let offline: Bool
    private var options: Options {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(options), forKey: store.pauseKey + ".places") }
    }
    private var plan = PlacePlan()
    private var choices: [String: PlaceChoice] = [:]
    private var choiceRevision = 0
    private var savingChoice = false
    @ObservationIgnored private var lease: IndexLease?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var duringLoad: [String: PlaceLocation] = [:]
    private(set) var loading = false
    private(set) var running = false
    private(set) var failed = false
    private(set) var awaitingRetry = 0
    @ObservationIgnored private var retryKeys: Set<String> = []
    var available: Bool { !photon.retired && photon.preferences.enabled && photon.preferences.supportsAutomaticMap }
    var automatic: Bool { options.automatic }
    var paused: Bool { options.paused }
    var rebuilding: Bool { options.rebuildStarted != nil }
    var canRebuild: Bool { available && !offline && !loading && !running && !rebuilding && total > 0 }
    var total: Int { plan.links.count }
    var resolved: Int { plan.resolved }
    var unmatched: Int { plan.unmatched }
    var pendingRefresh: Int { plan.refreshing }
    var checked: Int { resolved + unmatched - pendingRefresh }

    func cacheBytes() async -> Int64? {
        guard let lease else { return nil }
        return try? await store.metadataBytes(.place, lease: lease)
    }

    var retry: Date? { [options.retry, options.serverDeadline].compactMap { $0 }.max() }

    init(store: LibraryIndexStore, photon: PhotonPlaceLookup, offline: Bool) {
        self.store = store
        self.photon = photon
        self.offline = offline
        let saved = UserDefaults.standard.data(forKey: store.pauseKey + ".places")
            .flatMap { try? JSONDecoder().decode(Options.self, from: $0) }
        let endpoint = photon.preferences.endpoint
        let current = saved.flatMap { $0.endpoint == endpoint ? $0 : nil } ?? Options(endpoint: endpoint)
        options = current
        original = current.originalLookup ?? photon.preferences
        photon.configurationChanged = { [weak self] in self?.reconfigure() }
        photon.indexedPlace = { [weak self] key in
            guard let self, self.lease?.valid == true else { return nil }
            return self.plan.pool[key]
        }
        photon.savedPlace = { [weak self] key, location in
            guard let self else { return }
            if self.loading { self.duringLoad[key] = location }
            self.plan.accept(location, key: key)
        }
    }

    func correction(_ id: String, point: PlaceCoordinate? = nil) -> PlaceLocation? {
        guard available, lease?.valid == true, let choice = choices[id], let link = plan.links[id],
              point == nil || point == link.point,
              choice.coordinateID == PhotonCacheScope.coordinateID(link.point) else { return nil }
        if let osmID = choice.location.osmID, let localized = automaticLocation(id, point: point),
           localized.language != choice.location.language, localized.osmID == osmID, localized.landmark == true {
            return localized
        }
        return choice.location
    }

    func location(_ id: String, point: PlaceCoordinate? = nil) -> PlaceLocation? {
        correction(id, point: point) ?? automaticLocation(id, point: point)
    }

    private func automaticLocation(_ id: String, point: PlaceCoordinate? = nil) -> PlaceLocation? {
        guard lease?.valid == true, let link = plan.links[id], point == nil || link.point == point else { return nil }
        guard let value = plan.pool[link.key],
              value.language == photon.preferences.effectiveLanguage(plan.countryHints[link.key]) else { return nil }
        return value
    }

    func canAdjust(_ ids: [String]) -> Bool {
        available && lease?.valid == true && !ids.isEmpty && ids.allSatisfy { plan.links[$0] != nil }
            && (!offline || ids.contains { correction($0) != nil })
    }

    func selection(_ ids: [String]) -> PlaceSelection? {
        guard canAdjust(ids), let lease else { return nil }
        let ordered = Set(ids).sorted()
        var points: [String: PlaceCoordinate] = [:]
        var x = 0.0, y = 0.0, z = 0.0
        for id in ordered {
            guard let point = plan.links[id]?.point else { return nil }
            points[id] = point
            let lat = point.latitude * .pi / 180, lon = point.longitude * .pi / 180
            x += cos(lat) * cos(lon)
            y += cos(lat) * sin(lon)
            z += sin(lat)
        }
        // Use an actual capture nearest the spherical centre, including across the date line.
        guard let center = PlaceCoordinate(latitude: atan2(z, hypot(x, y)) * 180 / .pi,
                                           longitude: atan2(y, x) * 180 / .pi),
              let id = ordered.min(by: { center.distance(to: points[$0]!) < center.distance(to: points[$1]!) }),
              let link = plan.links[id] else { return nil }
        let radius = points.values.map { link.point.distance(to: $0) }.max() ?? 0
        return PlaceSelection(points: points, reference: link.point, country: plan.countryHints[link.key],
                              radius: radius, automatic: points.count == 1 ? automaticLocation(id)?.title : nil,
                              correctedCount: ordered.filter { correction($0) != nil }.count,
                              revision: photon.revision, leaseID: lease.id, previous: choices.filter { points[$0.key] != nil })
    }

    func candidates(for selection: PlaceSelection, search: String) async throws -> [PlaceCandidate] {
        guard available, !offline, let lease, lease.valid, lease.id == selection.leaseID,
              photon.revision == selection.revision else { throw CancellationError() }
        return try await photon.candidates(at: selection.reference, country: selection.country, search: search)
    }

    func apply(_ name: PlaceLocation?, to selection: PlaceSelection) async throws {
        guard available, !savingChoice, !offline || name == nil, let lease, lease.valid,
              lease.id == selection.leaseID, selection.revision == photon.revision else { throw CancellationError() }
        savingChoice = true
        defer { savingChoice = false }
        choices = try await store.savePlaceChoice(name, selection: selection, lease: lease)
        choiceRevision += 1
    }

    func country(_ name: String) -> String { plan.countries[name] ?? name }

    func city(_ name: String, id: String, country: String? = nil) -> String {
        if let city = automaticLocation(id)?.city { return city }
        guard let country = country ?? plan.links[id]?.country else { return name }
        return plan.cities[country]?[name] ?? name
    }

    private func reconfigure() {
        let changedServer = options.endpoint != photon.preferences.endpoint
        if changedServer || !original.enabled {
            original = photon.preferences
            if changedServer { options = Options(endpoint: photon.preferences.endpoint) }
        } else if options.originalLookup == nil,
                  original.language != photon.preferences.language || original.localCountries != photon.preferences.localCountries {
            // Remember the lookup settings on a language edit so the same keys work after relaunch.
            options.originalLookup = original
        }
        retryKeys.removeAll()
        reload(lease, reset: changedServer || !available)
    }

    func setAutomatic(_ enabled: Bool) {
        options.automatic = enabled
        // A one-time rebuild has its own pause state, independent of future automatic passes.
        if rebuilding { return }
        if enabled {
            options.manual = false
            options.paused = false
        } else if !options.manual { options.paused = false }
        reload(lease)
    }

    func sync() {
        guard available, !offline else { return }
        if !rebuilding, !paused, !failed, total > 0, checked == total, awaitingRetry == 0 {
            options.reviewBefore = Date()
        }
        options.manual = rebuilding || !options.automatic
        options.paused = false
        options.retry = nil
        reload(lease)
    }

    func rebuild() {
        guard canRebuild else { return }
        options.rebuildStarted = Date()
        sync()
    }

    func pause() {
        if options.automatic || options.manual { options.paused = true }
        stop()
    }

    func clear() {
        pause()
        options.reviewBefore = nil
        options.rebuildStarted = nil
        plan = PlacePlan()
        retryKeys.removeAll()
        options.lastFailure = nil
        options.retry = nil
        options.failures = 0
    }

    private func stop() {
        worker?.cancel()
        worker = nil
        loading = false
        running = false
        duringLoad.removeAll()
    }

    func suspend() {
        stop()
        lease = nil
        plan = PlacePlan()
    }

    func reload(_ ticket: IndexLease?, reset: Bool = false) {
        stop()
        lease = ticket
        if reset { plan = PlacePlan() }
        guard available, let ticket, ticket.valid else { return }
        loading = true
        awaitingRetry = 0
        failed = false
        worker = Task(priority: .utility) { [weak self, store, preferences = photon.preferences] in
            do {
                guard let original = self?.original, let version = self?.choiceRevision else { return }
                let saved = try await store.placeChoices(ticket)
                let snapshot = try await PlacePlan.load(store: store, lease: ticket, preferences: preferences, original: original,
                                                       reviewBefore: self?.options.reviewBefore,
                                                       rebuildStarted: self?.options.rebuildStarted)
                guard let self, !Task.isCancelled, ticket.valid else { return }
                if self.choiceRevision == version { self.choices = saved }
                self.plan = snapshot
                for (key, value) in self.duringLoad { self.plan.accept(value, key: key) }
                self.duringLoad.removeAll()
                if let key = self.options.lastFailure { self.retryKeys.insert(key) }
                self.retryKeys = self.retryKeys.filter {
                    self.plan.members[$0] != nil && (self.plan.pool[$0] == nil || self.plan.due.contains($0))
                }
                self.awaitingRetry = self.retryKeys.reduce(0) { $0 + (self.plan.members[$1]?.count ?? 0) }
                self.loading = false
                if !self.offline, !self.paused, self.automatic || self.options.manual {
                    try await self.fill(ticket)
                }
            } catch {
                guard !Task.isCancelled, ticket.valid else { return }
                self?.loading = false
                self?.running = false
                self?.failed = true
                PhotonLog.failure("placeCache", error)
            }
        }
    }

    private func fill(_ ticket: IndexLease) async throws {
        running = true
        var deferred: [String] = []
        // Fill gaps before refreshing the labels that are already usable offline.
        var queue = plan.order.filter { plan.pool[$0] == nil } + plan.order.filter { plan.due.contains($0) }
        while !queue.isEmpty {
            for key in queue {
                try Task.checkCancellation()
                guard plan.pool[key] == nil || plan.due.contains(key), !plan.misses.contains(key),
                      let id = plan.members[key]?.first, let link = plan.links[id] else { continue }
                while let deadline = retry, deadline > Date() {
                    try await Task.sleep(for: .seconds(max(0, min(3600, deadline.timeIntervalSinceNow))))
                }
                guard try await store.currentPlace(id, revision: link.revision, lease: ticket) else { continue }
                try Task.checkCancellation()
                let result: PlaceLocation?
                do {
                    result = try await photon.lookup(link.point, country: plan.countryHints[key] ?? link.country,
                                                     allowPublic: false, forPlaceSync: true, refresh: rebuilding || plan.due.contains(key))
                } catch {
                    try Task.checkCancellation()
                    guard ticket.valid, available else { throw CancellationError() }
                    if options.failures == 0 { PhotonLog.failure("placeSync", error) }
                    options.failures = min(options.failures + 1, 7)
                    options.retry = Date().addingTimeInterval(5 * pow(2, Double(options.failures - 1)))
                    options.serverDeadline = photon.retryDeadline
                    options.lastFailure = key
                    if retryKeys.insert(key).inserted { awaitingRetry += plan.members[key]?.count ?? 0 }
                    deferred.append(key)
                    continue
                }
                try Task.checkCancellation()
                guard ticket.valid else { throw CancellationError() }
                if retryKeys.remove(key) != nil { awaitingRetry -= plan.members[key]?.count ?? 0 }
                if options.failures > 0 {
                    options.failures = 0
                    options.retry = nil
                    options.serverDeadline = nil
                    options.lastFailure = nil
                }
                if let result {
                    if plan.pool[key] != result || plan.due.contains(key) { plan.accept(result, key: key) }
                } else if let target = plan.targets[key] {
                    try await store.noPlace(target, lease: ticket)
                    try Task.checkCancellation()
                    plan.finishRefresh(key)
                    if plan.pool[key] == nil {
                        plan.misses.insert(key)
                        plan.unmatched += plan.members[key]?.count ?? 0
                    }
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            queue = deferred
            deferred = []
        }
        try Task.checkCancellation()
        retryKeys.removeAll()
        awaitingRetry = 0
        options.manual = false
        options.reviewBefore = nil
        options.rebuildStarted = nil
        running = false
    }
}
