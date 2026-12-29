import Foundation

enum MediaQuality: Int, Sendable, CaseIterable, Codable {
    // Stable SQLite codes. The absence of an eligible row means no saved copy.
    case thumbnail = 1, preview = 2, full = 3, original = 4, poster = 5, playback = 6

    init?(column: String) {
        guard let code = Int(column) else { return nil }
        self.init(rawValue: code)
    }

    // Keep the existing preference identifiers and human-readable diagnostics.
    var name: String {
        switch self {
        case .thumbnail: "thumbnail"
        case .preview: "preview"
        case .full: "full"
        case .original: "original"
        case .poster: "poster"
        case .playback: "playback"
        }
    }

    static let photos: [Self] = [.thumbnail, .preview, .full, .original]
    static let videos: [Self] = [.poster, .playback, .original]

    static func deliveredQuality(_ requested: MediaQuality, finalURL: URL) throws -> MediaQuality {
        // Playback may happen to serve original bytes. Only an original request proves that variant.
        if requested == .playback { return .playback }
        if finalURL.lastPathComponent == "original" { return .original }
        guard finalURL.lastPathComponent == "thumbnail" else { throw URLError(.badServerResponse) }
        let size = URLComponents(url: finalURL, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "size" }?.value
        switch size {
        case "thumbnail", nil: return requested == .poster ? .poster : .thumbnail
        case "preview": return .preview
        case "fullsize": return .full
        default: throw URLError(.badServerResponse)
        }
    }

    var small: Bool { self == .thumbnail || self == .poster }
}

struct MediaArtwork: Sendable {
    let data: Data
    let quality: MediaQuality
}
