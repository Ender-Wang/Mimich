import CryptoKit
import Foundation
import Observation
#if DEBUG
import OSLog
#endif

enum PhotonLog {
    #if DEBUG
    static let enabled = ProcessInfo.processInfo.environment["MIMICH_TRACE_PHOTON"] == "1"
    private static let logger = Logger(subsystem: "io.github.ender-wang.Mimich", category: "Photon")
    #endif

    // Only emit fixed labels and counters. URLs and error descriptions can contain GPS data.
    static func event(_ message: @autoclosure () -> String) {
        #if DEBUG
        guard enabled else { return }
        let text = message()
        logger.notice("photon \(text, privacy: .public)")
        #endif
    }

    static func language(_ value: String) -> String {
        switch value {
        case "default": "local"
        case "en", "": "english"
        default: "preferred"
        }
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

/// The lookup service supplies only a scoped lookup key and a resolved place to the cache.
@MainActor protocol PhotonResultCache: AnyObject {
    func place(for key: String) async -> PlaceLocation?
    func remember(_ location: PlaceLocation, for key: String) async
}

@MainActor @Observable
final class PhotonPlaceLookup {
    typealias Transport = @Sendable (URL) async throws -> (Data, HTTPURLResponse)
    @ObservationIgnored weak var resultCache: (any PhotonResultCache)?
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
    }

    func retire() {
        retired = true
        invalidateRequests()
    }

    func testAndSave(endpoint text: String) async throws {
        guard preferences.enabled else { throw CancellationError() }
        PhotonLog.event("lookup source=settings")
        let endpoint = try PhotonEndpoint(text)
        let token = revision
        let sample = PlaceCoordinate(latitude: 48.8583, longitude: 2.2945)!
        do {
            _ = try await response(endpoint, point: sample, language: preferences.preferredLanguage, revision: token)
        } catch {
            PhotonLog.event("test failed reason=\(PhotonLog.reason(error))")
            throw error
        }
        update { $0.endpoint = endpoint.base.absoluteString }
        PhotonLog.event("test passed")
    }

    nonisolated static func url(latitude: Double, longitude: Double, endpoint: String, language: String) throws -> URL {
        guard let point = PlaceCoordinate(latitude: latitude, longitude: longitude) else { throw URLError(.badURL) }
        return try PhotonEndpoint(endpoint).url(point, language: language)
    }

    private struct Request: Hashable {
        let point: PlaceCoordinate
        let country: String?
        let cacheAllowed: Bool
    }

    private final class Flight {
        var task: Task<Void, Never>?
        var consumers: [UUID: CheckedContinuation<PlaceLocation?, Error>] = [:]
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

    func lookup(_ point: PlaceCoordinate, country: String? = nil, allowPublic: Bool,
                cacheAllowed: Bool = true) async throws -> PlaceLocation? {
        try Task.checkCancellation()
        guard !retired else { throw CancellationError() }
        guard preferences.enabled else { return nil }
        let endpoint = try PhotonEndpoint(preferences.endpoint)
        guard allowPublic || (!endpoint.isPublic && preferences.automatic) else { return nil }
        let code = preferences.localCountries.isEmpty ? nil : PhotonPreferences.countryCode(country)
        let request = Request(point: point, country: code, cacheAllowed: cacheAllowed)
        let id = UUID()
        return try await withTaskCancellationHandler {
            let value: PlaceLocation? = try await withCheckedThrowingContinuation { continuation in
                if let current = flights[request] {
                    PhotonLog.event("lookup joined in-flight request")
                    current.consumers[id] = continuation
                    return
                }
                let flight = Flight()
                flight.consumers[id] = continuation
                flights[request] = flight
                flight.task = Task { [preferences, revision] in
                    let result: Result<PlaceLocation?, Error>
                    do {
                        let cache = endpoint.isPublic || !cacheAllowed ? nil : self.resultCache
                        let context = ["v1", endpoint.base.absoluteString, String(point.latitude), String(point.longitude),
                                       code ?? "", preferences.preferredLanguage] + preferences.localCountries.sorted()
                        let key = Data(SHA256.hash(data: try JSONEncoder().encode(context))).base64EncodedString()
                        if let value = await cache?.place(for: key) {
                            result = .success(value)
                        } else {
                            try Task.checkCancellation()
                            guard self.revision == revision else { throw CancellationError() }
                            let value = try await self.resolve(request, endpoint, preferences, revision)
                            try Task.checkCancellation()
                            if let value, self.revision == revision { await cache?.remember(value, for: key) }
                            result = .success(value)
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

    private func resolve(_ request: Request, _ endpoint: PhotonEndpoint, _ settings: PhotonPreferences,
                         _ revision: UUID) async throws -> PlaceLocation? {
        let point = request.point
        let preferred = settings.preferredLanguage
        let discover = request.country == nil && !settings.localCountries.isEmpty
        var language = discover ? "en" : (settings.localCountries.contains(request.country ?? "") ? "default" : preferred)
        var matches = try await response(endpoint, point: point, language: language, revision: revision)
        if discover, let code = matches.features.first?.properties.countrycode?.uppercased() {
            let selected = settings.localCountries.contains(code) ? "default" : preferred
            if selected != language {
                let localized = try await response(endpoint, point: point, language: selected, revision: revision)
                if localized.features.first?.properties.countrycode?.uppercased() == code {
                    matches = localized
                    language = selected
                }
            }
        }
        let base = matches.location(language: language)
        guard matches.needsParkContext else { return base }
        if let parent = matches.enclosingPark(in: matches, coordinate: point, language: language) { return parent }
        do {
            let parks = try await response(endpoint, point: point, language: language, revision: revision, parks: true)
            return matches.enclosingPark(in: parks, coordinate: point, language: language) ?? base
        } catch {
            try Task.checkCancellation()
            PhotonLog.event("park context unavailable reason=\(PhotonLog.reason(error))")
            return base
        }
    }

    private func response(_ endpoint: PhotonEndpoint, point: PlaceCoordinate, language: String,
                          revision token: UUID, parks: Bool = false) async throws -> PhotonResponse {
        try Task.checkCancellation()
        guard preferences.enabled, !retired, revision == token else { throw CancellationError() }
        let host = endpoint.isPublic ? "photon.komoot.io" : endpoint.base.host()!
        if let deadline = retryAfter[host], deadline > Date() { throw URLError(.resourceUnavailable) }
        let url = try endpoint.url(point, language: language, parks: parks)
        #if DEBUG
        let started = PhotonLog.enabled ? ContinuousClock.now : nil
        PhotonLog.event("request provider=\(endpoint.isPublic ? "public" : "custom") kind=\(parks ? "park" : "reverse") language=\(PhotonLog.language(language))")
        #endif
        let (data, http) = try await transport(url)
        #if DEBUG
        var matches: Int?
        defer {
            if let started {
                let elapsed = started.duration(to: .now).components
                let milliseconds = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
                PhotonLog.event("response status=\(http.statusCode) matches=\(matches.map(String.init) ?? "unknown") duration=\(milliseconds)ms")
            }
        }
        #endif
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
        let decoded = try JSONDecoder().decode(PhotonResponse.self, from: data)
        #if DEBUG
        matches = decoded.features.count
        #endif
        return decoded
    }
}
