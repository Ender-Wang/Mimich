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
    private let cacheFile: URL?
    private var labels: [String: String]?
    private var mayWriteCache = true

    init(session: URLSession? = nil, cacheFile: URL? = nil) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 8
        self.session = session ?? URLSession(configuration: configuration)
        self.cacheFile = cacheFile
    }

    func cached(latitude: Double, longitude: Double, endpoint: String, language: String) throws -> String? {
        let configured = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = try Self.url(latitude: latitude, longitude: longitude,
                               endpoint: configured.isEmpty ? Self.publicEndpoint : configured, language: language)
        return cache()[url.absoluteString].flatMap { $0.isEmpty ? nil : $0 }
    }

    func retire() {
        mayWriteCache = false
        labels = [:]
        if let cacheFile { try? FileManager.default.removeItem(at: cacheFile) }
    }

    func lookup(latitude: Double, longitude: Double, endpoint: String, language: String = "",
                allowPublic: Bool) async throws -> String? {
        let configured = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard allowPublic || !configured.isEmpty else { return nil }
        let url = try Self.url(latitude: latitude, longitude: longitude,
                               endpoint: configured.isEmpty ? Self.publicEndpoint : configured, language: language)
        guard allowPublic || url.host != "photon.komoot.io" else { return nil }
        let key = url.absoluteString
        if let cached = cache()[key] { return cached.isEmpty ? nil : cached }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let properties = try JSONDecoder().decode(Result.self, from: data).features.first?.properties
        let candidates = [properties?.name, properties?.city, properties?.state, properties?.country]
        var seen: Set<String> = []
        let label = candidates.compactMap { $0 }.filter { !$0.isEmpty && seen.insert($0).inserted }
            .prefix(2).joined(separator: ", ")
        if !Task.isCancelled, mayWriteCache {
            var current = cache()
            if current.count >= 256 { current.removeAll(keepingCapacity: true) }
            current[key] = label
            labels = current
            if let cacheFile, let encoded = try? JSONEncoder().encode(current) {
                let directory = cacheFile.deletingLastPathComponent()
                if (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                            attributes: [.posixPermissions: 0o700])) != nil {
                    try? encoded.write(to: cacheFile, options: .atomic)
                }
            }
        }
        return label.isEmpty ? nil : label
    }

    private func cache() -> [String: String] {
        if let labels { return labels }
        var loaded: [String: String] = [:]
        if let cacheFile, let size = try? cacheFile.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 512_000,
           let data = try? Data(contentsOf: cacheFile), let disk = try? JSONDecoder().decode([String: String].self, from: data), disk.count <= 256 {
            loaded = disk
        }
        labels = loaded
        return loaded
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
