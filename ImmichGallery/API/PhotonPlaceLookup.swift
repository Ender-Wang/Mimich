import Foundation

/// Reverse geocoding uses its own ephemeral client and only receives map coordinates.
actor PhotonPlaceLookup {
    static let endpointKey = "mimmich.photon.endpoint"
    static let automaticKey = "mimmich.photon.automatic"
    static let languageKey = "mimmich.photon.language"
    private static let publicEndpoint = "https://photon.komoot.io"

    private struct Result: Decodable {
        struct Feature: Decodable {
            struct Properties: Decodable {
                var name: String?
                var city: String?
                var state: String?
                var country: String?
            }
            let properties: Properties
        }
        let features: [Feature]
    }

    private let session: URLSession
    private var labels: [URL: String] = [:]

    init(session: URLSession? = nil) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 8
        self.session = session ?? URLSession(configuration: configuration)
    }

    func lookup(latitude: Double, longitude: Double, endpoint: String, language: String = "",
                allowPublic: Bool) async throws -> String? {
        let configured = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard allowPublic || !configured.isEmpty else { return nil }
        let url = try Self.url(latitude: latitude, longitude: longitude,
                               endpoint: configured.isEmpty ? Self.publicEndpoint : configured, language: language)
        guard allowPublic || url.host != "photon.komoot.io" else { return nil }
        if let cached = labels[url] { return cached.isEmpty ? nil : cached }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let properties = try JSONDecoder().decode(Result.self, from: data).features.first?.properties
        let candidates = [properties?.name, properties?.city, properties?.state, properties?.country]
        var seen: Set<String> = []
        let label = candidates.compactMap { $0 }.filter { !$0.isEmpty && seen.insert($0).inserted }
            .prefix(2).joined(separator: ", ")
        if labels.count >= 256 { labels.removeAll(keepingCapacity: true) }
        labels[url] = label
        return label.isEmpty ? nil : label
    }

    static func url(latitude: Double, longitude: Double, endpoint: String, language: String) throws -> URL {
        guard latitude.isFinite, longitude.isFinite, abs(latitude) <= 90, abs(longitude) <= 180,
              var components = URLComponents(string: endpoint),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty, components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else { throw URLError(.badURL) }
        if components.path.split(separator: "/").last != "reverse" {
            components.path = "/" + (components.path.split(separator: "/") + ["reverse"]).joined(separator: "/")
        }
        let locale = Locale(identifier: "en_US_POSIX")
        components.queryItems = [
            .init(name: "lat", value: String(format: "%.4f", locale: locale, latitude)),
            .init(name: "lon", value: String(format: "%.4f", locale: locale, longitude)),
            .init(name: "limit", value: "1")
        ]
        if !language.isEmpty { components.queryItems?.append(.init(name: "lang", value: language)) }
        guard let url = components.url else { throw URLError(.badURL) }
        return url
    }
}
