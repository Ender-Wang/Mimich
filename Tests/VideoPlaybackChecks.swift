// Offline. AVFoundation plays a tiny silent movie through the production range loader and URLProtocol.
import AVFoundation
import Synchronization

private final class VideoFixture: URLProtocol, @unchecked Sendable {
    static let movie = Mutex(Data())
    static let requests = Mutex<[URLRequest]>([])
    static let cancelled = Mutex(false)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        Self.requests.withLock { $0.append(request) }
        let original = url.lastPathComponent == "original"
        precondition(original ? url.query == "edited=false" : url.path.hasSuffix("/video/playback") && url.query == nil)
        precondition(request.value(forHTTPHeaderField: "Accept-Encoding") == "identity")
        let bytes = request.value(forHTTPHeaderField: "Range")!
        precondition(bytes.hasPrefix("bytes="))
        let bounds = bytes.dropFirst(6).split(separator: "-").map { Int($0)! }
        let offset = bounds[0]
        precondition((1...ProxiedVideoRange.maximumLength).contains(bounds[1] - offset + 1))
        if url.path.contains("/hold/") { return }
        if url.path.contains("/denied/") || (original && url.path.contains("/forbidden/")) {
            send(status: 403, body: Data("Forbidden".utf8))
            return
        }
        let body = Self.movie.withLock { $0 }
        if original && url.path.contains("/no-range/") {
            send(status: 200, body: body)
            return
        }
        let last = min(bounds[1], body.count - 1)
        guard offset <= last else { return send(status: 416, body: Data()) }
        var data = body.subdata(in: offset..<(last + 1))
        if original && url.path.contains("/corrupt/") { data = Data(repeating: 0, count: data.count) }
        send(status: 206, body: data, headers: [
            "Content-Type": original && url.path.contains("/wrong-type/") ? "text/html" : "video/mp4",
            "Content-Range": "bytes \(offset)-\(last)/\(body.count)"
        ])
    }

    private func send(status: Int, body: Data, headers: [String: String] = [:]) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: body)
        client!.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        if request.url!.path.contains("/hold/") { Self.cancelled.withLock { $0 = true } }
    }
}

@main @MainActor
struct VideoPlaybackChecks {
    static func main() async throws {
        checkSignalling()
        let movie = try await makeMovie()
        VideoFixture.movie.withLock { $0 = movie }
        try await checkRange(movie)
        try await checkPlayback()
        for id in ["forbidden", "no-range", "wrong-type", "corrupt", "denied"] { try await checkFallback(id) }
        try await checkCancellation(retireSession: false)
        try await checkCancellation(retireSession: true)
        print("Video ranges, track metadata, seek, native pause, loop, fallback and teardown passed.")
    }

    static func checkSignalling() {
        func format(_ transfer: CFString? = nil, dolby: Bool = false) -> CMFormatDescription {
            var fields: [CFString: Any] = [:]
            fields[kCMFormatDescriptionExtension_TransferFunction] = transfer
            if dolby { fields[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] = ["dvvC": Data([1, 0, 0])] }
            var result: CMVideoFormatDescription?
            let status = CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_HEVC,
                width: 64, height: 64, extensions: fields as CFDictionary, formatDescriptionOut: &result)
            precondition(status == noErr)
            return result!
        }
        let sdr = format(kCMFormatDescriptionTransferFunction_ITU_R_709_2)
        let hlg = format(kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG)
        let pq = format(kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ)
        let dolby = format(kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG, dolby: true)
        precondition(VideoDynamicRange.classify([sdr], containsHDR: false) == .sdr)
        precondition(VideoDynamicRange.classify([hlg], containsHDR: false) == .hlg)
        precondition(VideoDynamicRange.classify([pq], containsHDR: true) == .pq)
        precondition(VideoDynamicRange.classify([dolby], containsHDR: true) == .dolbyVision)
        precondition(VideoDynamicRange.classify([format()], containsHDR: false) == .unknown)
        precondition(VideoDynamicRange.classify([], containsHDR: true) == .hdr)
        precondition(VideoDynamicRange.classify([sdr, hlg], containsHDR: true) == .unknown)
        precondition(VideoDisplayRange(headroom: nil) == .unknown)
        precondition(VideoDisplayRange(headroom: 1) == .sdr)
        precondition(VideoDisplayRange(headroom: 1.5) == .edr)
    }

    static func makeMovie() async throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
        ])
        var frame: CVPixelBuffer?
        precondition(CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &frame) == kCVReturnSuccess)
        let times = (0..<4).map { CMTime(value: Int64($0), timescale: 1) }
        if #available(macOS 26, *) {
            let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
            try writer.start()
            writer.startSession(atSourceTime: .zero)
            let pixelBuffer = CVReadOnlyPixelBuffer(unsafeBuffer: frame!)
            for time in times { try await receiver.append(pixelBuffer, with: time) }
            receiver.finish()
        } else {
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input)
            writer.add(input)
            precondition(writer.startWriting())
            writer.startSession(atSourceTime: .zero)
            for time in times {
                try await wait("encoder") { input.isReadyForMoreMediaData }
                precondition(adaptor.append(frame!, withPresentationTime: time))
            }
            input.markAsFinished()
        }
        await writer.finishWriting()
        precondition(writer.status == .completed)
        return try Data(contentsOf: url)
    }

    static func client(proxy: Bool) throws -> ImmichClient {
        let url = URL(string: "https://gallery.invalid/prefix")!
        let route = try proxy ? ServerProxy(transport: .socks5, host: "proxy.invalid", port: "1080", username: "", password: "") : nil
        return ImmichClient(serverURL: url, apiURL: url.appendingPathComponent("api"),
                            credential: proxy ? .apiKey("fixture") : .accessToken("fixture"), proxy: route)
    }

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [VideoFixture.self]
        return configuration
    }

    static func checkRange(_ movie: Data) async throws {
        for proxy in [false, true] {
            let client = try client(proxy: proxy)
            let session = client.dedicatedSession(configuration())
            defer { client.invalidateSession(session) }
            precondition(session.configuration.proxyConfigurations.count == (proxy ? 1 : 0))
            for source in [VideoSource.server, .original] {
                let part = try await client.videoRange("ok", source: source, offset: 7, length: 10, session: session)
                precondition(part.data == movie[7..<17] && part.totalLength == movie.count)
                let request = VideoFixture.requests.withLock { $0.last! }
                let path = source == .original ? "original" : "video/playback"
                precondition(request.url!.path == "/prefix/api/assets/ok/" + path)
                precondition(request.value(forHTTPHeaderField: proxy ? "x-api-key" : "Authorization") == (proxy ? "fixture" : "Bearer fixture"))
            }
        }
    }

    static func checkPlayback() async throws {
        let client = try client(proxy: true)
        var attempts: [VideoSource] = []
        let playback = VideoPlayback { source in
            attempts.append(source)
            return VideoResource(client: client, assetID: "ok", source: source, configuration: configuration())
        }
        defer { playback.stop() }
        var info: VideoDynamicRange = .unknown
        var finished = 0
        var current = true
        playback.isCurrent = { current }
        playback.onInfo = { _, range in info = range }
        playback.onFailed = { fatalError("Unexpected player failure: \(String(describing: $0))") }
        playback.update(preferOriginal: false, playing: true, speed: 1)
        try await wait("server playback") { playback.player.rate > 0 && info == .sdr }
        playback.player.pause()
        let track = playback.player.currentItem!.tracks.first { $0.assetTrack?.mediaType == .video }!
        track.isEnabled = false
        try await wait("no active track") { info == .unknown }
        track.isEnabled = true
        try await wait("active track restored") { info == .sdr }
        let target = CMTime(value: 1, timescale: 1)
        let sought = await playback.player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        precondition(sought)
        let server = playback.player.currentItem!
        playback.update(preferOriginal: true, playing: true, speed: 1)
        try await wait("paused original") { playback.player.currentItem?.status == .readyToPlay && playback.player.currentTime() == target }
        precondition(playback.player.rate == 0)
        let original = playback.player.currentItem!
        let center = NotificationCenter.default
        center.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: server)
        precondition(playback.player.currentItem === original)
        center.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: original)
        center.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: original)
        try await wait("paused fallback") { playback.source == .server && playback.player.currentTime() == target }
        precondition(playback.player.rate == 0)
        playback.update(preferOriginal: true, playing: true, speed: 1.5)
        precondition(playback.player.rate == 0 && attempts == [.server, .original, .server])
        playback.update(preferOriginal: true, playing: false, speed: 1.5)
        playback.update(preferOriginal: true, playing: true, speed: 1.5)
        try await wait("resume") { playback.player.rate == 1.5 }
        let fallback = playback.player.currentItem!
        playback.loop = true
        playback.onFinished = { finished += 1 }
        current = false
        center.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: fallback)
        precondition(finished == 0)
        current = true
        center.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: fallback)
        precondition(finished == 1)
        playback.onFinished = nil
        center.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: fallback)
        try await wait("loop") { playback.player.currentTime().seconds < 0.5 && playback.player.rate == 1.5 }
        // Turning the preference off after fallback keeps the working server item.
        playback.update(preferOriginal: false, playing: true, speed: 1.5)
        precondition(playback.player.currentItem === fallback)
        playback.update(preferOriginal: true, playing: true, speed: 1.5)
        try await wait("new preference") { playback.source == .original && playback.player.rate == 1.5 }
        center.post(name: AVPlayerItem.playbackStalledNotification, object: playback.player.currentItem!)
        try await wait("stall") { playback.source == .server && playback.player.rate == 1.5 }
        precondition(attempts == [.server, .original, .server, .original, .server])
        playback.stop()
        center.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: fallback)
        precondition(playback.player.currentItem == nil && playback.player.rate == 0)
    }

    static func checkFallback(_ id: String) async throws {
        let client = try client(proxy: true)
        var attempts: [VideoSource] = []
        var failures = 0
        let playback = VideoPlayback { source in
            attempts.append(source)
            return VideoResource(client: client, assetID: id, source: source, configuration: configuration())
        }
        defer { playback.stop() }
        playback.onFailed = { _ in failures += 1 }
        playback.update(preferOriginal: true, playing: true, speed: 1)
        try await wait(id) { failures > 0 || (playback.source == .server && playback.player.rate > 0) }
        playback.update(preferOriginal: true, playing: true, speed: 1)
        precondition(attempts == [.original, .server] && failures == (id == "denied" ? 1 : 0))
    }

    static func checkCancellation(retireSession: Bool) async throws {
        VideoFixture.cancelled.withLock { $0 = false }
        VideoFixture.requests.withLock { $0.removeAll() }
        let url = URL(string: "https://gallery.invalid")!
        let scope = ImmichSessionScope()
        let session = URLSession(configuration: configuration())
        scope.register(session)
        let client = ImmichClient(serverURL: url, apiURL: url, credential: .accessToken("fixture"), session: session, sessionScope: scope)
        let playback = VideoPlayback { source in
            precondition(source == .original, "A cancelled original must not fall back")
            return VideoResource(client: client, assetID: "hold", source: source, configuration: configuration())
        }
        playback.update(preferOriginal: true, playing: true, speed: 1)
        try await wait("pending range") { VideoFixture.requests.withLock { $0.last?.url?.path.hasSuffix("/hold/original") == true } }
        if retireSession { await scope.invalidateAndWait() } else { playback.stop() }
        try await wait("cancelled range") { VideoFixture.cancelled.withLock { $0 } && playback.player.currentItem == nil }
        precondition(VideoFixture.requests.withLock { $0.allSatisfy { $0.url!.lastPathComponent == "original" } })
    }

    static func wait(_ description: String, until condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(10)
        while !condition() {
            if ContinuousClock.now > end { fatalError("Timed out waiting for \(description)") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
