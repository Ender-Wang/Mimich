import AVFoundation
import Foundation
import ImageIO
import Photos
import Synchronization
import UniformTypeIdentifiers

/// The async download API owns the file callbacks, including didWriteData on macOS.
/// Observe the task itself while URLSession streams the response to disk.
final class AssetsDownloadProgress: NSObject, URLSessionTaskDelegate, Sendable {
    private let observation = Mutex<NSKeyValueObservation?>(nil)
    private let lastUpdate = Mutex<ContinuousClock.Instant?>(nil)
    let update: @Sendable (Int64, Int64) -> Void
    init(update: @escaping @Sendable (Int64, Int64) -> Void) { self.update = update }
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let token = task.observe(\.countOfBytesReceived, options: [.new]) { [weak self] task, _ in
            let received = task.countOfBytesReceived
            if let http = task.response as? HTTPURLResponse, http.statusCode == 206,
               let range = http.value(forHTTPHeaderField: "Content-Range"), range.hasPrefix("bytes "),
               let start = Int64(range.dropFirst(6).prefix { $0 != "-" }),
               let total = range.split(separator: "/").last.flatMap({ Int64($0) }),
               start >= 0, start < total, received >= 0, received <= total - start {
                self?.report(start + received, total: total)
            } else {
                self?.report(received, total: task.countOfBytesExpectedToReceive)
            }
        }
        observation.withLock { $0 = token }
    }

    private func report(_ received: Int64, total: Int64) {
        let due = lastUpdate.withLock { last in
            let now = ContinuousClock.now
            if let last, now - last < .milliseconds(100), received != total { return false }
            last = now
            return true
        }
        if due { update(received, total) }
    }
}

struct DownloadRequest: Codable, Sendable {
    let asset: String
    let quality: MediaQuality
    var motionID: String?
}

enum DownloadArchive: Codable, Sendable {
    case selection([String])
    case album(String)
    case part(ids: [String], number: Int, count: Int)

    var detail: String {
        guard case let .part(_, number, count) = self, count > 1 else { return "ZIP" }
        return String(localized: "ZIP · Part \(number) of \(count)")
    }

    func contains(any ids: Set<String>) -> Bool {
        switch self {
        case .selection(let assets), .part(let assets, _, _): assets.contains(where: ids.contains)
        case .album: false
        }
    }
}

enum DownloadIssue: Error {
    case unavailable, changed, quality(MediaQuality), folder, invalidLivePhoto, restart

    var message: String {
        switch self {
        case .unavailable: String(localized: "This file is no longer available.")
        case .changed: String(localized: "The asset changed. Retry to download the latest version.")
        case .restart: String(localized: "Couldn’t verify the saved bytes. Restart this download.")
        case .quality(let actual): String(localized: "Immich returned \(actual.name) quality. No file was saved.")
        case .folder: String(localized: "Choose a writable folder to retry.")
        case .invalidLivePhoto: String(localized: "The originals don’t form a valid Live Photo. Nothing was saved.")
        }
    }
}

/// Stage on the destination volume. A cancelled operation only releases its private directory.
struct DownloadDelivery: Sendable {
    let directory: MediaDownload
    let name: String
    let bytes: Int64
    let cached: Bool

    func publish(in folder: URL) throws -> URL {
        let source = directory.url.appending(component: name)
        let original = folder.appending(component: name)
        var candidate = original
        var number = 1
        while true {
            try Task.checkCancellation()
            if renamex_np(source.path, candidate.path, UInt32(RENAME_EXCL)) == 0 { return candidate }
            guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let stem = original.deletingPathExtension().lastPathComponent
            candidate = folder.appending(component: "\(stem) (\(number))")
            if !original.pathExtension.isEmpty { candidate.appendPathExtension(original.pathExtension) }
            number += 1
        }
    }

    @concurrent static func prepareArchive(ids: [String], name: String, client: ImmichClient, folder: URL,
                                           progress: AssetsDownloadProgress) async throws -> Self {
        let fm = FileManager.default
        let request = try client.assetsArchiveRequest(ids, archiveName: String(name.dropLast(4)))
        let (file, response) = try await client.download(for: request, delegate: progress)
        defer { try? fm.removeItem(at: file) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard http.statusCode == 200 else {
            throw ImmichError.http(http.statusCode, String(localized: "The archive could not be downloaded."))
        }
        // Immich can stream ZIPs without Content-Length. Check both ends without loading the archive into memory.
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        guard size >= 22, response.expectedContentLength < 0 || response.expectedContentLength == Int64(size),
              try handle.read(upToCount: 4) == Data([0x50, 0x4b, 3, 4]) else { throw URLError(.cannotDecodeContentData) }
        let length = min(Int(size), 22 + Int(UInt16.max))
        try handle.seek(toOffset: size - UInt64(length))
        guard let tail = try handle.read(upToCount: length),
              let end = tail.range(of: Data([0x50, 0x4b, 5, 6]), options: .backwards)?.lowerBound,
              end + 22 <= tail.count,
              end + 22 + Int(tail[end + 20]) + 256 * Int(tail[end + 21]) == tail.count else {
            throw URLError(.cannotDecodeContentData)
        }
        // Without a disposition Foundation infers "archive.zip" from the endpoint for every part.
        var filename = name
        if http.value(forHTTPHeaderField: "Content-Disposition")?.localizedCaseInsensitiveContains("filename") == true,
           let suggested = response.suggestedFilename, suggested == (suggested as NSString).lastPathComponent,
           suggested.lowercased().hasSuffix(".zip"), !suggested.hasPrefix(".") {
            filename = suggested
        }
        let temp = MediaDownload(try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true))
        try fm.moveItem(at: file, to: temp.url.appending(component: filename))
        return Self(directory: temp, name: filename, bytes: Int64(size), cached: false)
    }

    @concurrent static func prepare(_ job: DownloadRequest, client: ImmichClient, store: LibraryIndexStore?,
                                    owner: String?, folder: URL, progress: AssetsDownloadProgress, partial: DownloadPartial? = nil,
                                    identify: @MainActor @Sendable (String) -> Void) async throws -> Self {
        func details(_ id: String, pairedWith photo: AssetResponse? = nil) async throws -> AssetResponse {
            try Task.checkCancellation()
            var request = try client.request("assets/\(id)")
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let asset = try JSONDecoder().decode(AssetResponse.self, from: await client.data(for: request))
            guard asset.id == id, !asset.isTrashed, asset.visibility != "locked",
                  asset.visibility != "hidden" || photo != nil
            else { throw DownloadIssue.unavailable }
            if let photo {
                guard photo.livePhotoVideoId == asset.id, photo.type == .image, asset.type == .video,
                      photo.ownerId != nil, photo.ownerId == asset.ownerId else { throw DownloadIssue.unavailable }
            }
            return asset
        }
        func checkRevision(_ current: AssetResponse, against original: AssetResponse) throws {
            guard current.updatedAt == original.updatedAt, current.ownerId == original.ownerId,
                  current.thumbhash == original.thumbhash, current.type == original.type,
                  current.livePhotoVideoId == original.livePhotoVideoId else { throw DownloadIssue.changed }
        }

        let asset = try await details(job.asset)
        guard (asset.type == .image && MediaQuality.photos.contains(job.quality))
            || (asset.type == .video && [.playback, .original].contains(job.quality)) else { throw DownloadIssue.unavailable }
        let motionID = job.quality == .original && asset.type == .image ? asset.livePhotoVideoId : nil
        if let expected = job.motionID, expected != motionID { throw DownloadIssue.changed }
        let fm = FileManager.default
        let temp = MediaDownload(try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true))
        guard let motionID else {
            await identify(asset.originalFileName)
            let file = try await stage(asset, quality: job.quality, client: client, store: store, owner: owner,
                                       folder: temp.url, progress: progress, partial: partial)
            try await checkRevision(details(job.asset), against: asset)
            return Self(directory: temp, name: file.url.lastPathComponent, bytes: file.bytes, cached: file.cached)
        }

        // Keep both originals private until the validated package can be published in one rename.
        let movie = try await details(motionID, pairedWith: asset)
        let stem = (safeName(asset) as NSString).deletingPathExtension
        let name = stem + ".pvt"
        await identify(name)
        let package = temp.url.appending(component: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: package, withIntermediateDirectories: false)
        let still = try await stage(asset, quality: .original, client: client, store: store, owner: owner,
                                    folder: package, progress: AssetsDownloadProgress { bytes, _ in progress.update(bytes, -1) })
        let motionProgress = AssetsDownloadProgress { bytes, total in
            progress.update(still.bytes + bytes, total > 0 ? still.bytes + total : -1)
        }
        let motion = try await stage(movie, quality: .original, client: client, store: store, owner: owner,
                                     folder: package, progress: motionProgress, pairedStem: stem, partial: partial)
        try await validateLivePhoto(still: still.url, motion: motion.url)
        let metadata = try PropertyListSerialization.data(fromPropertyList: ["PFVideoComplementMetadataVersionKey": "1"],
                                                          format: .xml, options: 0)
        try metadata.write(to: package.appending(component: "metadata.plist"), options: .withoutOverwriting)
        try await checkRevision(details(motionID, pairedWith: asset), against: movie)
        try await checkRevision(details(job.asset), against: asset)
        return Self(directory: temp, name: name, bytes: still.bytes + motion.bytes, cached: still.cached && motion.cached)
    }

    private static func validateLivePhoto(still: URL, motion: URL) async throws {
        try Task.checkCancellation()
        // PhotoKit can deliver intermediate results. Only a final, playable pair counts.
        let finished = Mutex(false)
        let valid: Bool = await withCheckedContinuation { continuation in
            PHLivePhoto.request(withResourceFileURLs: [still, motion], placeholderImage: nil,
                                targetSize: .zero, contentMode: .aspectFit) { photo, info in
                guard info[PHLivePhotoInfoIsDegradedKey] as? Bool != true else { return }
                let first = finished.withLock { done in
                    guard !done else { return false }
                    done = true
                    return true
                }
                if first { continuation.resume(returning: photo != nil) }
            }
        }
        try Task.checkCancellation()
        guard valid else { throw DownloadIssue.invalidLivePhoto }
    }

    private static func safeName(_ asset: AssetResponse) -> String {
        let raw = asset.originalFileName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return raw.isEmpty || raw.hasPrefix(".") ? "Download" : raw
    }

    private static func stage(_ asset: AssetResponse, quality: MediaQuality, client: ImmichClient,
                              store: LibraryIndexStore?, owner: String?, folder: URL,
                              progress: AssetsDownloadProgress, pairedStem: String? = nil,
                              partial: DownloadPartial? = nil) async throws -> (url: URL, bytes: Int64, cached: Bool) {
        try Task.checkCancellation()
        let source: MediaDownload
        let cached: Bool
        var movieExtension: String?
        var candidate: (file: MediaDownload, digest: String, validator: String)?
        if let store, let owner, asset.ownerId == owner, asset.visibility == "timeline",
           let local = try? await store.exportSource(asset.id, revision: asset.updatedAt, thumbhash: asset.thumbhash, quality: quality),
           (try? MediaImage.digest(at: local.file.url)) == local.digest {
            candidate = local
        }
        if let candidate, candidate.validator.isEmpty {
            source = candidate.file
            cached = true
            movieExtension = source.url.pathExtension
        } else {
            try Task.checkCancellation()
            var request: URLRequest
            switch quality {
            case .thumbnail: request = client.thumbnailRequest(asset.id, size: .thumbnail)
            case .preview: request = client.thumbnailRequest(asset.id, size: .preview)
            case .full: request = client.thumbnailRequest(asset.id, size: .fullsize)
            case .original: request = client.originalRequest(asset.id)
            case .playback: request = try client.request("assets/\(asset.id)/video/playback")
            case .poster: throw DownloadIssue.unavailable
            }
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            if let candidate { request.setValue(candidate.validator, forHTTPHeaderField: "If-None-Match") }
            let received: MediaDownload
            let http: HTTPURLResponse
            if let partial, candidate == nil, quality == .original || quality == .playback || quality == .full {
                (received, http) = try await partial.fetch(request, asset: asset, quality: quality, client: client, progress: progress)
            } else {
                (received, http) = try await DownloadPartial.whole(request, client: client, progress: progress)
            }
            guard let final = http.url else { throw URLError(.badServerResponse) }
            if http.statusCode == 401 { throw ImmichError.unauthorized(nil) }
            if DownloadPartial.editedOriginal(quality, final) { throw URLError(.badServerResponse) }
            if http.statusCode == 304, let candidate {
                source = candidate.file
                cached = true
                movieExtension = source.url.pathExtension
            } else {
                source = received
                cached = false
                guard http.statusCode == 200 || http.statusCode == 206 else { throw ImmichError.http(http.statusCode, nil) }
                let delivered = try MediaQuality.deliveredQuality(quality, finalURL: final)
                guard delivered == quality else { throw DownloadIssue.quality(delivered) }
                let size = try received.url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size > 0, http.statusCode == 206 || http.expectedContentLength < 0 || http.expectedContentLength == Int64(size),
                      let mime = http.mimeType, mime.hasPrefix(asset.type == .video ? "video/" : "image/")
                        || mime == "application/octet-stream" || (quality == .original && mime == asset.originalMimeType)
                else { throw URLError(.cannotDecodeContentData) }
                movieExtension = UTType(mimeType: mime)?.preferredFilenameExtension
            }
        }
        defer { withExtendedLifetime(source) {} }
        try Task.checkCancellation()
        var name = safeName(asset)
        if let pairedStem {
            let suffix = (name as NSString).pathExtension
            name = pairedStem + "." + (suffix.isEmpty ? "mov" : suffix)
        } else if quality != .original {
            let ext: String
            if asset.type == .video {
                guard let movieExtension, !movieExtension.isEmpty else { throw URLError(.cannotDecodeContentData) }
                ext = movieExtension
            } else {
                guard let image = CGImageSourceCreateWithURL(source.url as CFURL, nil),
                      CGImageSourceGetStatus(image) == .statusComplete,
                      let type = CGImageSourceGetType(image), let suffix = UTType(type as String)?.preferredFilenameExtension
                else { throw URLError(.cannotDecodeContentData) }
                ext = suffix
            }
            name = (name as NSString).deletingPathExtension + "." + ext
        }
        let stage = folder.appending(component: name)
        try FileManager.default.copyItem(at: source.url, to: stage)
        if quality == .playback {
            let movie = AVURLAsset(url: stage, options: [
                AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)
            ])
            guard try await movie.load(.isPlayable), try await !movie.loadTracks(withMediaType: .video).isEmpty
            else { throw URLError(.cannotDecodeContentData) }
        }
        let bytes = try stage.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        if quality == .original, let expected = asset.exifInfo?.fileSizeInByte, expected > 0, Int64(bytes) != expected {
            throw URLError(.cannotDecodeContentData)
        }
        if quality == .original, let checksum = asset.checksum, Data(base64Encoded: checksum)?.count == 20,
           try UploadMultipart.checksum(stage) != checksum { throw DownloadIssue.restart }
        return (stage, Int64(bytes), cached)
    }
}
