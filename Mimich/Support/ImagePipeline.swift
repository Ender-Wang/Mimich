import CoreGraphics
import Foundation
import ImageIO
import Synchronization
#if canImport(Nuke)
import AppKit
import Nuke
#endif

/// Opt in with MIMICH_TRACE_MEDIA=1, then use Copy Cache Diagnostics in Settings.
/// Only aggregate counts are retained. No asset IDs, paths, URLs or account data.
enum MediaSourceTrace {
    enum Source: String, CaseIterable, Sendable {
        case offlineManaged, offlineHTTP, offlineMiss
        case pipelineManaged, pipelineTransport
        case qualityCancelled, originalDisplayed, originalUnavailable
        case localVideoFirstFrame, remoteVideoFirstFrame, localVideoFailed
    }

    #if DEBUG
    static let enabled = ProcessInfo.processInfo.environment["MIMICH_TRACE_MEDIA"] == "1"
    private static let counts = Mutex<[Source: Int]>([:])

    static var summary: String {
        let values = counts.withLock { $0 }
        return "media sources sinceLaunch " + Source.allCases.map {
            "\($0.rawValue)=\(values[$0, default: 0])"
        }.joined(separator: " ")
    }
    #endif

    static func record(_ source: Source) {
        #if DEBUG
        guard enabled else { return }
        counts.withLock { $0[source, default: 0] += 1 }
        #endif
    }
}

/// Size in backing pixels. Bucketing limits churn as a window is dragged between widths.
struct DisplayThumbnail: Hashable, Sendable {
    enum Surface: String, CaseIterable, Sendable { case grid, timeline, browse, albumCover, mapPin, mapPlace, person, globe }

    let size: ImmichClient.ThumbnailSize
    let pixels: Int
    let surface: Surface

    init(size: ImmichClient.ThumbnailSize, pixelWidth: CGFloat, pixelHeight: CGFloat, cropRatio: Double? = nil,
         surface: Surface = .grid) {
        let ratio = surface == .globe ? 2 : cropRatio ?? 1
        let scale = ratio.isFinite && ratio > 0 ? min(2, max(ratio, 1 / ratio)) : 1
        let edge = min(2048, max(1, max(pixelWidth, pixelHeight) * scale))
        self.size = size
        self.surface = surface
        pixels = Int((edge / 32).rounded(.up)) * 32
    }
}

/// Loads and decodes Immich media off the main thread with a memory cache in front of the
/// cached URLSession. Cancelling the calling task cancels the network request, which keeps
/// fast scrolling responsive.
final class ImagePipeline: Sendable {
    private static let displayCacheCost = 128 << 20
    private static let standardThumbnail = DisplayThumbnail(size: .thumbnail, pixelWidth: 320, pixelHeight: 320)
    private static let personRendition = DisplayThumbnail(size: .thumbnail, pixelWidth: 320, pixelHeight: 320, surface: .person)

    enum DisplayBackend: String, Sendable {
        case imageIO, nuke

        static let selected: Self = {
            #if canImport(Nuke)
            #if DEBUG
            if ProcessInfo.processInfo.environment["MIMICH_DISPLAY_IMAGE_PIPELINE"]?.lowercased() == "imageio" {
                return .imageIO
            }
            #endif
            return .nuke
            #else
            return .imageIO
            #endif
        }()
    }

    let client: ImmichClient
    private let thumbnailSlots = ThumbnailLoadSlots(limit: 6)
    private let retryAfter = Mutex<ContinuousClock.Instant?>(nil)

    var deferringThumbnails: Bool {
        retryAfter.withLock { deadline in deadline.map { .now < $0 } ?? false }
    }

    func deferThumbnails() {
        retryAfter.withLock { $0 = .now + .seconds(15) }
    }

    func resumeThumbnails() -> Bool {
        retryAfter.withLock {
            let paused = $0 != nil
            $0 = nil
            return paused
        }
    }
    // NSCache is thread-safe.
    private let cache = BitmapMemoryCache(costLimit: 64 << 20)
    nonisolated(unsafe) private let displayCache: NSCache<NSString, DisplayBitmap>
    #if canImport(Nuke)
    private let nuke = DisplayBackend.selected == .nuke ? DisplayNukePipeline(cacheCost: ImagePipeline.displayCacheCost) : nil
    #endif
    #if DEBUG
    private let imageIOCacheTrace = DisplayImageMemoryTrace.isEnabled ? ImageIOCacheTrace() : nil
    #endif

    private let evictionLock = NSLock()
    nonisolated(unsafe) private var revisions: [String: Int] = [:]
    nonisolated(unsafe) private var revision = 0
    /// Originals already found to be SDR, so the viewer doesn't download them again.
    nonisolated(unsafe) private var sdrOriginals: Set<String> = []

    enum ManagedUse: Sendable { case tile, preview, full, original }
    typealias ManagedSource = @Sendable (String, ManagedUse) async -> MediaArtwork?
    private let managedImage: ManagedSource?
    private let localArtwork: (@Sendable (String, Bool, Bool) async -> MediaArtwork?)?

    init(client: ImmichClient, localArtwork: (@Sendable (String, Bool, Bool) async -> MediaArtwork?)? = nil,
         managedImage: ManagedSource? = nil) {
        self.localArtwork = localArtwork
        self.managedImage = managedImage
        self.client = client
        let displayCache = NSCache<NSString, DisplayBitmap>()
        displayCache.totalCostLimit = Self.displayCacheCost
        displayCache.countLimit = 1200
        self.displayCache = displayCache
        #if DEBUG
        displayCache.delegate = imageIOCacheTrace
        #endif
    }

    func cachedThumbnail(_ id: String, size: ImmichClient.ThumbnailSize, edited: Bool = true) -> CGImage? {
        if edited, size == .thumbnail { return cachedDisplayThumbnail(id, rendition: Self.standardThumbnail) }
        return cache.image(for: "\(id)-\(size.rawValue)-\(edited)")
    }

    func thumbnail(_ id: String, size: ImmichClient.ThumbnailSize, edited: Bool = true) async -> CGImage? {
        if edited, size == .thumbnail { return await displayThumbnail(id, rendition: Self.standardThumbnail) }
        if let localArtwork {
            guard let bytes = (await localArtwork(id, false, size != .thumbnail))?.data else { return nil }
            return Self.decode(bytes, maxPixelSize: size == .thumbnail ? 384 : 1600)
        }
        if edited, size == .preview, let bytes = (await managedImage?(id, .preview))?.data, !Task.isCancelled,
           let image = Self.decode(bytes, maxPixelSize: 1600) { return image }
        return await load(client.thumbnailRequest(id, size: size, edited: edited), key: "\(id)-\(size.rawValue)-\(edited)", maxPixelSize: nil)?.image
    }

    func cachedDisplayThumbnail(_ id: String, rendition: DisplayThumbnail) -> CGImage? {
        guard let entry = displayBitmap(key: displayKey(id, size: rendition.size, surface: rendition.surface)),
              entry.pixels == rendition.pixels else { return nil }
        return entry.image
    }

    func cachedDisplayThumbnailForTransition(_ id: String, surface: DisplayThumbnail.Surface? = nil) -> CGImage? {
        for surface in surface.map({ [$0] }) ?? [.timeline, .grid, .browse] {
            if let bitmap = displayBitmap(key: displayKey(id, size: .preview, surface: surface))
                ?? displayBitmap(key: displayKey(id, size: .thumbnail, surface: surface)) { return bitmap.image }
        }
        return nil
    }

    private func displayKey(_ id: String, size: ImmichClient.ThumbnailSize, surface: DisplayThumbnail.Surface = .grid) -> String {
        "\(id)-display-\(surface.rawValue)-\(size.rawValue)"
    }

    private func demandKey(_ id: String, rendition: DisplayThumbnail) -> String {
        "\(displayKey(id, size: rendition.size, surface: rendition.surface))-\(rendition.pixels)"
    }

    private func displayBitmap(key: String) -> DisplayBitmap? {
        #if canImport(Nuke)
        if let nuke { return nuke.bitmap(key: key) }
        #endif
        return displayCache.object(forKey: key as NSString)
    }

    /// Browsing work shares a bounded queue with viewport prefetch.
    func displayThumbnail(_ id: String, rendition: DisplayThumbnail) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        if let cached = cachedDisplayThumbnail(id, rendition: rendition) { return cached }
        let queued = DisplayImageMemoryTrace.workStarted()
        let image = await thumbnailSlots.demand(key: demandKey(id, rendition: rendition), cached: {
            self.cachedDisplayThumbnail(id, rendition: rendition)
        }) {
            DisplayImageMemoryTrace.workFinished(.queue, started: queued)
            return await self.loadDisplayThumbnail(id, rendition: rendition, speculative: false)
        }
        if Task.isCancelled, queued != nil { DisplayImageMemoryTrace.demandCancelled() }
        if image == nil, !Task.isCancelled, deferringThumbnails, rendition.surface != .person,
           rendition.size == .thumbnail, let bytes = (await managedImage?(id, .original))?.data, !Task.isCancelled {
            // Never cache an unedited fallback under the edited tile key after a disconnect.
            return Self.decode(bytes, maxPixelSize: rendition.pixels)
        }
        if image == nil, !Task.isCancelled, deferringThumbnails, managedImage != nil,
           rendition.surface != .person, rendition.size != .thumbnail {
            // Use the thumbnail key so reconnecting can still upgrade this request.
            let fallback = DisplayThumbnail(size: .thumbnail, pixelWidth: CGFloat(rendition.pixels),
                                            pixelHeight: CGFloat(rendition.pixels), surface: rendition.surface)
            return await displayThumbnail(id, rendition: fallback)
        }
        return image
    }

    func prefetchDisplayThumbnail(_ id: String, rendition: DisplayThumbnail) async -> Bool {
        guard !Task.isCancelled, cachedDisplayThumbnail(id, rendition: rendition) == nil,
              await thumbnailSlots.beginPrefetch(key: demandKey(id, rendition: rendition)) else { return false }
        let image = await loadDisplayThumbnail(id, rendition: rendition, speculative: true)
        await thumbnailSlots.endPrefetch()
        return image != nil
    }

    @concurrent private func loadDisplayThumbnail(_ id: String, rendition: DisplayThumbnail, speculative: Bool,
                                                  accepting: (@Sendable (Data) -> Bool)? = nil) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        if accepting == nil, let cached = cachedDisplayThumbnail(id, rendition: rendition) { return cached }
        let key = displayKey(id, size: rendition.size, surface: rendition.surface)
        var request = rendition.surface == .person ? client.personThumbnailRequest(id) : client.thumbnailRequest(id, size: rendition.size, edited: true)
        if accepting != nil { request.cachePolicy = .reloadIgnoringLocalCacheData }
        let started = evictionLock.withLock { (revision, revisions[key, default: 0]) }
        let data: @Sendable () async throws -> Data = { [self, request] in
            if let localArtwork {
                guard let bytes = (await localArtwork(id, rendition.surface == .person, rendition.size != .thumbnail))?.data
                else { throw URLError(.resourceUnavailable) }
                return bytes
            }
            let use: ManagedUse = rendition.size == .thumbnail ? .tile : rendition.size == .preview ? .preview : .full
            if accepting == nil, rendition.surface != .person, let local = await managedImage?(id, use) {
                MediaSourceTrace.record(.pipelineManaged)
                return local.data
            }
            let bytes = try await thumbnailData(request)
            if let accepting, !accepting(bytes) { throw URLError(.resourceUnavailable) }
            if rendition.surface != .person, rendition.size == .thumbnail {
                // URLSession can supply cached or network bytes.
                MediaSourceTrace.record(.pipelineTransport)
            }
            return bytes
        }
        var image: CGImage?
        #if canImport(Nuke)
        if let nuke {
            let requestID = "\(key)-\(rendition.pixels)-\(started.0)-\(started.1)-\(accepting != nil)"
            image = await nuke.decode(key: requestID, pixels: rendition.pixels, speculative: speculative, data: data)
        } else {
            image = await decodeDisplay(pixels: rendition.pixels, data: data)
        }
        #else
        image = await decodeDisplay(pixels: rendition.pixels, data: data)
        #endif
        if rendition.surface == .globe, let source = image, !Task.isCancelled {
            image = GlobeThumbnail.project(source) ?? source
        }
        return evictionLock.withLock {
            guard started == (revision, revisions[key, default: 0]) else {
                client.session.configuration.urlCache?.removeCachedResponse(for: request)
                return nil
            }
            guard !Task.isCancelled, let image else { return nil }
            let bitmap = DisplayBitmap(image, pixels: rendition.pixels, key: key)
            #if canImport(Nuke)
            if let nuke { nuke.store(bitmap, key: key) }
            else { storeImageIO(bitmap) }
            #else
            storeImageIO(bitmap)
            #endif
            DisplayImageMemoryTrace.decoded(bytes: bitmap.cost, edge: max(image.width, image.height))
            return image
        }
    }

    private func storeImageIO(_ bitmap: DisplayBitmap) {
        #if DEBUG
        imageIOCacheTrace?.insert(bitmap)
        #endif
        displayCache.setObject(bitmap, forKey: bitmap.key as NSString, cost: bitmap.cost)
    }

    #if DEBUG
    func displayCacheReport() -> String {
        evictionLock.withLock {
            let stats: DisplayCacheStats
            #if canImport(Nuke)
            stats = nuke?.cacheStats() ?? imageIOCacheTrace?.stats ?? .init()
            #else
            stats = imageIOCacheTrace?.stats ?? .init()
            #endif
            let transportBytes = client.session.configuration.urlCache?.currentMemoryUsage ?? 0
            return "cacheBackend=\(DisplayBackend.selected.rawValue) displayCacheEntries=\(stats.entries) displayCacheBytes=\(stats.bytes) displayCacheLimitBytes=\(Self.displayCacheCost) displayEvictions=\(stats.evictions) displayInvalidations=\(stats.invalidations) transportCacheBytes=\(transportBytes)"
        }
    }

    func legacyMemoryReport() -> String {
        evictionLock.withLock {
            "\(cache.report("legacyDecoded")) imageRevisionKeys=\(revisions.count) knownSDROriginals=\(sdrOriginals.count)"
        }
    }
    #endif

    private func decodeDisplay(pixels: Int, data: @Sendable () async throws -> Data) async -> CGImage? {
        guard let data = try? await data(), !Task.isCancelled else { return nil }
        let started = DisplayImageMemoryTrace.workStarted()
        defer { DisplayImageMemoryTrace.workFinished(.decode, started: started) }
        return Self.decode(data, maxPixelSize: pixels)
    }

    // Check after admission to the load slots so queued cells observe the first transport failure.
    private func thumbnailData(_ request: URLRequest) async throws -> Data {
        try Task.checkCancellation()
        if deferringThumbnails, request.cachePolicy != .reloadIgnoringLocalCacheData {
            return try await client.withSession { session in
                guard let hit = session.configuration.urlCache?.cachedResponse(for: request),
                      (hit.response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.notConnectedToInternet) }
                return hit.data
            }
        }
        let started = DisplayImageMemoryTrace.workStarted()
        defer { DisplayImageMemoryTrace.workFinished(.transport, started: started) }
        do {
            return try await client.data(for: request)
        } catch {
            if !Task.isCancelled, ImmichClient.permitsOffline(error) { deferThumbnails() }
            throw error
        }
    }

    /// Grid work must not queue viewer or editor requests behind hundreds of cells.
    func gridThumbnail(_ id: String, size: ImmichClient.ThumbnailSize) async -> CGImage? {
        let rendition = size == .thumbnail ? Self.standardThumbnail : DisplayThumbnail(size: size, pixelWidth: 1024, pixelHeight: 1024)
        return await displayThumbnail(id, rendition: rendition)
    }

    func personThumbnail(_ id: String) async -> CGImage? {
        await displayThumbnail(id, rendition: Self.personRendition)
    }

    func invalidatePerson(_ id: String) {
        evictionLock.withLock {
            removeDisplayBitmap(key: displayKey(id, size: .thumbnail, surface: .person))
            client.session.configuration.urlCache?.removeCachedResponse(for: client.personThumbnailRequest(id))
        }
    }

    /// Featured thumbnails are generated asynchronously by the server.
    func refreshPersonThumbnail(_ id: String, replacing previous: Data?) async {
        invalidatePerson(id)
        for delay in [1, 3, 6] {
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            invalidatePerson(id)
            if await loadDisplayThumbnail(id, rendition: Self.personRendition, speculative: false,
                                          accepting: { $0 != previous }) != nil { return }
        }
        // Don't leave an old cached response behind after retries expire.
        invalidatePerson(id)
    }

    /// Full-resolution original (HEIC, RAW, JPEG…), downsampled to `maxPixelSize`.
    func original(_ id: String, maxPixelSize: Int = 8192, edited: Bool = false) async -> CGImage? {
        await originalPhoto(id, maxPixelSize: maxPixelSize, edited: edited)?.image
    }

    func originalPhoto(_ id: String, maxPixelSize: Int = 8192, edited: Bool = false) async -> ViewerPhoto? {
        if !edited, let local = await managedImage?(id, .original), !Task.isCancelled,
           let image = Self.decode(local.data, maxPixelSize: maxPixelSize) {
            return ViewerPhoto(image: image, sphere: nil, quality: local.quality, bytes: local.data.count)
        }
        guard localArtwork == nil else { return nil }
        let entry = await load(client.originalRequest(id, edited: edited), key: "\(id)-original-\(edited)",
                               maxPixelSize: maxPixelSize, isOriginal: true)
        return entry.map { ViewerPhoto(image: $0.image, sphere: $0.sphere, quality: .original, bytes: $0.bytes) }
    }

    // Carry XMP through the same cache entry as the decoded pixels, including prefetched previews.
    struct ViewerPhoto: Sendable {
        let image: CGImage
        let sphere: SphereMetadata?
        let quality: MediaQuality
        let bytes: Int?
    }

    private static func fittedPhoto(_ artwork: MediaArtwork, limit: Int) -> ViewerPhoto? {
        guard !Task.isCancelled, let image = decode(artwork.data, maxPixelSize: limit) else { return nil }
        let sphere = SphereMetadata.matchesCanvas(width: image.width, height: image.height) ? SphereMetadata(artwork.data) : nil
        return ViewerPhoto(image: image, sphere: sphere, quality: artwork.quality, bytes: artwork.data.count)
    }

    func viewerPhoto(_ id: String, originalLimit: Int? = nil, fittedPixels: Int = 2048) async -> ViewerPhoto? {
        let entry: DisplayBitmap?
        if let localArtwork {
            guard let local = await localArtwork(id, false, true) else { return nil }
            return Self.fittedPhoto(local, limit: originalLimit ?? fittedPixels)
        }
        if originalLimit == nil, let local = await managedImage?(id, .preview),
           let photo = Self.fittedPhoto(local, limit: fittedPixels) { return photo }
        if let originalLimit {
            entry = await load(client.originalRequest(id, edited: true), key: "\(id)-original-true",
                               maxPixelSize: originalLimit, isOriginal: true, cacheResult: false)
        } else {
            entry = await load(client.thumbnailRequest(id, size: .preview),
                               key: "\(id)-\(ImmichClient.ThumbnailSize.preview.rawValue)-true", maxPixelSize: nil)
        }
        if entry == nil, deferringThumbnails, !Task.isCancelled,
           let local = await managedImage?(id, .original),
           let photo = Self.fittedPhoto(local, limit: originalLimit ?? fittedPixels) { return photo }
        if entry == nil, originalLimit == nil, deferringThumbnails, managedImage != nil,
           let thumbnail = await displayThumbnail(id, rendition: Self.standardThumbnail) {
            return ViewerPhoto(image: thumbnail, sphere: nil, quality: .thumbnail, bytes: nil)
        }
        return entry.map {
            ViewerPhoto(image: $0.image, sphere: $0.sphere, quality: originalLimit == nil ? .preview : .original, bytes: $0.bytes)
        }
    }

    /// The original decoded to HDR, or nil when it has no gain map or HDR transfer function.
    /// Not cached in memory: an HDR bitmap uses 8 bytes per pixel. The compressed original
    /// stays in the URL cache, so returning to the photo only decodes it again.
    func hdrOriginal(_ id: String, maxPixelSize: Int) async -> CGImage? {
        let key = "\(id)-hdr"
        let started = evictionLock.withLock { sdrOriginals.contains(id) ? nil : (revision, revisions[key, default: 0]) }
        let request = client.originalRequest(id, edited: true)
        guard let started else { return nil }
        DisplayImageMemoryTrace.originalRequested()
        guard let data = try? await client.data(for: request) else { return nil }
        let image = Task.isCancelled ? nil : Self.decode(data, maxPixelSize: maxPixelSize, hdr: true)
        return evictionLock.withLock {
            // As in `load`: a download that outlived an eviction mustn't leave the old original cached.
            guard started == (revision, revisions[key, default: 0]) else {
                client.session.configuration.urlCache?.removeCachedResponse(for: request)
                return nil
            }
            guard !Task.isCancelled else { return nil }
            guard let image, image.contentHeadroom > 1 else { sdrOriginals.insert(id); return nil }
            return image
        }
    }

    func removeAll() {
        evictionLock.withLock {
            revision += 1
            sdrOriginals.removeAll()
            cache.removeAll()
            #if DEBUG
            imageIOCacheTrace?.removeAll()
            #endif
            displayCache.removeAllObjects()
            #if canImport(Nuke)
            nuke?.removeAll()
            #endif
            client.session.configuration.urlCache?.removeAllCachedResponses()
        }
    }

    // A quality reset leaves HTTP entries and the other type's decoded images intact.
    @concurrent func evictDecoded(ids: [String]) async {
        guard !ids.isEmpty else { return }
        evictionLock.withLock { revision += 1 }
        for id in ids {
            evictionLock.withLock {
                for surface in DisplayThumbnail.Surface.allCases where surface != .person {
                    for size in [ImmichClient.ThumbnailSize.thumbnail, .preview, .fullsize] {
                        let key = displayKey(id, size: size, surface: surface)
                        if displayBitmap(key: key) != nil { removeDisplayBitmap(key: key) }
                    }
                }
            }
        }
    }

    func evict(ids: [String]) {
        evictionLock.withLock {
            // Metadata adds edited/unedited variants, so evict both.
            for id in ids {
                sdrOriginals.remove(id)
                revisions["\(id)-hdr", default: 0] += 1
                for surface in DisplayThumbnail.Surface.allCases where surface != .person {
                    for size in [ImmichClient.ThumbnailSize.thumbnail, .preview, .fullsize] {
                        removeDisplayBitmap(key: displayKey(id, size: size, surface: surface))
                    }
                }
                for edited in [true, false] {
                    for size in [ImmichClient.ThumbnailSize.thumbnail, .preview, .fullsize] {
                        evict(key: "\(id)-\(size.rawValue)-\(edited)", request: client.thumbnailRequest(id, size: size, edited: edited))
                    }
                    evict(key: "\(id)-original-\(edited)", request: client.originalRequest(id, edited: edited))
                }
            }
        }
    }

    private func removeDisplayBitmap(key: String) {
        revisions[key, default: 0] += 1
        #if DEBUG
        imageIOCacheTrace?.remove(key)
        #endif
        displayCache.removeObject(forKey: key as NSString)
        #if canImport(Nuke)
        nuke?.remove(key: key)
        #endif
    }

    private func evict(key: String, request: URLRequest) {
        revisions[key, default: 0] += 1
        cache.remove(key)
        client.session.configuration.urlCache?.removeCachedResponse(for: request)
    }

    @concurrent private func load(_ request: URLRequest, key: String, maxPixelSize: Int?, isOriginal: Bool = false,
                                  cacheResult: Bool = true) async -> DisplayBitmap? {
        guard !Task.isCancelled else { return nil }
        let started = evictionLock.withLock { (revision, revisions[key, default: 0]) }
        if let cached = cache.entry(for: key), cacheResult || cached.image.width <= (maxPixelSize ?? .max) { return cached }
        if isOriginal { DisplayImageMemoryTrace.originalRequested() }
        let data = try? await (isOriginal ? client.data(for: request) : thumbnailData(request))
        guard !Task.isCancelled else { return nil }
        let entry = data.flatMap { bytes -> DisplayBitmap? in
            guard let image = Self.decode(bytes, maxPixelSize: maxPixelSize) else { return nil }
            let sphere = SphereMetadata.matchesCanvas(width: image.width, height: image.height) ? SphereMetadata(bytes) : nil
            return DisplayBitmap(image, pixels: 0, key: key, sphere: sphere, bytes: bytes.count)
        }
        return evictionLock.withLock {
            // A request started before eviction may finish after the delayed purge.
            guard started == (revision, revisions[key, default: 0]) else {
                client.session.configuration.urlCache?.removeCachedResponse(for: request)
                return nil
            }
            guard !Task.isCancelled, let entry else { return nil }
            if cacheResult { cache.insert(entry) }
            return entry
        }
    }

    /// `hdr` applies gain maps and keeps HLG/PQ highlights (extended range, 16 bits per channel).
    static func decode(_ data: Data, maxPixelSize: Int?, hdr: Bool = false) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if hdr { options[kCGImageSourceDecodeRequest] = kCGImageSourceDecodeToHDR }
        if let limit = thumbnailPixelLimit(for: source, requested: maxPixelSize) {
            options[kCGImageSourceThumbnailMaxPixelSize] = limit
        }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // ImageIO reports an error when the requested edge exceeds the encoded image.
    static func thumbnailPixelLimit(for source: CGImageSource, requested: Int?) -> Int? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = props[kCGImagePropertyPixelHeight] as? Int, height > 0 else { return requested }
        let edge = max(width, height)
        return min(requested ?? edge, edge)
    }
}

/// NSCache ownership accounting uses an entry identity, so replacing a key cannot retire its new bitmap.
final class BitmapMemoryCache: Sendable {
    nonisolated(unsafe) private let storage = NSCache<NSString, DisplayBitmap>()
    private let costLimit: Int
    #if DEBUG
    private let trace = DisplayImageMemoryTrace.isEnabled ? ImageIOCacheTrace() : nil
    private let mutationLock = NSLock()
    #endif

    init(costLimit: Int = 0) {
        self.costLimit = costLimit
        storage.totalCostLimit = costLimit
        #if DEBUG
        storage.delegate = trace
        #endif
    }

    func image(for key: String) -> CGImage? { entry(for: key)?.image }

    func insert(_ image: CGImage, for key: String) {
        insert(DisplayBitmap(image, pixels: 0, key: key))
    }

    fileprivate func entry(for key: String) -> DisplayBitmap? { storage.object(forKey: key as NSString) }

    fileprivate func insert(_ entry: DisplayBitmap) {
        #if DEBUG
        mutationLock.lock()
        defer { mutationLock.unlock() }
        trace?.insert(entry)
        #endif
        storage.setObject(entry, forKey: entry.key as NSString, cost: entry.cost)
    }

    func remove(_ key: String) {
        #if DEBUG
        mutationLock.lock()
        defer { mutationLock.unlock() }
        trace?.remove(key)
        #endif
        storage.removeObject(forKey: key as NSString)
    }

    func removeAll() {
        #if DEBUG
        mutationLock.lock()
        defer { mutationLock.unlock() }
        trace?.removeAll()
        #endif
        storage.removeAllObjects()
    }

    #if DEBUG
    func report(_ label: String) -> String {
        let stats = mutationLock.withLock { trace?.stats ?? .init() }
        return "\(label)Entries=\(stats.entries) \(label)Bytes=\(stats.bytes) \(label)LimitBytes=\(costLimit) \(label)Evictions=\(stats.evictions) \(label)Invalidations=\(stats.invalidations)"
    }
    #endif
}

private final class DisplayBitmap: Sendable {
    let sphere: SphereMetadata?
    let image: CGImage
    let pixels: Int
    let key: String
    let bytes: Int?
    var cost: Int { image.bytesPerRow * image.height }

    init(_ image: CGImage, pixels: Int, key: String, sphere: SphereMetadata? = nil, bytes: Int? = nil) {
        self.bytes = bytes
        self.sphere = sphere
        self.image = image
        self.pixels = pixels
        self.key = key
    }
}

/// Orthographic view of the front hemisphere. Runs once per grid rendition on the thumbnail queue.
enum GlobeThumbnail {
    static func project(_ image: CGImage) -> CGImage? {
        let side = image.height
        guard SphereMetadata.matchesCanvas(width: image.width, height: side),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let format = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let source = CGContext(data: nil, width: side * 2, height: side, bitsPerComponent: 8,
                                     bytesPerRow: side * 8, space: space, bitmapInfo: format),
              let output = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                     bytesPerRow: side * 4, space: space, bitmapInfo: format),
              let input = source.data?.assumingMemoryBound(to: UInt32.self),
              let pixels = output.data?.assumingMemoryBound(to: UInt32.self) else { return nil }
        source.draw(image, in: CGRect(x: 0, y: 0, width: side * 2, height: side))
        output.clear(CGRect(x: 0, y: 0, width: side, height: side))
        return withExtendedLifetime(source) {
            let radius = Double(side) / 2
            let units = Double(side) / .pi
            for row in 0..<side {
                guard !Task.isCancelled else { return nil }
                let y = (Double(row) + 0.5 - radius) / radius
                let halfWidth = radius * sqrt(1 - y * y)
                let start = Int(ceil(radius - halfWidth - 0.5))
                let sourceRow = Int(radius + asin(y) * units) * side * 2
                for column in start..<(side - start) {
                    let x = (Double(column) + 0.5 - radius) / halfWidth
                    let longitude = asin(max(-1, min(1, x)))
                    let index = sourceRow + Int(Double(side) + longitude * units)
                    pixels[row * side + column] = input[index]
                }
            }
            return output.makeImage()
        }
    }
}

/// Present only on 2:1 candidates. Many server previews have no embedded XMP.
struct SphereMetadata: Sendable {
    let fullCanvas: Bool
    let yaw: Double?
    let pitch: Double?

    static func matchesCanvas(width: Int, height: Int) -> Bool {
        height > 0 && abs(width - 2 * height) <= 2
    }

    init(_ data: Data) {
        let metadata = CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCopyMetadataAtIndex($0, 0, nil) }
        self.init { name in
            guard let metadata else { return nil }
            return CGImageMetadataCopyStringValueWithPath(metadata, nil, "GPano:\(name)" as CFString) as String?
        }
    }

    init(read: (String) -> String?) {
        func number(_ key: String) -> Double? {
            guard let text = read(key), let value = Double(text), value.isFinite else { return nil }
            return value
        }
        func complete(_ axis: String, _ offset: String) -> Bool {
            let full = "FullPano\(axis)Pixels", cropped = "CroppedAreaImage\(axis)Pixels"
            if read(offset) != nil, number(offset) != 0 { return false }
            if read(full) == nil, read(cropped) == nil { return true }
            guard let size = number(full), size > 0, size == number(cropped) else { return false }
            return true
        }
        let fullWidth = number("FullPanoWidthPixels"), fullHeight = number("FullPanoHeightPixels")
        let validSize = (fullWidth == nil && fullHeight == nil) ||
            (fullWidth != nil && fullHeight != nil && abs((fullWidth ?? 0) - (fullHeight ?? 0) * 2) <= 2)
        fullCanvas = validSize && (read("ProjectionType")?.lowercased() ?? "equirectangular") == "equirectangular"
            && complete("Width", "CroppedAreaLeftPixels") && complete("Height", "CroppedAreaTopPixels")
        yaw = number("InitialViewHeadingDegrees").map {
            ($0 - (number("PoseHeadingDegrees") ?? 180)).remainder(dividingBy: 360) * .pi / 180
        }
        pitch = number("InitialViewPitchDegrees").map { min(90, max(-90, $0)) * .pi / 180 }
    }
}

#if DEBUG
private struct DisplayCacheStats: Sendable {
    var entries = 0
    var bytes = 0
    var evictions = 0
    var invalidations = 0
}

/// Observe NSCache's evictions without retaining images or querying entries and changing their recency.
private final class ImageIOCacheTrace: NSObject, NSCacheDelegate, Sendable {
    private struct State: Sendable {
        var entries: [String: (id: ObjectIdentifier, cost: Int)] = [:]
        var stats = DisplayCacheStats()
    }

    private let state = Mutex(State())
    var stats: DisplayCacheStats { state.withLock { $0.stats } }

    func insert(_ bitmap: DisplayBitmap) {
        state.withLock {
            let previous = $0.entries.updateValue((ObjectIdentifier(bitmap), bitmap.cost), forKey: bitmap.key)
            $0.stats.entries = $0.entries.count
            $0.stats.bytes += bitmap.cost - (previous?.cost ?? 0)
        }
    }

    func remove(_ key: String) {
        state.withLock {
            guard let entry = $0.entries.removeValue(forKey: key) else { return }
            $0.stats.entries = $0.entries.count
            $0.stats.bytes -= entry.cost
            $0.stats.invalidations += 1
        }
    }

    func removeAll() {
        state.withLock {
            $0.stats.invalidations += $0.entries.count
            $0.stats.entries = 0
            $0.stats.bytes = 0
            $0.entries.removeAll()
        }
    }

    func cache(_ cache: NSCache<AnyObject, AnyObject>, willEvictObject object: Any) {
        guard let bitmap = object as? DisplayBitmap else { return }
        state.withLock {
            guard $0.entries[bitmap.key]?.id == ObjectIdentifier(bitmap) else { return }
            $0.entries.removeValue(forKey: bitmap.key)
            $0.stats.entries = $0.entries.count
            $0.stats.bytes -= bitmap.cost
            $0.stats.evictions += 1
        }
    }
}
#endif

/// Process-wide counters contain sizes and counts only. A bitmap held by two views counts twice here.
enum MimichHeldImageRole { case grid, albumCover, mapThumbnail }

enum DisplayImageMemoryTrace {
    enum Stage { case queue, transport, decode }

    struct Work: Sendable {
        var count = 0
        var nanoseconds: UInt64 = 0

        mutating func append(_ duration: UInt64) { count += 1; nanoseconds += duration }

        func report(since previous: Self) -> String {
            let count = count - previous.count
            let mean = count > 0 ? Double(nanoseconds - previous.nanoseconds) / Double(count) / 1e6 : 0
            return "n=\(count) meanMs=\(String(format: "%.2f", mean))"
        }
    }

    struct Snapshot: Sendable {
        var gridBytes = 0
        var coverBytes = 0
        var mapThumbnailBytes = 0
        var decodedBytes = 0
        var decodes = 0
        var largestEdge = 0
        var originalRequests = 0
        var queue = Work()
        var transport = Work()
        var decode = Work()
        var cancelledDemands = 0

        func workReport(since previous: Self) -> String {
            "queue[\(queue.report(since: previous.queue))] transport[\(transport.report(since: previous.transport))] imageIO[\(decode.report(since: previous.decode))] cancelledDemands=\(cancelledDemands - previous.cancelledDemands)"
        }
    }

    #if DEBUG
    static let isEnabled = ProcessInfo.processInfo.environment["MIMICH_TRACE_PERF"] == "1"
    private static let focusEnabled = isEnabled && ProcessInfo.processInfo.environment["MIMICH_TRACE_FOCUS"] == "1"
    private static let counters = Mutex(Snapshot())
    #else
    static let isEnabled = false
    #endif

    static func workStarted() -> UInt64? {
        #if DEBUG
        focusEnabled ? DispatchTime.now().uptimeNanoseconds : nil
        #else
        nil
        #endif
    }

    static func workFinished(_ stage: Stage, started: UInt64?) {
        #if DEBUG
        guard let started else { return }
        let elapsed = DispatchTime.now().uptimeNanoseconds - started
        counters.withLock {
            switch stage {
            case .queue: $0.queue.append(elapsed)
            case .transport: $0.transport.append(elapsed)
            case .decode: $0.decode.append(elapsed)
            }
        }
        #endif
    }

    static func demandCancelled() {
        #if DEBUG
        counters.withLock { $0.cancelledDemands += 1 }
        #endif
    }

    static func decoded(bytes: Int, edge: Int) {
        #if DEBUG
        guard isEnabled else { return }
        counters.withLock {
            $0.decodes += 1
            $0.decodedBytes += bytes
            $0.largestEdge = max($0.largestEdge, edge)
        }
        #endif
    }

    static func originalRequested() {
        #if DEBUG
        if isEnabled { counters.withLock { $0.originalRequests += 1 } }
        #endif
    }

    static func heldBytesChanged(_ delta: Int, owner: MimichHeldImageRole) {
        #if DEBUG
        guard isEnabled, delta != 0 else { return }
        counters.withLock {
            switch owner {
            case .grid: $0.gridBytes += delta
            case .albumCover: $0.coverBytes += delta
            case .mapThumbnail: $0.mapThumbnailBytes += delta
            }
        }
        #endif
    }

    static var snapshot: Snapshot {
        #if DEBUG
        counters.withLock { $0 }
        #else
        Snapshot()
        #endif
    }
}

#if canImport(Nuke)
private final class DisplayNukePipeline: Sendable {
    private let cache: Nuke.ImageCache
    private let pipeline: Nuke.ImagePipeline
    private static let bitmapKey: Nuke.ImageContainer.UserInfoKey = "mimichDisplayBitmap"
    #if DEBUG
    private let stats = Mutex(DisplayCacheStats())
    #endif

    init(cacheCost: Int) {
        cache = Nuke.ImageCache(costLimit: cacheCost, countLimit: 1200)
        var configuration = Nuke.ImagePipeline.Configuration()
        configuration.imageCache = nil // Mimich publishes only after checking its eviction revision.
        configuration.dataCache = nil // Compressed responses stay in the existing Immich transport cache.
        pipeline = Nuke.ImagePipeline(configuration: configuration)
    }

    func decode(key: String, pixels: Int, speculative: Bool, data: @escaping @Sendable () async throws -> Data) async -> CGImage? {
        var request = Nuke.ImageRequest(id: key, data: data, priority: speculative ? .low : .normal)
        var thumbnail = Nuke.ImageRequest.ThumbnailOptions(maxPixelSize: Float(pixels))
        thumbnail.shouldCacheImmediately = true
        request.thumbnail = thumbnail
        guard let image = try? await pipeline.image(for: request), !Task.isCancelled else { return nil }
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    func bitmap(key: String) -> DisplayBitmap? {
        cache[.init(key: key)]?.userInfo[Self.bitmapKey] as? DisplayBitmap
    }

    func store(_ bitmap: DisplayBitmap, key: String) {
        #if DEBUG
        let tracing = DisplayImageMemoryTrace.isEnabled
        let before = tracing ? cacheStats().entries : 0
        let replacing = tracing && self.bitmap(key: key) != nil ? 1 : 0
        #endif
        let image = NSImage(cgImage: bitmap.image, size: .zero)
        cache[.init(key: key)] = .init(image: image, userInfo: [Self.bitmapKey: bitmap])
        #if DEBUG
        if tracing {
            let inserted = self.bitmap(key: key) === bitmap ? 1 : 0
            updateStats(expectedEntries: before - replacing + inserted)
        }
        #endif
    }

    func remove(key: String) {
        #if DEBUG
        let before = DisplayImageMemoryTrace.isEnabled ? cacheStats().entries : 0
        #endif
        cache[.init(key: key)] = nil
        #if DEBUG
        if DisplayImageMemoryTrace.isEnabled { recordInvalidation(before: before) }
        #endif
    }

    func removeAll() {
        #if DEBUG
        let before = DisplayImageMemoryTrace.isEnabled ? cacheStats().entries : 0
        #endif
        cache.removeAll()
        #if DEBUG
        if DisplayImageMemoryTrace.isEnabled { recordInvalidation(before: before) }
        #endif
    }

    #if DEBUG
    func cacheStats() -> DisplayCacheStats {
        updateStats()
    }

    @discardableResult
    private func updateStats(expectedEntries: Int? = nil) -> DisplayCacheStats {
        stats.withLock {
            let count = cache.totalCount
            $0.evictions += max(0, (expectedEntries ?? $0.entries) - count)
            $0.entries = count
            $0.bytes = cache.totalCost
            return $0
        }
    }

    private func recordInvalidation(before: Int) {
        stats.withLock {
            let count = cache.totalCount
            $0.invalidations += max(0, before - count)
            $0.entries = count
            $0.bytes = cache.totalCost
        }
    }
    #endif
}
#endif

/// Bound downloads and decoding even over HTTP/2, where the connection limit isn't a request limit.
actor ThumbnailLoadSlots {
    private var available: Int
    private var waiters: [(UUID, CheckedContinuation<Bool, Never>)] = []
    private var demands: [String: Int] = [:]
    private var prefetchKey: String?
    private var prefetchWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    init(limit: Int) { precondition(limit > 0); available = limit }

    func demand(key: String, cached: @Sendable () -> CGImage?, load: @Sendable () async -> CGImage?) async -> CGImage? {
        demands[key, default: 0] += 1
        defer {
            if demands[key] == 1 { demands.removeValue(forKey: key) }
            else { demands[key, default: 1] -= 1 }
        }
        if key == prefetchKey { await waitForPrefetch(key: key) }
        guard !Task.isCancelled else { return nil }
        if let image = cached() { return image }
        guard await acquire() else { return nil }
        defer { release() }
        return await load()
    }

    func beginPrefetch(key: String) -> Bool {
        guard !Task.isCancelled, prefetchKey == nil, demands[key] == nil,
              waiters.isEmpty, available > 1 else { return false }
        available -= 1
        prefetchKey = key
        return true
    }

    func endPrefetch() {
        prefetchKey = nil
        release()
        for waiter in prefetchWaiters.values { waiter.resume() }
        prefetchWaiters.removeAll()
    }

    private func waitForPrefetch(key: String) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || prefetchKey != key { continuation.resume() }
                else { prefetchWaiters[id] = continuation }
            }
        } onCancel: {
            Task { await self.cancelPrefetchWait(id) }
        }
    }

    private func cancelPrefetchWait(_ id: UUID) {
        prefetchWaiters.removeValue(forKey: id)?.resume()
    }

    func acquire() async -> Bool {
        guard !Task.isCancelled else { return false }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if available > 0 {
                    available -= 1
                    continuation.resume(returning: true)
                } else {
                    waiters.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    func release() {
        if waiters.isEmpty { available += 1 }
        else { waiters.removeFirst().1.resume(returning: true) }
    }

    private func cancel(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.0 == id }) else { return }
        waiters.remove(at: index).1.resume(returning: false)
    }
}
