import AppKit
import Foundation
import SwiftUI
import Synchronization

/// Use the same pipeline and native display-link probe for both passes, without contacting Immich.
private final class ThumbnailFixture: URLProtocol, @unchecked Sendable {
    static let requests = Mutex(0)
    // A tiny valid PNG. The fixture controls response latency and exercises ImageIO without private media.
    static let pixels = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aBDsAAAAASUVORK5CYII=")!

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.withLock { $0 += 1 }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(30)) {
            let response = URLResponse(url: self.request.url!, mimeType: "image/png",
                                       expectedContentLength: Self.pixels.count, textEncodingName: nil)
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: Self.pixels)
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

private struct PerformanceFixture: View {
    @State private var images: [Int: CGImage] = [:]
    private let tiles = 12
    private let rendition = DisplayThumbnail(size: .thumbnail, pixelWidth: 220, pixelHeight: 220)

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack {
                    ForEach(0..<tiles, id: \.self) { tile in
                        Rectangle().fill(.quaternary).frame(height: 110).overlay {
                            if let image = images[tile] {
                                Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fit)
                            }
                        }
                    }
                }
            }
            .frame(width: 440, height: 400)
            .task {
                try? await Task.sleep(for: .milliseconds(300))
                guard let window = NSApp.windows.first(where: { $0.isVisible }) else { fatalError("Missing fixture window") }
                let configuration = URLSessionConfiguration.ephemeral
                configuration.protocolClasses = [ThumbnailFixture.self]
                configuration.urlCache = nil
                let session = URLSession(configuration: configuration)
                let url = URL(string: "https://example.invalid/api")!
                let client = ImmichClient(serverURL: url, apiURL: url, credential: nil, session: session)
                let pipeline = ImagePipeline(client: client)
                checkViewportBounds()

                for (label, expectMemory) in [("fixture-cold", false), ("fixture-warm", true)] {
                    images.removeAll()
                    proxy.scrollTo(0, anchor: .top)
                    try? await Task.sleep(for: .milliseconds(120))
                    let start = CACurrentMediaTime()
                    let requestsBefore = ThumbnailFixture.requests.withLock { $0 }
                    let run = MimmichPerformanceTrace.begin(.scroll, in: window)
                    precondition(run != nil, "Set MIMMICH_TRACE_PERF=1 for this Debug fixture")
                    withAnimation(.linear(duration: 0.36)) { proxy.scrollTo(tiles - 1, anchor: .bottom) }

                    var deliveries: [Double] = []
                    for tile in 0..<tiles {
                        let id = "fixture-\(tile)"
                        let requested = CACurrentMediaTime()
                        let work = MimmichPerformanceTrace.startThumbnail(in: window)
                        let cached = pipeline.cachedThumbnail(id, size: .thumbnail)
                        precondition((cached != nil) == expectMemory)
                        if let cached { images[tile] = cached }
                        else { images[tile] = await pipeline.gridThumbnail(id, size: .thumbnail) }
                        precondition(images[tile] != nil)
                        MimmichPerformanceTrace.thumbnailDelivered(work, fromMemory: cached != nil)
                        deliveries.append((CACurrentMediaTime() - requested) * 1_000)
                    }
                    let count = ThumbnailFixture.requests.withLock { $0 } - requestsBefore
                    precondition(count == (expectMemory ? 0 : tiles))
                    let wait = max(0, 0.55 - (CACurrentMediaTime() - start))
                    try? await Task.sleep(for: .seconds(wait))
                    let sorted = deliveries.sorted()
                    let median = sorted[sorted.count / 2]
                    print("\(label) fixtureRequests=\(count) medianDeliveryMs=\(String(format: "%.2f", median))")
                    MimmichPerformanceTrace.end(run, outcome: label)
                }
                await comparePrefetch(client: client, in: window, proxy: proxy)
                await checkOverlappingDemand(client: client)
                await checkLateCover(client: client, in: window)
                session.invalidateAndCancel()
                exit(0)
            }
        }
    }

    private func checkViewportBounds() {
        let count: (Int) -> Int? = { (0...1).contains($0) ? 30 : nil }
        let asset: (Int, Int) -> String? = { "\($0)-\($1)" }
        let wide = ViewportThumbnailPrefetch.candidates(section: 0, item: 0, backwards: false, columns: 30,
                                                       count: count, asset: asset)
        precondition(wide.count == 24 && wide.first == "0-1")
        let backwards = ViewportThumbnailPrefetch.candidates(section: 1, item: 1, backwards: true, columns: 2,
                                                            count: count, asset: asset)
        precondition(backwards == ["1-0", "0-29", "0-28", "0-27"])
        let unloaded = ViewportThumbnailPrefetch.candidates(section: 1, item: 29, backwards: false, columns: 2,
                                                           count: count, asset: asset)
        precondition(unloaded.isEmpty)
    }

    private func comparePrefetch(client: ImmichClient, in window: NSWindow, proxy: ScrollViewProxy) async {
        // Same cold pipeline, viewport positions, dwell, and display motion for each independent trial.
        for enabled in [false, true] {
            let pipeline = ImagePipeline(client: client)
            let prefetch = ViewportThumbnailPrefetch()
            images.removeAll()
            proxy.scrollTo(0, anchor: .top)
            try? await Task.sleep(for: .milliseconds(140))
            let before = ThumbnailFixture.requests.withLock { $0 }
            let run = MimmichPerformanceTrace.begin(.scroll, in: window)
            var memoryHits = 0
            var deliveries: [Double] = []
            for edge in stride(from: 1, to: tiles - 1, by: 2) {
                let start = CACurrentMediaTime()
                if enabled {
                    let ids = ViewportThumbnailPrefetch.candidates(section: 0, item: edge, backwards: false, columns: 2) {
                        $0 == 0 ? tiles : nil
                    } asset: { _, tile in "lookahead-\(tile)" }
                    prefetch.update(ids.map { .init(id: $0, rendition: rendition) }, pipeline: pipeline) {
                        MimmichPerformanceTrace.prefetchDelivered(in: window)
                    }
                }
                try? await Task.sleep(for: .milliseconds(160))
                withAnimation(.linear(duration: 0.09)) { proxy.scrollTo(edge + 2, anchor: .bottom) }
                for tile in (edge + 1)...(edge + 2) {
                    let id = "lookahead-\(tile)"
                    let began = CACurrentMediaTime()
                    let work = MimmichPerformanceTrace.startThumbnail(in: window)
                    if let image = pipeline.cachedDisplayThumbnail(id, rendition: rendition) {
                        images[tile] = image
                        memoryHits += 1
                        MimmichPerformanceTrace.thumbnailDelivered(work, fromMemory: true)
                    } else {
                        images[tile] = await pipeline.displayThumbnail(id, rendition: rendition)
                        precondition(images[tile] != nil)
                        MimmichPerformanceTrace.thumbnailDelivered(work, fromMemory: false)
                    }
                    deliveries.append((CACurrentMediaTime() - began) * 1_000)
                }
                try? await Task.sleep(for: .seconds(max(0, 0.29 - (CACurrentMediaTime() - start))))
            }
            prefetch.cancel()
            let label = enabled ? "prefetch-on" : "prefetch-off"
            let requests = ThumbnailFixture.requests.withLock { $0 } - before
            precondition(requests == tiles - 2, "Each requested tile should fetch once")
            precondition(enabled ? memoryHits >= 4 : memoryHits == 0)
            let p95 = deliveries.sorted()[deliveries.count - 1 - deliveries.count / 20]
            print("\(label) memoryHits=\(memoryHits)/\(deliveries.count) requests=\(requests) deliveryP95Ms=\(String(format: "%.2f", p95))")
            MimmichPerformanceTrace.end(run, outcome: label)
        }
    }

    private func checkOverlappingDemand(client: ImmichClient) async {
        let pipeline = ImagePipeline(client: client)
        let before = ThumbnailFixture.requests.withLock { $0 }
        let speculative = Task { await pipeline.prefetchDisplayThumbnail("overlap", rendition: rendition) }
        for _ in 0..<20 {
            if ThumbnailFixture.requests.withLock({ $0 }) > before { break }
            try? await Task.sleep(for: .milliseconds(1))
        }
        let wanted = await pipeline.displayThumbnail("overlap", rendition: rendition)
        let prefetched = await speculative.value
        precondition(prefetched && wanted != nil && ThumbnailFixture.requests.withLock({ $0 }) == before + 1)
    }

    private func checkLateCover(client: ImmichClient, in window: NSWindow) async {
        let pipeline = ImagePipeline(client: client)
        let run = MimmichPerformanceTrace.begin(.pagePush, in: window, destination: "albums")
        MimmichPerformanceTrace.destinationMounted(run)
        let cover = MimmichPerformanceTrace.startAlbumCover(in: run)
        MimmichPerformanceTrace.destinationLaidOut(run)
        MimmichPerformanceTrace.motionStarted(run)
        MimmichPerformanceTrace.end(run, outcome: "fixture-cover-after-settle")
        let delivered = await pipeline.thumbnail("cover", size: .preview)
        precondition(delivered != nil)
        MimmichPerformanceTrace.albumCoverFinished(cover, result: .pipeline)
    }
}

@main private struct MediaPerformanceChecks: App {
    var body: some Scene {
        WindowGroup("Mimmich Media Performance Fixture") { PerformanceFixture() }
    }
}
