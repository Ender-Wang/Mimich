import CryptoKit
import Foundation

/// One checkpoint per explicit download. Only fully validated ranges advance the durable offset.
/// URLs, credentials and destination permissions never go in the checkpoint.
struct DownloadPartial: Sendable {
    let directory: URL
    private var body: URL { directory.appending(component: "data") }
    private var metadata: URL { directory.appending(component: "checkpoint.json") }

    struct Checkpoint: Codable {
        let asset: String
        let revision: String
        let owner: String?
        let quality: MediaQuality
        let etag: String?
        let modified: String?
        let mime: String
        let total: Int64
        let offset: Int64
        let digest: Data

        var validator: String? {
            if let etag, etag.hasPrefix("\""), etag.hasSuffix("\"") { return etag }
            return modified?.isEmpty == false ? modified : nil
        }
    }

    var checkpoint: Checkpoint? {
        guard let data = try? Data(contentsOf: metadata),
              let saved = try? JSONDecoder().decode(Checkpoint.self, from: data),
              saved.offset > 0, saved.total > saved.offset, saved.validator != nil,
              let size = try? body.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              Int64(size) >= saved.offset else { return nil }
        return saved
    }

    func discard() { try? FileManager.default.removeItem(at: directory) }

    /// Rehash the committed prefix once on resume. A crash may leave an uncommitted tail.
    private func verifiedPrefix(_ saved: Checkpoint) throws -> SHA256 {
        let file = try FileHandle(forReadingFrom: body)
        defer { try? file.close() }
        var hash = SHA256()
        var remaining = saved.offset
        while remaining > 0 {
            try Task.checkCancellation()
            guard let data = try file.read(upToCount: Int(min(remaining, 1 << 20))), !data.isEmpty else {
                throw DownloadIssue.restart
            }
            hash.update(data: data)
            remaining -= Int64(data.count)
        }
        guard Data(hash.finalize()) == saved.digest else { throw DownloadIssue.restart }
        return hash
    }

    /// Use the account's normal URLSession for every range, including proxy, redirect and cancellation policy.
    func fetch(_ request: URLRequest, asset: AssetResponse, quality: MediaQuality, client: ImmichClient,
               progress: AssetsDownloadProgress) async throws -> (MediaDownload, HTTPURLResponse) {
        var saved = checkpoint
        guard let revision = asset.updatedAt, !revision.isEmpty else {
            if saved != nil { throw DownloadIssue.restart }
            return try await Self.whole(request, client: client, progress: progress)
        }
        var hash = SHA256()
        if let saved {
            guard saved.asset == asset.id, saved.owner == asset.ownerId, saved.quality == quality,
                  saved.revision == revision else { throw DownloadIssue.changed }
            hash = try verifiedPrefix(saved)
            progress.update(saved.offset, saved.total)
        }
        var window: Int64 = 512 * 1024
        while true {
            try Task.checkCancellation()
            let start = saved?.offset ?? 0
            let total = saved?.total
            let end = start + min(window, (total ?? Int64.max) - start) - 1
            var part = request
            part.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
            part.setValue(saved?.validator, forHTTPHeaderField: "If-Range")
            let began = Date()
            let (file, http) = try await Self.whole(part, client: client, progress: progress)
            defer { withExtendedLifetime(file) {} }
            try Task.checkCancellation()
            if http.statusCode == 416 {
                discard()
                return try await Self.whole(request, client: client, progress: progress)
            }
            // If-Range can legitimately return the whole new representation. Never splice in the old prefix.
            if http.statusCode == 200 {
                discard()
                guard http.value(forHTTPHeaderField: "Content-Range") == nil else { throw DownloadIssue.restart }
                return (file, http)
            }
            guard http.statusCode == 206 else { return (file, http) }
            let tag = http.value(forHTTPHeaderField: "ETag")
            let modified = http.value(forHTTPHeaderField: "Last-Modified")
            let range = http.value(forHTTPHeaderField: "Content-Range") ?? ""
            guard let length = Int64(range.split(separator: "/").last ?? ""), length > start,
                  range == "bytes \(start)-\(min(end, length - 1))/\(length)",
                  let mime = http.mimeType, let final = http.url,
                  (http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased() ?? "identity") == "identity",
                  try MediaQuality.deliveredQuality(quality, finalURL: final) == quality,
                  !Self.editedOriginal(quality, final),
                  let count = try file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  Int64(count) == min(end + 1, length) - start,
                  http.expectedContentLength < 0 || http.expectedContentLength == Int64(count)
            else { throw DownloadIssue.restart }
            if let saved {
                guard saved.total == length, saved.etag == tag, saved.modified == modified, saved.mime == mime
                else { throw DownloadIssue.restart }
            }
            if start == 0 && Int64(count) == length { return (file, http) }
            let next = start + Int64(count)
            let data = try Data(contentsOf: file.url)
            hash.update(data: data)
            let state = Checkpoint(asset: asset.id, revision: revision, owner: asset.ownerId, quality: quality,
                                   etag: tag, modified: modified, mime: mime, total: length,
                                   offset: next, digest: Data(hash.finalize()))
            guard state.validator != nil else {
                // A weak ETag alone cannot be sent in If-Range.
                return try await Self.whole(request, client: client, progress: progress)
            }
            try Task.checkCancellation()
            if start == 0 {
                discard()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try data.write(to: body, options: .withoutOverwriting)
            } else {
                let output = try FileHandle(forWritingTo: body)
                defer { try? output.close() }
                try output.truncate(atOffset: UInt64(start))
                try output.seek(toOffset: UInt64(start))
                try output.write(contentsOf: data)
            }
            progress.update(next, length)
            if next == length {
                // Keep the previous checkpoint until the final revision check and exclusive publish succeed.
                return (MediaDownload(body, removeOnDeinit: false), http)
            }
            try JSONEncoder().encode(state).write(to: metadata, options: .atomic)
            saved = state
            // Aim for a few seconds between commits on slower links and fewer requests on fast ones.
            window = Int64(min(8 * 1024 * 1024, max(512 * 1024, Double(count) * 3 / max(0.01, -began.timeIntervalSinceNow))))
        }
    }

    static func editedOriginal(_ quality: MediaQuality, _ url: URL) -> Bool {
        quality == .original && URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains {
            $0.name == "edited" && $0.value == "true"
        } == true
    }

    static func whole(_ request: URLRequest, client: ImmichClient,
                      progress: AssetsDownloadProgress) async throws -> (MediaDownload, HTTPURLResponse) {
        let (url, response) = try await client.download(for: request, delegate: progress)
        let file = MediaDownload(url)
        guard let http = response as? HTTPURLResponse,
              http.statusCode != 206 || request.value(forHTTPHeaderField: "Range") != nil else {
            throw URLError(.badServerResponse)
        }
        return (file, http)
    }
}
