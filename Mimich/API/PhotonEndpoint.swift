import Foundation

struct PhotonEndpoint: Hashable, Sendable {
    static let standard = "https://photon.komoot.io"
    let base: URL
    let isPublic: Bool

    init(_ text: String) throws {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: value),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              var host = parts.host?.lowercased(), parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, (1...65535).contains(parts.port ?? 443)
        else { throw URLError(.badURL) }
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { throw URLError(.badURL) }
        parts.host = host
        parts.scheme = scheme
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") || path.hasSuffix("/reverse") {
            path.removeLast(path.hasSuffix("/") ? 1 : 8)
        }
        parts.percentEncodedPath = path
        guard let url = parts.url, let canonicalHost = url.host()?.lowercased() else { throw URLError(.badURL) }
        base = url
        isPublic = ["photon.komoot.io", "photon.komoot.de"].contains(canonicalHost)
    }

    func url(_ point: PlaceCoordinate, language: String, parks: Bool = false, venues: Bool = false,
             search: String? = nil) throws -> URL {
        guard var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { throw URLError(.badURL) }
        parts.percentEncodedPath += search == nil ? "/reverse" : "/api"
        func number(_ value: Double) -> String {
            isPublic ? String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), value) : String(value)
        }
        parts.queryItems = [
            .init(name: "lat", value: number(point.latitude)),
            .init(name: "lon", value: number(point.longitude)),
            .init(name: "lang", value: language.isEmpty ? "en" : language),
            .init(name: "limit", value: "5")
        ]
        if let search {
            parts.queryItems?.append(.init(name: "q", value: search))
        } else if parks || venues {
            let tags = venues ? PhotonResponse.venues : PhotonResponse.parks
            for tag in tags {
                parts.queryItems?.append(.init(name: "osm_tag", value: tag))
            }
            parts.queryItems?.append(.init(name: "radius", value: "2"))
        }
        guard let url = parts.url else { throw URLError(.badURL) }
        return url
    }
}

/// Never forward coordinates to a different origin, even during a server test.
final class PhotonRedirectPolicy: NSObject, URLSessionTaskDelegate {
    static func allows(from: URL, to: URL) -> Bool {
        from.scheme == to.scheme && from.host() == to.host() && from.port == to.port
            && to.user == nil && to.password == nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let from = task.originalRequest?.url, let to = request.url, Self.allows(from: from, to: to) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

struct PhotonProxyOriginError: LocalizedError {
    static let message: LocalizedStringResource = "Enter an HTTPS hostname for Photon. The proxy cannot safely route IP addresses or localhost."
    var errorDescription: String? { String(localized: Self.message) }
}
