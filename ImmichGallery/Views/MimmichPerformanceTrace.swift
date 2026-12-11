import AppKit
import Darwin
import OSLog
import QuartzCore
import SwiftUI
import Synchronization

struct MemoryOwnershipReport {
    let timeline: String
    let media: String
    let models: String
}

enum AuditedBitmapOwner: String, CaseIterable, Sendable {
    case grid, placeholder, remoteThumbnail, viewerSDR, viewerHDR, inspectorLocator, viewerTransition, backdrop
}

/// Counts a view state's reference for as long as that state retains the bitmap, including offscreen.
@propertyWrapper struct AuditedBitmap: DynamicProperty {
    private let owner: AuditedBitmapOwner
    @State private var retained: AuditedBitmapValue?

    init(_ owner: AuditedBitmapOwner) { self.owner = owner }

    var wrappedValue: CGImage? {
        get { retained?.image }
        nonmutating set {
            if retained?.image === newValue { return }
            retained = newValue.map { AuditedBitmapValue($0, owner: owner) }
        }
    }
}

struct AuditedBitmapValue {
    let image: CGImage
    #if DEBUG
    private let reference: Reference?
    #endif

    init(_ image: CGImage, owner: AuditedBitmapOwner) {
        self.image = image
        #if DEBUG
        reference = DisplayImageMemoryTrace.isEnabled ? Reference(bytes: image.bytesPerRow * image.height, owner: owner) : nil
        #endif
    }

    #if DEBUG
    private static let bytesByOwner = Mutex([AuditedBitmapOwner: Int]())

    static func report() -> String {
        bytesByOwner.withLock { counts in
            AuditedBitmapOwner.allCases.map { "retainedBitmap.\($0.rawValue)Bytes=\(counts[$0, default: 0])" }
                .joined(separator: " ")
        }
    }

    private final class Reference {
        let owner: AuditedBitmapOwner
        let bytes: Int

        init(bytes: Int, owner: AuditedBitmapOwner) {
            self.owner = owner
            self.bytes = bytes
            AuditedBitmapValue.bytesByOwner.withLock { $0[owner, default: 0] += bytes }
        }

        deinit {
            AuditedBitmapValue.bytesByOwner.withLock { $0[owner, default: 0] -= bytes }
        }
    }
    #endif
}

extension EnvironmentValues {
    @Entry var mimmichPagePerformanceRun: UUID?
}

extension View {
    @ViewBuilder func traceMimmichHeldImage(_ image: CGImage?, as owner: MimmichHeldImageRole?) -> some View {
        #if DEBUG
        if DisplayImageMemoryTrace.isEnabled, let owner {
            modifier(MimmichHeldImageTrace(bytes: image.map { $0.bytesPerRow * $0.height } ?? 0, owner: owner))
        } else { self }
        #else
        self
        #endif
    }
}

#if DEBUG
private struct MimmichHeldImageTrace: ViewModifier {
    let bytes: Int
    let owner: MimmichHeldImageRole
    @State private var held = 0

    func body(content: Content) -> some View {
        content
            .onAppear { update(bytes) }
            .onChange(of: bytes) { _, bytes in update(bytes) }
            .onDisappear { update(0) }
    }

    private func update(_ bytes: Int) {
        DisplayImageMemoryTrace.heldBytesChanged(bytes - held, owner: owner)
        held = bytes
    }
}
#endif

/// A low-volume Debug probe, independent of the accessibility trace.
@MainActor enum MimmichPerformanceTrace {
    enum Activity: String { case scroll, pagePush }
    enum CoverResult: Equatable { case memory, pipeline, incomplete }
    enum PhotosWork { case visibility, geometry, imagePublish }

    #if DEBUG
    static let isEnabled = ProcessInfo.processInfo.environment["MIMMICH_TRACE_PERF"] == "1"
    static let focusEnabled = isEnabled && ProcessInfo.processInfo.environment["MIMMICH_TRACE_FOCUS"] == "1"
    static let usesMapPlaceholder = focusEnabled && ProcessInfo.processInfo.environment["MIMMICH_TRACE_MAP_PLACEHOLDER"] == "1"
    static let showsMapBaseOnly = focusEnabled && ProcessInfo.processInfo.environment["MIMMICH_TRACE_MAP_BASE_ONLY"] == "1"
    static let skipsPhotosImageFade = focusEnabled && ProcessInfo.processInfo.environment["MIMMICH_TRACE_PHOTOS_NO_FADE"] == "1"
    static let fixesPhotosChrome = focusEnabled && ProcessInfo.processInfo.environment["MIMMICH_TRACE_PHOTOS_FIXED_CHROME"] == "1"
    private static let logger = Logger(subsystem: "dev.igol.Mimmich", category: "Performance")
    private static var runs: [UUID: Run] = [:]
    private static var idleSamples: [Int: Task<Void, Never>] = [:]
    private static var mapTailSample: Task<Void, Never>?
    private static var lastMapTrace: (id: UUID, window: Int)?
    #else
    static let usesMapPlaceholder = false
    static let showsMapBaseOnly = false
    static let skipsPhotosImageFade = false
    static let fixesPhotosChrome = false
    #endif

    struct Work {
        fileprivate let started: CFTimeInterval
        fileprivate let runs: [UUID]
    }

    struct CoverWork {
        #if DEBUG
        fileprivate let started: CFTimeInterval
        fileprivate let batch: CoverBatch
        #endif
    }

    static func begin(_ activity: Activity, in window: NSWindow?, destination: String? = nil, source: String? = nil,
                      timelineReport: (() -> MemoryOwnershipReport?)? = nil) -> UUID? {
        #if DEBUG
        guard isEnabled, let window else { return nil }
        idleSamples.removeValue(forKey: window.windowNumber)?.cancel()
        let id = UUID()
        let run = Run(id: id, activity: activity, window: window, destination: destination, source: source,
                      timelineReport: timelineReport)
        runs[id] = run
        run.logOwnership("start")
        if run.tracesMap {
            mapTailSample?.cancel()
            lastMapTrace = (id, run.windowNumber)
            run.logMapMemory("transitionStart")
        }
        return id
        #else
        return nil
        #endif
    }

    static func destinationMounted(_ id: UUID?) {
        #if DEBUG
        if let id, let run = runs[id], run.mounted == nil { run.mounted = CACurrentMediaTime() }
        if let id, let run = runs[id], run.tracesMap { run.logMapMemory("destinationMounted") }
        #endif
    }

    static func destinationLaidOut(_ id: UUID?) {
        #if DEBUG
        if let id, let run = runs[id], run.layoutReady == nil { run.layoutReady = CACurrentMediaTime() }
        if let id, let run = runs[id], run.tracesMap { run.logMapMemory("destinationLayout") }
        #endif
    }

    static func motionStarted(_ id: UUID?) {
        #if DEBUG
        if let id, let run = runs[id], run.motionStart == nil { run.motionStart = CACurrentMediaTime() }
        #endif
    }

    static func end(_ id: UUID?, outcome: String = "settled") {
        #if DEBUG
        guard let id, let run = runs.removeValue(forKey: id) else { return }
        run.stop()
        let now = CACurrentMediaTime()
        let motion = run.motionStart.map { String(Int(($0 - run.start) * 1_000)) } ?? "-"
        let mount = run.mounted.map { String(Int(($0 - run.start) * 1_000)) } ?? "-"
        let layout = run.layoutReady.map { String(Int(($0 - run.start) * 1_000)) } ?? "-"
        let message = "\(run.activity.rawValue) trace=\(id) window=\(run.windowNumber) destination=\(run.destination ?? "-") outcome=\(outcome) durationMs=\(Int((now - run.start) * 1_000)) motionStartMs=\(motion) destinationMountMs=\(mount) destinationLayoutMs=\(layout) callbackGap[\(run.frames.report)] lateCallbacks=\(run.lateCallbacks) thumbnailRequests=\(run.thumbnailRequests) memoryDelivery[\(run.memory.report)] pipelineDelivery[\(run.pipeline.report)] prefetchDelivered=\(run.prefetched) sectionCommit[\(run.commits.report)] sectionItems=\(run.sectionItems)"
        logger.notice("\(message, privacy: .public)")
        run.logMemory()
        run.logPhotosFocus()
        run.logOwnership("end")
        if run.tracesMap {
            run.logMapMemory("transitionEnd", outcome: outcome)
            mapTailSample = Task { [id, source = run.source, destination = run.destination, window = run.windowNumber, start = run.start] in
                for delay in [0.25, 0.75, 2.0] {
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                    logMapMemory(id: id, source: source, destination: destination, window: window, phase: "afterTransition",
                                 elapsed: CACurrentMediaTime() - start)
                }
            }
        }
        run.covers.close(outcome: outcome)
        let window = run.windowNumber
        if !runs.values.contains(where: { $0.windowNumber == window }) {
            idleSamples[window] = Task { [report = run.timelineReport, source = run.source, destination = run.destination, activity = run.activity] in
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                idleSamples[window] = nil
                let footprint = physicalFootprint()
                let images = DisplayImageMemoryTrace.snapshot
                logger.notice("imageMemoryIdle trace=\(id, privacy: .public) footprintBytes=\(footprint.bytes) lifetimePeakBytes=\(footprint.lifetimePeak) gridHeldBytes=\(images.gridBytes) albumHeldBytes=\(images.coverBytes)")
                logOwnership(activity == .scroll ? "timelineMemory" : "routeMemory", id: id, window: window,
                             source: source, destination: destination, phase: "idle", report: report)
            }
        }
        #endif
    }

    static func memoryCheckpoint(_ phase: String, session: LibrarySession) {
        #if DEBUG
        guard isEnabled, let window = session.macWindow else { return }
        logOwnership("surfaceMemory", id: nil, window: window.windowNumber, source: nil,
                     destination: nil, phase: phase, report: session.timelineMemoryReport)
        #endif
    }

    static func mapCanvas(_ phase: String, in window: NSWindow?, markers: Int, clusters: Int, places: Int, renderer: String? = nil) {
        #if DEBUG
        guard focusEnabled, let window else { return }
        let transition = runs.values.first { $0.tracesMap && $0.windowNumber == window.windowNumber }
        let previous = lastMapTrace.flatMap { $0.window == window.windowNumber ? $0.id : nil }
        let trace = (transition?.id ?? previous)?.uuidString ?? "-"
        let message = "mapCanvas trace=\(trace) window=\(window.windowNumber) phase=\(phase) renderer=\(renderer ?? mapRenderer) markers=\(markers) clusters=\(clusters) places=\(places) \(physicalFootprint().breakdown) \(heapBreakdown())"
        logger.notice("\(message, privacy: .public)")
        #endif
    }

    static func mapNativeTeardown(host: AnyObject, renderer: AnyObject, pinHost: AnyObject, pinCount: Int) {
        #if DEBUG
        guard focusEnabled else { return }
        let trace = lastMapTrace?.id
        Task { @MainActor [weak host, weak renderer, weak pinHost] in
            for delay in [0.25, 1.25] {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                let message = "mapNativeTeardown trace=\(trace?.uuidString ?? "-") hostAlive=\(host != nil) rendererAlive=\(renderer != nil) pinHostAlive=\(pinHost != nil) pinCount=\(pinCount) \(physicalFootprint().breakdown) \(heapBreakdown())"
                logger.notice("\(message, privacy: .public)")
            }
        }
        #endif
    }

    static func startPhotosWork(in window: NSWindow?) -> Work? {
        #if DEBUG
        guard focusEnabled, let window else { return nil }
        let matching = runs.compactMap { id, run in run.tracesPhotos && run.windowNumber == window.windowNumber ? id : nil }
        guard !matching.isEmpty else { return nil }
        return Work(started: CACurrentMediaTime(), runs: matching)
        #else
        return nil
        #endif
    }

    static func photosWorkFinished(_ work: Work?, _ phase: PhotosWork, items: Int = 0) {
        #if DEBUG
        guard let work else { return }
        let elapsed = (CACurrentMediaTime() - work.started) * 1_000
        for id in work.runs { runs[id]?.recordPhotos(phase, elapsed: elapsed, items: items) }
        #endif
    }

    static func prefetchDelivered(in window: NSWindow?) {
        #if DEBUG
        guard isEnabled, let window else { return }
        for run in runs.values where run.windowNumber == window.windowNumber { run.prefetched += 1 }
        #endif
    }

    static func startAlbumCover(in id: UUID?) -> CoverWork? {
        #if DEBUG
        guard let id, let batch = runs[id]?.covers else { return nil }
        batch.requested += 1
        batch.pending += 1
        return CoverWork(started: CACurrentMediaTime(), batch: batch)
        #else
        return nil
        #endif
    }

    static func albumCoverFinished(_ work: CoverWork?, result: CoverResult) {
        #if DEBUG
        if let work { work.batch.finish(started: work.started, result: result) }
        #endif
    }

    /// Take a timestamp only for work belonging to a currently measured window.
    static func startWork(in window: NSWindow?) -> Work? {
        #if DEBUG
        guard isEnabled, let window else { return nil }
        let matching = runs.compactMap { id, run in run.windowNumber == window.windowNumber ? id : nil }
        guard !matching.isEmpty else { return nil }
        return Work(started: CACurrentMediaTime(), runs: matching)
        #else
        return nil
        #endif
    }

    static func startThumbnail(in window: NSWindow?) -> Work? {
        #if DEBUG
        let work = startWork(in: window)
        if let work { for id in work.runs { runs[id]?.thumbnailRequests += 1 } }
        return work
        #else
        return nil
        #endif
    }

    static func thumbnailDelivered(_ work: Work?, fromMemory: Bool) {
        #if DEBUG
        guard let work else { return }
        let elapsed = (CACurrentMediaTime() - work.started) * 1_000
        for id in work.runs {
            if fromMemory { runs[id]?.memory.add(elapsed) }
            else { runs[id]?.pipeline.add(elapsed) }
        }
        #endif
    }

    static func sectionCommitted(_ work: Work?, items: Int) {
        #if DEBUG
        guard let work else { return }
        let elapsed = (CACurrentMediaTime() - work.started) * 1_000
        for id in work.runs {
            runs[id]?.commits.add(elapsed)
            runs[id]?.sectionItems += items
        }
        #endif
    }

    #if DEBUG
    private static func logOwnership(_ event: String, id: UUID?, window: Int, source: String?, destination: String?,
                                     phase: String, report: (() -> MemoryOwnershipReport?)?) {
        guard let details = report?() else { return }
        let context = "trace=\((id ?? UUID()).uuidString) window=\(window) source=\(source ?? "-") destination=\(destination ?? "-") phase=\(phase)"
        let message = "\(event) \(context) \(physicalFootprint().breakdown) \(heapBreakdown()) \(details.timeline)"
        logger.notice("\(message, privacy: .public)")
        logger.notice("mediaOwners \(context, privacy: .public) \(details.media, privacy: .public) \(AuditedBitmapValue.report(), privacy: .public)")
        logger.notice("modelOwners \(context, privacy: .public) \(details.models, privacy: .public)")
    }

    private static var mapRenderer: String {
        if usesMapPlaceholder { return "placeholder" }
        return showsMapBaseOnly ? "maplibre-base" : "maplibre"
    }

    private struct Footprint {
        var bytes: UInt64 = 0
        var lifetimePeak: UInt64 = 0
        var resident: UInt64 = 0
        var internalBytes: UInt64 = 0
        var external: UInt64 = 0
        var compressed: UInt64 = 0
        var graphics: Int64 = 0
        var media: Int64 = 0

        var breakdown: String {
            "footprintBytes=\(bytes) lifetimePeakBytes=\(lifetimePeak) residentBytes=\(resident) internalBytes=\(internalBytes) externalBytes=\(external) compressedBytes=\(compressed) graphicsLedgerBytes=\(graphics) mediaLedgerBytes=\(media)"
        }
    }

    private static func physicalFootprint() -> Footprint {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return Footprint() }
        return Footprint(bytes: info.phys_footprint, lifetimePeak: UInt64(clamping: info.ledger_phys_footprint_peak),
                         resident: info.resident_size, internalBytes: info.internal, external: info.external,
                         compressed: info.compressed, graphics: info.ledger_tag_graphics_footprint,
                         media: info.ledger_tag_media_footprint)
    }

    private static func logMapMemory(id: UUID, source: String?, destination: String?, window: Int, phase: String,
                                     elapsed: CFTimeInterval, outcome: String = "-") {
        let heap = ["transitionStart", "transitionEnd", "afterTransition"].contains(phase) ? " \(heapBreakdown())" : ""
        let message = "mapVM trace=\(id) window=\(window) source=\(source ?? "-") destination=\(destination ?? "-") phase=\(phase) elapsedMs=\(Int(elapsed * 1000)) outcome=\(outcome) renderer=\(mapRenderer) \(physicalFootprint().breakdown)\(heap)"
        logger.notice("\(message, privacy: .public)")
    }

    private static func heapBreakdown() -> String {
        var heap = malloc_statistics_t()
        malloc_zone_statistics(nil, &heap)
        let images = DisplayImageMemoryTrace.snapshot
        return "heapLiveBytes=\(heap.size_in_use) heapAllocatedBytes=\(heap.size_allocated) gridHeldBytes=\(images.gridBytes) albumHeldBytes=\(images.coverBytes) mapThumbnailHeldBytes=\(images.mapThumbnailBytes)"
    }

    @MainActor fileprivate final class CoverBatch {
        let id: UUID
        let start = CACurrentMediaTime()
        var requested = 0
        var pending = 0
        private var memory = Timing()
        private var pipeline = Timing()
        private var incomplete = 0
        private var firstReady: CFTimeInterval?
        private var lastReady: CFTimeInterval?
        private var outcome: String?

        init(id: UUID) { self.id = id }

        func finish(started: CFTimeInterval, result: CoverResult) {
            let now = CACurrentMediaTime()
            let elapsed = (now - started) * 1_000
            switch result {
            case .memory: memory.add(elapsed)
            case .pipeline: pipeline.add(elapsed)
            case .incomplete: incomplete += 1
            }
            if result != .incomplete {
                firstReady = firstReady ?? now
                lastReady = now
            }
            pending -= 1
            reportIfReady()
        }

        func close(outcome: String) {
            self.outcome = outcome
            reportIfReady()
        }

        private func reportIfReady() {
            guard let outcome, requested > 0, pending == 0 else { return }
            let first = firstReady.map { String(Int(($0 - start) * 1_000)) } ?? "-"
            let last = lastReady.map { String(Int(($0 - start) * 1_000)) } ?? "-"
            let message = "albumCovers trace=\(id) outcome=\(outcome) requested=\(requested) incomplete=\(incomplete) firstReadyMs=\(first) lastReadyMs=\(last) memoryDelivery[\(memory.report)] pipelineDelivery[\(pipeline.report)]"
            logger.notice("\(message, privacy: .public)")
        }
    }

    private struct Timing {
        // Use fixed-width buckets so sampling never allocates per callback.
        private var buckets = [Int](repeating: 0, count: 256)
        private var count = 0
        private var maxMs = 0.0

        mutating func add(_ milliseconds: Double) {
            buckets[Int(min(milliseconds.rounded(), Double(buckets.count - 1)))] += 1
            count += 1
            maxMs = max(maxMs, milliseconds)
        }

        var report: String {
            guard count > 0 else { return "n=0" }
            let rank = count - count / 20
            var total = 0
            for (ms, frequency) in buckets.enumerated() {
                total += frequency
                if total >= rank {
                    let percentile = ms == buckets.count - 1 ? "\(ms)+" : String(ms)
                    return "n=\(count) p95Ms=\(percentile) maxMs=\(String(format: "%.2f", maxMs))"
                }
            }
            return "n=\(count)"
        }
    }

    private struct PhotosInterval {
        var visibility = 0
        var geometry = 0
        var imagePublishes = 0
        var callbackMs = 0.0
        var visibleItems = 0

        mutating func record(_ work: PhotosWork, elapsed: Double, items: Int) {
            switch work {
            case .visibility: visibility += 1
            case .geometry: geometry += 1
            case .imagePublish: imagePublishes += 1
            }
            callbackMs += elapsed
            visibleItems = max(visibleItems, items)
        }

        var report: String {
            "visibility=\(visibility) geometry=\(geometry) imagePublishes=\(imagePublishes) callbackMs=\(String(format: "%.2f", callbackMs)) maxVisibleItems=\(visibleItems)"
        }
    }

    @MainActor
    private final class Run: NSObject {
        let id: UUID
        let activity: Activity
        let windowNumber: Int
        let destination: String?
        let source: String?
        let timelineReport: (() -> MemoryOwnershipReport?)?
        let covers: CoverBatch
        let start = CACurrentMediaTime()
        var mounted: CFTimeInterval?
        var layoutReady: CFTimeInterval?
        var motionStart: CFTimeInterval?
        var link: CADisplayLink?
        var frames = Timing()
        var memory = Timing()
        var pipeline = Timing()
        var commits = Timing()
        var lateCallbacks = 0
        var thumbnailRequests = 0
        var prefetched = 0
        var sectionItems = 0
        private var previous: CFTimeInterval?
        private let footprintStart = physicalFootprint()
        private let imageStart = DisplayImageMemoryTrace.snapshot
        private var peakFootprint: UInt64 = 0
        private var peakGridBytes = 0
        private var peakCoverBytes = 0
        private var lastMemorySample: CFTimeInterval = 0
        private var mapStepCount = 0
        private var lastMapStep: UInt64 = 0
        private var photosTotal = PhotosInterval()
        private var photosInterval = PhotosInterval()
        private var worstPhotosInterval = PhotosInterval()
        private var worstPhotosGapMs = 0.0

        var tracesMap: Bool { focusEnabled && activity == .pagePush && (source == "map" || destination == "map") }
        var tracesPhotos: Bool { focusEnabled && activity == .scroll && source == "photos" }

        init(id: UUID, activity: Activity, window: NSWindow, destination: String?, source: String?,
             timelineReport: (() -> MemoryOwnershipReport?)?) {
            self.id = id
            self.activity = activity
            self.destination = destination
            self.source = source
            self.timelineReport = timelineReport
            covers = CoverBatch(id: id)
            windowNumber = window.windowNumber
            super.init()
            let link = window.displayLink(target: self, selector: #selector(tick))
            self.link = link
            link.add(to: .main, forMode: .common)
            NotificationCenter.default.addObserver(self, selector: #selector(windowClosed), name: NSWindow.willCloseNotification, object: window)
        }

        func stop() {
            link?.invalidate()
            link = nil
            NotificationCenter.default.removeObserver(self)
        }

        func logMemory() {
            let footprint = physicalFootprint()
            let images = DisplayImageMemoryTrace.snapshot
            let peak = max(footprintStart.bytes, peakFootprint, footprint.bytes)
            let grid = max(imageStart.gridBytes, peakGridBytes, images.gridBytes)
            let covers = max(imageStart.coverBytes, peakCoverBytes, images.coverBytes)
            let backend = ImagePipeline.DisplayBackend.selected.rawValue
            let message = "imageMemory trace=\(id) activity=\(activity.rawValue) destination=\(destination ?? "-") backend=\(backend) footprintStartBytes=\(footprintStart.bytes) footprintPeakBytes=\(peak) footprintEndBytes=\(footprint.bytes) lifetimePeakStartBytes=\(footprintStart.lifetimePeak) lifetimePeakEndBytes=\(footprint.lifetimePeak) gridHeldPeakBytes=\(grid) albumHeldPeakBytes=\(covers) displayDecodes=\(images.decodes - imageStart.decodes) displayDecodedBytes=\(images.decodedBytes - imageStart.decodedBytes) largestDisplayEdgeSinceLaunch=\(images.largestEdge) stillOriginalRequests=\(images.originalRequests - imageStart.originalRequests)"
            logger.notice("\(message, privacy: .public)")
        }

        func logOwnership(_ phase: String) {
            MimmichPerformanceTrace.logOwnership(activity == .scroll ? "timelineMemory" : "routeMemory", id: id,
                                                 window: windowNumber, source: source, destination: destination,
                                                 phase: phase, report: timelineReport)
        }

        func logMapMemory(_ phase: String, outcome: String = "-") {
            MimmichPerformanceTrace.logMapMemory(id: id, source: source, destination: destination, window: windowNumber,
                                                phase: phase, elapsed: CACurrentMediaTime() - start, outcome: outcome)
        }

        func recordPhotos(_ phase: PhotosWork, elapsed: Double, items: Int) {
            photosTotal.record(phase, elapsed: elapsed, items: items)
            photosInterval.record(phase, elapsed: elapsed, items: items)
        }

        func logPhotosFocus() {
            guard tracesPhotos else { return }
            let pipeline = DisplayImageMemoryTrace.snapshot.workReport(since: imageStart)
            let message = "photosScrollFocus trace=\(id) window=\(windowNumber) imageFade=\(!skipsPhotosImageFade) fixedChrome=\(fixesPhotosChrome) total[\(photosTotal.report)] worstGapMs=\(String(format: "%.2f", worstPhotosGapMs)) worstGapWork[\(worstPhotosInterval.report)] displayPipeline[\(pipeline)]"
            logger.notice("\(message, privacy: .public)")
        }

        @objc private func windowClosed(_ notification: Notification) {
            MimmichPerformanceTrace.end(id, outcome: "windowClosed")
        }

        @objc private func tick(_ link: CADisplayLink) {
            let now = CACurrentMediaTime()
            defer { previous = now }
            guard let previous else { photosInterval = PhotosInterval(); return }
            let gap = now - previous
            frames.add(gap * 1_000)
            let expected = link.targetTimestamp - link.timestamp
            if expected > 0, gap > expected * 1.5 { lateCallbacks += 1 }
            if tracesPhotos {
                if gap * 1_000 > worstPhotosGapMs {
                    worstPhotosGapMs = gap * 1_000
                    worstPhotosInterval = photosInterval
                }
                photosInterval = PhotosInterval()
            }
            if now - lastMemorySample >= 0.12 {
                lastMemorySample = now
                let footprint = physicalFootprint().bytes
                peakFootprint = max(peakFootprint, footprint)
                let images = DisplayImageMemoryTrace.snapshot
                peakGridBytes = max(peakGridBytes, images.gridBytes)
                peakCoverBytes = max(peakCoverBytes, images.coverBytes)
                if tracesMap, mapStepCount < 3, footprint > max(footprintStart.bytes, lastMapStep) + (64 << 20) {
                    lastMapStep = footprint
                    mapStepCount += 1
                    logMapMemory("footprintStep")
                }
            }
        }
    }
    #endif
}
