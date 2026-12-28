import CryptoKit
import Foundation
import Observation
#if DEBUG
import OSLog
#endif

enum PhotonLog {
    #if DEBUG
    private static let enabled = ProcessInfo.processInfo.environment["MIMICH_TRACE_PHOTON"] == "1"
    private static let logger = Logger(subsystem: "io.github.ender-wang.Mimich", category: "Photon")
    #endif

    // URLs and error descriptions can contain GPS data.
    static func failure(_ source: StaticString, _ error: Error) {
        #if DEBUG
        guard enabled, !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return }
        logger.error("photon source=\(String(describing: source), privacy: .public) reason=\(reason(error), privacy: .public)")
        #endif
    }

    static func reason(_ error: Error) -> String {
        if error is CancellationError { return "cancelled" }
        if error is PhotonProxyOriginError { return "proxyOriginBlocked" }
        if error is DecodingError { return "invalidPayload" }
        let failure = error as NSError
        guard failure.domain == NSURLErrorDomain else { return "unknown" }
        switch failure.code {
        case NSURLErrorCancelled: return "cancelled"
        case NSURLErrorBadURL: return "invalidEndpoint"
        case NSURLErrorBadServerResponse: return "badResponse"
        case NSURLErrorResourceUnavailable: return "backoff"
        default: return "networkError code=\(failure.code)"
        }
    }
}

struct PhotonPreferences: Codable, Equatable, Sendable {
    var enabled = false
    var endpoint = PhotonEndpoint.standard
    var language = ""
    var localCountries: Set<String> = []
    var automatic = false

    var preferredLanguage: String { language.isEmpty ? "en" : language }
    var supportsAutomaticMap: Bool { (try? PhotonEndpoint(endpoint).isPublic) == false }

    func effectiveLanguage(_ countryCode: String?) -> String {
        localCountries.contains(countryCode?.uppercased() ?? "") ? "default" : preferredLanguage
    }

    // Only needed to recognize the existing in-progress cache. Its keys included every override.
    func legacyCacheKey(_ point: PlaceCoordinate, countryCode: String?) throws -> String {
        let endpoint = try PhotonEndpoint(self.endpoint)
        guard enabled, !endpoint.isPublic else { throw URLError(.badURL) }
        let context = ["v1", endpoint.base.absoluteString, String(point.latitude), String(point.longitude),
                       localCountries.isEmpty ? "" : countryCode ?? "", preferredLanguage] + localCountries.sorted()
        return Data(SHA256.hash(data: try JSONEncoder().encode(context))).base64EncodedString()
    }

    static let countries = Locale.Region.isoRegions.map(\.identifier).filter { $0.count == 2 }
    static func countryCode(_ country: String?) -> String? {
        guard let name = country?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        if countries.contains(name.uppercased()) { return name.uppercased() }
        // Immich says "China" while macOS can label CN "China mainland".
        if name.caseInsensitiveCompare("China") == .orderedSame { return "CN" }
        let english = Locale(identifier: "en")
        return countries.first { code in
            [english, .current].contains { $0.localizedString(forRegionCode: code)?.caseInsensitiveCompare(name) == .orderedSame }
        }
    }
}

extension PhotonPreferences {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // An older saved endpoint alone does not opt the account into Photon.
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        endpoint = try values.decode(String.self, forKey: .endpoint)
        language = try values.decode(String.self, forKey: .language)
        localCountries = try values.decode(Set<String>.self, forKey: .localCountries)
        automatic = try values.decode(Bool.self, forKey: .automatic)
    }
}

/// Each catalog already belongs to one authorization. A coordinate can have several language variants.
struct PhotonCacheScope: Sendable {
    private let server: String

    init(_ preferences: PhotonPreferences) throws {
        let endpoint = try PhotonEndpoint(preferences.endpoint)
        guard preferences.enabled, !endpoint.isPublic else { throw URLError(.badURL) }
        server = Self.digest(endpoint.base.absoluteString)
    }

    private static func digest(_ value: String) -> String {
        Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
    }

    static func coordinateID(_ point: PlaceCoordinate) -> String {
        digest("\(point.latitude),\(point.longitude)")
    }

    func prefix(_ point: PlaceCoordinate) -> String {
        "v2:\(Self.coordinateID(point)):\(server):"
    }
}

/// The lookup service supplies only a scoped lookup key and a resolved place to the cache.
@MainActor protocol PhotonResultCache: AnyObject {
    func place(for key: String) async -> PlaceLocation?
    func remember(_ location: PlaceLocation, for key: String) async throws
}

@MainActor @Observable
final class PhotonPlaceLookup {
    typealias Transport = @Sendable (URL) async throws -> (Data, HTTPURLResponse)
    @ObservationIgnored weak var resultCache: (any PhotonResultCache)?
    @ObservationIgnored var configurationChanged: (() -> Void)?
    @ObservationIgnored var indexedPlace: ((String) -> PlaceLocation?)?
    @ObservationIgnored var savedPlace: ((String, PlaceLocation) -> Void)?
    var retryDeadline: Date? {
        guard let host = try? PhotonEndpoint(preferences.endpoint).base.host() else { return nil }
        return retryAfter[host]
    }
    private let transport: Transport
    private let defaults: UserDefaults
    private let key: String?
    private(set) var preferences: PhotonPreferences
    private(set) var revision = UUID()
    private(set) var retired = false
    @ObservationIgnored private var retryAfter: [String: Date] = [:]

    init(account: String? = nil, defaults: UserDefaults = .standard, transport: @escaping Transport) {
        self.transport = transport
        self.defaults = defaults
        key = account.map(Self.preferenceKey)
        if let key, let data = defaults.data(forKey: key) {
            // A damaged custom configuration must not silently route GPS to public Photon.
            preferences = (try? JSONDecoder().decode(PhotonPreferences.self, from: data)) ?? PhotonPreferences(endpoint: "")
        } else {
            preferences = PhotonPreferences()
        }
    }

    private nonisolated static func preferenceKey(_ account: String) -> String {
        "mimich.photon.account." + Data(account.utf8).base64EncodedString()
    }

    /// Preserve the old private route only for accounts present at upgrade.
    static func adoptLegacyPreferences(accounts: [String], defaults: UserDefaults = .standard) {
        let keys = ["mimich.photon.endpoint", "mimich.photon.language", "mimich.photon.automatic"]
        guard keys.contains(where: { defaults.object(forKey: $0) != nil }) else { return }
        var initial = PhotonPreferences()
        if let old = defaults.string(forKey: keys[0]), !old.isEmpty { initial.endpoint = old }
        initial.language = defaults.string(forKey: keys[1]) ?? ""
        initial.automatic = initial.supportsAutomaticMap && defaults.bool(forKey: keys[2])
        guard let data = try? JSONEncoder().encode(initial) else { return }
        for key in accounts.map(preferenceKey) where defaults.object(forKey: key) == nil {
            defaults.set(data, forKey: key)
        }
        for key in keys { defaults.removeObject(forKey: key) }
    }

    func update(_ edit: (inout PhotonPreferences) -> Void) {
        guard !retired else { return }
        var next = preferences
        edit(&next)
        if !next.supportsAutomaticMap { next.automatic = false }
        guard preferences != next else { return }
        preferences = next
        if let key { defaults.set(try? JSONEncoder().encode(next), forKey: key) }
        invalidateRequests()
        configurationChanged?()
    }

    func retire() {
        retired = true
        invalidateRequests()
        configurationChanged?()
    }

    func testAndSave(endpoint text: String) async throws {
        guard preferences.enabled else { throw CancellationError() }
        let endpoint = try PhotonEndpoint(text)
        let token = revision
        let sample = PlaceCoordinate(latitude: 48.8583, longitude: 2.2945)!
        do {
            _ = try await response(endpoint, point: sample, language: preferences.preferredLanguage, revision: token)
        } catch {
            PhotonLog.failure("settings", error)
            throw error
        }
        update { $0.endpoint = endpoint.base.absoluteString }
    }

    nonisolated static func url(latitude: Double, longitude: Double, endpoint: String, language: String) throws -> URL {
        guard let point = PlaceCoordinate(latitude: latitude, longitude: longitude) else { throw URLError(.badURL) }
        return try PhotonEndpoint(endpoint).url(point, language: language)
    }

    private struct Request: Hashable {
        let point: PlaceCoordinate
        let country: String?
        let cacheAllowed: Bool
        let refresh: Bool
    }

    private final class Flight {
        var task: Task<Void, Never>?
        var consumers: [UUID: CheckedContinuation<LookupResult, Error>] = [:]
    }

    @ObservationIgnored private var flights: [Request: Flight] = [:]

    func invalidateRequests() {
        revision = UUID()
        for flight in flights.values {
            flight.task?.cancel()
            for consumer in flight.consumers.values { consumer.resume(throwing: CancellationError()) }
        }
        flights.removeAll()
    }

    struct LookupResult: Sendable {
        let location: PlaceLocation?
        let cached: Bool
    }

    func lookup(_ point: PlaceCoordinate, country: String? = nil, allowPublic: Bool,
                cacheAllowed: Bool = true, forPlaceSync: Bool = false, refresh: Bool = false) async throws -> PlaceLocation? {
        try await lookupResult(point, country: country, allowPublic: allowPublic,
                               cacheAllowed: cacheAllowed, forPlaceSync: forPlaceSync, refresh: refresh).location
    }

    func lookupResult(_ point: PlaceCoordinate, country: String?, allowPublic: Bool,
                      cacheAllowed: Bool, forPlaceSync: Bool = false, refresh: Bool = false) async throws -> LookupResult {
        try Task.checkCancellation()
        guard !retired else { throw CancellationError() }
        let empty = LookupResult(location: nil, cached: false)
        guard preferences.enabled else { return empty }
        let endpoint = try PhotonEndpoint(preferences.endpoint)
        if forPlaceSync {
            guard !endpoint.isPublic else { throw CancellationError() }
        } else {
            guard allowPublic || (!endpoint.isPublic && preferences.automatic) else { return empty }
        }
        let code = preferences.localCountries.isEmpty ? nil : PhotonPreferences.countryCode(country)
        let request = Request(point: point, country: code, cacheAllowed: cacheAllowed, refresh: refresh)
        let id = UUID()
        return try await withTaskCancellationHandler {
            let value: LookupResult = try await withCheckedThrowingContinuation { continuation in
                if let current = flights[request] {
                    current.consumers[id] = continuation
                    return
                }
                let flight = Flight()
                flight.consumers[id] = continuation
                flights[request] = flight
                flight.task = Task { [preferences, revision] in
                    let result: Result<LookupResult, Error>
                    do {
                        let cache = endpoint.isPublic || !cacheAllowed ? nil : self.resultCache
                        let prefix = try cache == nil ? "" : PhotonCacheScope(preferences).prefix(point)
                        if !refresh, let cache,
                           let value = await self.cached(cache, prefix: prefix, country: code, settings: preferences) {
                            result = .success(LookupResult(location: value, cached: true))
                        } else {
                            try Task.checkCancellation()
                            guard self.revision == revision else { throw CancellationError() }
                            let value = try await self.resolve(request, endpoint, preferences, revision)
                            try Task.checkCancellation()
                            if let value, let cache, self.revision == revision {
                                let key = prefix + value.language
                                try await cache.remember(value, for: key)
                                if self.revision == revision { self.savedPlace?(prefix, value) }
                            }
                            result = .success(LookupResult(location: value, cached: false))
                        }
                    } catch { result = .failure(error) }
                    guard self.flights[request] === flight else { return }
                    self.flights[request] = nil
                    for consumer in flight.consumers.values { consumer.resume(with: result) }
                }
            }
            try Task.checkCancellation()
            return value
        } onCancel: {
            Task { @MainActor in
                guard let flight = self.flights[request], let consumer = flight.consumers.removeValue(forKey: id) else { return }
                consumer.resume(throwing: CancellationError())
                if flight.consumers.isEmpty {
                    self.flights[request] = nil
                    flight.task?.cancel()
                }
            }
        }
    }

    private func cached(_ cache: any PhotonResultCache, prefix: String, country: String?,
                        settings: PhotonPreferences) async -> PlaceLocation? {
        if let indexed = indexedPlace?(prefix),
           indexed.language == settings.effectiveLanguage(country ?? indexed.countryCode) { return indexed }
        let language = settings.effectiveLanguage(country)
        let saved = await cache.place(for: prefix + language)
        guard country == nil, !settings.localCountries.isEmpty else { return saved }
        // A map marker or sparse timeline row may only have coordinates. Use Photon's saved country.
        if let saved, settings.effectiveLanguage(saved.countryCode) == language { return saved }
        if let local = await cache.place(for: prefix + "default"),
           settings.effectiveLanguage(local.countryCode) == "default" { return local }
        return nil
    }

    // Manual choices are fetched on demand. Never write the suggestions to the shared result cache.
    func candidates(at point: PlaceCoordinate, country: String?, search: String = "") async throws -> [PlaceCandidate] {
        let endpoint = try PhotonEndpoint(preferences.endpoint)
        guard preferences.enabled, !endpoint.isPublic else { throw CancellationError() }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let language = preferences.effectiveLanguage(country)
        let matches = try await response(endpoint, point: point, language: language, revision: revision,
                                         search: query.isEmpty ? nil : query)
        return matches.candidates(at: point, language: language)
    }

    private func resolve(_ request: Request, _ endpoint: PhotonEndpoint, _ settings: PhotonPreferences,
                         _ revision: UUID) async throws -> PlaceLocation? {
        let point = request.point
        let discover = request.country == nil && !settings.localCountries.isEmpty
        var language = discover ? "en" : settings.effectiveLanguage(request.country)
        var matches = try await response(endpoint, point: point, language: language, revision: revision)
        if discover, let code = matches.features.first?.properties.countrycode?.uppercased() {
            let selected = settings.effectiveLanguage(code)
            if selected != language {
                let localized = try await response(endpoint, point: point, language: selected, revision: revision)
                if localized.features.first?.properties.countrycode?.uppercased() == code {
                    matches = localized
                    language = selected
                }
            }
        }
        let base = matches.primaryLocation(at: point, language: language)
        guard let first = matches.features.first?.properties, let country = first.countrycode, !country.isEmpty else { return base }
        // Evaluate every footprint before trusting a ranked point such as a café.
        let venue = matches.enclosingVenue(at: point, country: country, language: language)
        let fallback = venue?.location ?? base
        let parkContext = matches.needsParkContext && base?.landmark == true &&
            (venue == nil || venue?.properties.isPark == true || venue?.location == base)
        if parkContext {
            if let parent = matches.enclosingPark(in: matches, coordinate: point, language: language) { return parent }
        } else {
            if let venue, !venue.properties.isComplex { return venue.location }
            if first.isVenue, base?.landmark == true, venue == nil { return base }
            guard !endpoint.isPublic, matches.hasGeometry || venue != nil else { return fallback }
        }
        do {
            let nearby = try await response(endpoint, point: point, language: language, revision: revision,
                                            parks: parkContext, venues: !parkContext)
            if parkContext {
                return matches.enclosingPark(in: nearby, coordinate: point, language: language) ?? fallback
            }
            return matches.enclosingVenue(at: point, country: country, language: language,
                                          additional: nearby)?.location ?? fallback
        } catch {
            try Task.checkCancellation()
            guard self.revision == revision else { throw CancellationError() }
            PhotonLog.failure(parkContext ? "park" : "venue", error)
            return fallback
        }
    }

    private func response(_ endpoint: PhotonEndpoint, point: PlaceCoordinate, language: String,
                          revision token: UUID, parks: Bool = false, venues: Bool = false, search: String? = nil) async throws -> PhotonResponse {
        try Task.checkCancellation()
        guard preferences.enabled, !retired, revision == token else { throw CancellationError() }
        let host = endpoint.isPublic ? "photon.komoot.io" : endpoint.base.host()!
        if let deadline = retryAfter[host], deadline > Date() { throw URLError(.resourceUnavailable) }
        let url = try endpoint.url(point, language: language, parks: parks, venues: venues, search: search)
        let (data, http) = try await transport(url)
        try Task.checkCancellation()
        guard !retired, revision == token else { throw CancellationError() }
        guard let final = http.url, PhotonRedirectPolicy.allows(from: url, to: final) else { throw URLError(.badServerResponse) }
        if let header = http.value(forHTTPHeaderField: "Retry-After") {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            let until = TimeInterval(header).flatMap { $0.isFinite ? Date().addingTimeInterval($0) : nil } ?? formatter.date(from: header)
            if let until { retryAfter[host] = max(until, retryAfter[host] ?? .distantPast) }
        }
        guard http.statusCode == 200, data.count <= 1_048_576 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(PhotonResponse.self, from: data)
    }
}
