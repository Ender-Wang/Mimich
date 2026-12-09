import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

enum OfflinePhotoQuality: String, CaseIterable, Identifiable {
    case thumbnail, preview
    var id: Self { self }
    var title: LocalizedStringResource {
        switch self {
        case .thumbnail: "Thumbnails"
        case .preview: "Previews"
        }
    }
}

struct OfflineLaunch {
    let store: OfflinePhotoStore
    let snapshot: OfflinePhotoStore.Snapshot
    let initialPage: [OfflinePhoto]
}

@MainActor @Observable
final class OfflineLibrary {
    let store: OfflinePhotoStore
    private(set) var snapshot: OfflinePhotoStore.Snapshot?
    private(set) var progress: Int?
    private(set) var error: String?
    @ObservationIgnored private var refresh: Task<Void, Never>?
    @ObservationIgnored private var refreshID: UUID?

    init(store: OfflinePhotoStore) { self.store = store }

    func load() async {
        snapshot = try? await store.snapshot()
    }

    func revalidateMembership(client: ImmichClient, handle: @MainActor @Sendable (Error) -> Void) async {
        guard let existing = try? await store.snapshot(),
              let coverage = try? await store.coveredBuckets(in: existing), !coverage.isEmpty else { return }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.networkServiceType = .background
        let source = client.isolatedClient(config)
        defer { source.invalidateSession() }
        do {
            let query = TimelineQuery(withPartners: false)
            let latest = try await source.timeBuckets(query)
            try Task.checkCancellation()
            let counts = Dictionary(latest.map { ($0.timeBucket, $0.count) }, uniquingKeysWith: { first, _ in first })
            for (bucket, expected) in coverage {
                guard counts[bucket] == expected.count,
                      try await source.timeBucket(bucket, query).id == expected else {
                    try Task.checkCancellation()
                    try await store.reject(existing)
                    await load()
                    return
                }
                try Task.checkCancellation()
            }
        } catch ImmichError.http(403, _), ImmichError.http(404, _) {
            if !Task.isCancelled { try? await store.reject(existing); await load() }
        } catch {
            if !Task.isCancelled { handle(error) }
        }
    }

    func refresh(client: ImmichClient, owner: String, quality: OfflinePhotoQuality, videos: Bool, handle: @escaping (Error) -> Void) {
        guard refresh == nil else { return }
        let token = UUID()
        refreshID = token
        error = nil
        progress = 0
        refresh = Task {
            do {
                let snapshot = try await OfflineRefresh.run(store: store, client: client, owner: owner, quality: quality, videos: videos) { [weak self] count in
                    guard self?.refreshID == token else { return }
                    self?.progress = count
                }
                if refreshID == token { self.snapshot = snapshot }
            } catch is CancellationError {
            } catch {
                if refreshID == token {
                    await load()
                    if refreshID == token { self.error = error.localizedDescription; handle(error) }
                }
            }
            if refreshID == token {
                refresh = nil
                refreshID = nil
                progress = nil
            }
        }
    }

    func cancel() {
        refresh?.cancel()
    }

    func clear() async {
        cancel()
        do {
            try await store.clear()
            snapshot = nil
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    func invalidateForMutation<Result>(_ work: () async throws -> Result) async throws -> Result {
        cancel()
        let token = try await store.beginMutation()
        snapshot = nil
        do {
            let result = try await work()
            await store.endMutation(token)
            return result
        } catch {
            await store.endMutation(token)
            throw error
        }
    }
}

private enum OfflineRefresh {
    static func run(store: OfflinePhotoStore, client: ImmichClient, owner: String, quality: OfflinePhotoQuality, videos: Bool,
                    progress: @MainActor @Sendable (Int) -> Void) async throws -> OfflinePhotoStore.Snapshot {
        let candidate = try await store.begin()
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        let source = client.isolatedClient(config)
        defer { source.invalidateSession() }
        do {
            guard try await source.currentUser().id == owner else { throw ImmichError.unauthorized(nil) }
            let query = TimelineQuery(withPartners: false)
            let buckets = try await source.timeBuckets(query)
            var rows: [OfflinePhoto] = []
            var remaining = OfflinePhotoStore.byteBudget
            var coverage: [String: [String]] = [:]
            for bucket in buckets where bucket.count > 0 {
                guard bucket.count <= OfflinePhotoStore.limit - rows.count else { break }
                let scope = try await source.timeBucket(bucket.timeBucket, query)
                guard scope.id.count == bucket.count, scope.id.count == scope.isImage.count else { throw RefreshError.incomplete }
                coverage[bucket.timeBucket] = scope.id
                for id in scope.id {
                    try Task.checkCancellation()
                    let before = try await source.asset(id)
                    guard eligible(before, owner: owner), let revision = before.updatedAt else { throw RefreshError.incomplete }
                    let video = before.type == .video
                    var row = OfflinePhoto(id: id, date: ImmichDate.parse(before.localDateTime), isVideo: video, isFavorite: before.isFavorite)
                    row.assetRevision = revision
                    row.imageName = try await retain(source.thumbnailRequest(id, size: .thumbnail), client: source, store: store,
                                                     candidate: candidate, rendition: .thumbnail, remaining: &remaining)
                    let after = try await source.asset(id)
                    guard eligible(after, owner: owner), after.updatedAt == revision else { throw RefreshError.incomplete }
                    rows.append(row)
                    await progress(rows.count)
                }
            }
            if quality == .preview || videos {
                for index in rows.indices {
                    try Task.checkCancellation()
                    guard remaining > 0 else { break }
                    let row = rows[index]
                    let rendition: Rendition = row.isVideo ? .playback : .preview
                    guard row.isVideo ? videos : quality == .preview else { continue }
                    let before = try await source.asset(row.id)
                    guard eligible(before, owner: owner), before.updatedAt == row.assetRevision else { throw RefreshError.incomplete }
                    let request = row.isVideo ? try source.request("assets/\(row.id)/video/playback") : source.thumbnailRequest(row.id, size: .preview)
                    let file = try await retain(request, client: source, store: store, candidate: candidate, rendition: rendition, remaining: &remaining)
                    let after = try await source.asset(row.id)
                    guard eligible(after, owner: owner), after.updatedAt == row.assetRevision else { throw RefreshError.incomplete }
                    if row.isVideo { rows[index].playbackName = file }
                    else { rows[index].previewName = file }
                }
            }
            for (bucket, ids) in coverage {
                guard try await source.timeBucket(bucket, query).id == ids else { throw RefreshError.incomplete }
            }
            guard !rows.isEmpty || buckets.isEmpty else { throw RefreshError.bucketTooLarge }
            try Task.checkCancellation()
            return try await store.publish(rows, in: candidate, buckets: coverage)
        } catch {
            switch error {
            case ImmichError.http(403, _), ImmichError.http(404, _), ImmichError.unauthorized, RefreshError.incomplete:
                try await store.reject(candidate)
            default:
                await store.discard(candidate)
            }
            throw error
        }
    }

    private static func eligible(_ asset: AssetResponse, owner: String) -> Bool {
        asset.ownerId == owner && asset.visibility == "timeline" && !asset.isTrashed
    }

    private enum Rendition { case thumbnail, preview, playback }

    private static func retain(_ input: URLRequest, client: ImmichClient, store: OfflinePhotoStore,
                               candidate: OfflinePhotoStore.Draft, rendition: Rendition, remaining: inout Int64) async throws -> String? {
        let video = rendition == .playback
        let limit = min(remaining, video ? 512 << 20 : 16 << 20)
        guard limit > 0 else { throw RefreshError.storageLimit }
        try await store.requireDiskHeadroom(in: candidate, transferLimit: limit)
        var request = input
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let budget = TransferByteLimit(limit)
        let (file, response): (URL, URLResponse)
        do { (file, response) = try await client.download(for: request, delegate: budget) }
        catch {
            if budget.exceeded.withLock({ $0 }) {
                if rendition != .thumbnail { return nil }
                throw RefreshError.storageLimit
            }
            throw error
        }
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 401 { throw ImmichError.unauthorized(nil) }
        if rendition != .thumbnail && [404, 415].contains(http.statusCode) { return nil }
        guard http.statusCode == 200 else { throw ImmichError.http(http.statusCode, nil) }
        let size = Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        guard size > 0, size <= limit, response.expectedContentLength < 0 || response.expectedContentLength == size else {
            throw URLError(.badServerResponse)
        }
        guard let mime = http.mimeType, let type = UTType(mimeType: mime), type.conforms(to: video ? .movie : .image),
              let ext = type.preferredFilenameExtension else { throw URLError(.cannotDecodeContentData) }
        if !video {
            guard let image = CGImageSourceCreateWithURL(file as CFURL, nil), CGImageSourceGetCount(image) > 0 else {
                throw URLError(.cannotDecodeContentData)
            }
        }
        try Task.checkCancellation()
        let name = try await store.keep(file, in: candidate, suffix: "." + ext)
        remaining -= size
        return name
    }

    private enum RefreshError: LocalizedError {
        case incomplete, bucketTooLarge, storageLimit
        var errorDescription: String? {
            switch self {
            case .incomplete: String(localized: "The library changed during the offline refresh. Refresh again to save a consistent copy.")
            case .bucketTooLarge: String(localized: "The newest month has more assets than this offline cache can hold.")
            case .storageLimit: String(localized: "The offline cache reached its storage limit.")
            }
        }
    }
}
