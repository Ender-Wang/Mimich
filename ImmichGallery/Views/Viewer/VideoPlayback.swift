import AVFoundation

/// AVFoundation retains the resource loader delegate weakly. Keep it with its one player item.
@MainActor
struct VideoResource {
    let asset: AVURLAsset
    let loader: VideoResourceLoader?

    init(client: ImmichClient, assetID: String, source: VideoSource, configuration: URLSessionConfiguration = .ephemeral) {
        if source == .original || client.proxy != nil {
            let loader = VideoResourceLoader(client: client, assetID: assetID, source: source, configuration: configuration)
            asset = AVURLAsset(url: loader.url, options: [
                AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)
            ])
            asset.resourceLoader.setDelegate(loader, queue: .main)
            self.loader = loader
        } else {
            // Keep the existing direct server player, including servers without range support.
            asset = AVURLAsset(url: client.videoURL(assetID), options: [
                "AVURLAssetHTTPHeaderFieldsKey": client.credential?.headers ?? [:]
            ])
            loader = nil
        }
    }
}

/// One coordinator per viewer. A failed original changes the source, never the saved preference.
@MainActor
final class VideoPlayback {
    private let makeResource: (VideoSource) -> VideoResource
    private var resource: VideoResource?
    private(set) var player = AVPlayer()
    private(set) var source: VideoSource?
    private var preferOriginal: Bool?
    private var playing = false
    private var speed: Float = 1
    private var desiredRate: Float = 0
    private var position = CMTime.zero
    private var restoringPosition = false
    private var progressToken: Any?
    private var tokens: [NSObjectProtocol] = []
    private var observations: [NSKeyValueObservation] = []
    private var trackObservations: [NSKeyValueObservation] = []
    private var trackTask: Task<Void, Never>?

    var loop = false
    var isCurrent: () -> Bool = { true }
    var onPlayerChanged: ((AVPlayer) -> Void)?
    var onInfo: ((VideoSource, VideoDynamicRange) -> Void)?
    var onFinished: (() -> Void)?
    var onProgress: (() -> Void)?
    var onFailed: ((Error?) -> Void)?

    init(makeResource: @escaping (VideoSource) -> VideoResource) {
        self.makeResource = makeResource
        player.isMuted = UserDefaults.standard.bool(forKey: "viewer.videoMuted")
        player.volume = UserDefaults.standard.object(forKey: "viewer.videoVolume") as? Float ?? 1
    }

    func update(preferOriginal: Bool, playing: Bool, speed: Float) {
        guard isCurrent() else {
            stop()
            self.preferOriginal = nil
            return
        }
        let changeRate = self.playing != playing || (self.speed != speed && desiredRate != 0)
        if changeRate { desiredRate = playing ? speed : 0 }
        self.playing = playing
        self.speed = speed
        if self.preferOriginal != preferOriginal {
            self.preferOriginal = preferOriginal
            let requested: VideoSource = preferOriginal ? .original : .server
            if requested != source {
                start(requested)
                return
            }
        }
        if changeRate, player.currentItem?.status == .readyToPlay { applyRate() }
    }

    private func applyRate() {
        if desiredRate == 0 { player.pause() }
        else { player.playImmediately(atRate: desiredRate) }
    }

    private func start(_ source: VideoSource) {
        if let item = player.currentItem, !restoringPosition {
            let time = item.currentTime()
            if time.isNumeric, time >= .zero, item.status != .failed || time > .zero { position = time }
        }
        stop()
        self.source = source
        if player.status == .failed {
            let replacement = AVPlayer()
            replacement.isMuted = player.isMuted
            replacement.volume = player.volume
            player = replacement
            onPlayerChanged?(replacement)
        }
        let resource = makeResource(source)
        self.resource = resource
        let item = AVPlayerItem(asset: resource.asset)
        if source == .original { item.preferredForwardBufferDuration = 5 }
        resource.loader?.onFailure = { [weak self, weak item] error in
            guard let self, let item, self.isActive(item) else { return }
            if error is CancellationError || (error as? URLError)?.code == .cancelled { self.stop() }
            else { self.failed(error) }
        }
        restoringPosition = position > .zero
        player.automaticallyWaitsToMinimizeStalling = resource.loader == nil
        player.replaceCurrentItem(with: item)
        observe(item)
    }

    private func isActive(_ item: AVPlayerItem) -> Bool { player.currentItem === item && isCurrent() }

    private func failed(_ error: Error?) {
        if source == .original {
            start(.server)
        } else {
            stop()
            onFailed?(error)
        }
    }

    private func observe(_ item: AVPlayerItem) {
        progressToken = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 600),
                                                       queue: .main) { [weak self, weak item] time in
            MainActor.assumeIsolated {
                guard let self, let item, self.isActive(item), !self.restoringPosition,
                      time.isNumeric, time != self.position else { return }
                self.position = time
                self.onProgress?()
            }
        }
        observations = [
            item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                let status = item.status
                Task { @MainActor [weak self, weak item] in
                    guard let self, let item, self.isActive(item), item.status == status else { return }
                    switch status {
                    case .failed: self.failed(item.error)
                    case .readyToPlay: self.ready(item)
                    default: if let source = self.source { self.onInfo?(source, .unknown) }
                    }
                }
            },
            player.observe(\.status, options: [.initial, .new]) { [weak self, weak item] player, _ in
                guard player.status == .failed else { return }
                Task { @MainActor [weak self, weak item] in
                    guard let self, let item, self.isActive(item) else { return }
                    self.failed(self.player.error)
                }
            },
            item.observe(\.tracks, options: [.new]) { [weak self] item, _ in
                Task { @MainActor [weak self, weak item] in
                    guard let self, let item, self.isActive(item), item.status == .readyToPlay else { return }
                    self.watchTracks(item)
                }
            },
            player.observe(\.volume, options: [.new]) { player, _ in UserDefaults.standard.set(player.volume, forKey: "viewer.videoVolume") },
            player.observe(\.isMuted, options: [.new]) { player, _ in UserDefaults.standard.set(player.isMuted, forKey: "viewer.videoMuted") }
        ]
        let center = NotificationCenter.default
        let reasonKey = AVPlayer.rateDidChangeReasonKey
        tokens = [
            center.addObserver(forName: AVPlayer.rateDidChangeNotification, object: player, queue: .main) { [weak self, weak item] note in
                // Preserve native pause/play, but not a stop caused by a decoding failure.
                guard note.userInfo?[reasonKey] as? String == AVPlayer.RateDidChangeReason.setRateCalled.rawValue else { return }
                MainActor.assumeIsolated {
                    guard let self, let item, self.isActive(item), item.status == .readyToPlay else { return }
                    self.desiredRate = self.player.rate
                }
            },
            center.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: item, queue: .main) { [weak self, weak item] _ in
                MainActor.assumeIsolated {
                    guard let self, let item, self.isActive(item), self.source == .original, self.desiredRate != 0 else { return }
                    self.failed(item.error)
                }
            },
            center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self, weak item] note in
                let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                MainActor.assumeIsolated {
                    guard let self, let item, self.isActive(item) else { return }
                    self.failed(error ?? item.error)
                }
            },
            center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self, weak item] _ in
                MainActor.assumeIsolated {
                    guard let self, let item, self.isActive(item) else { return }
                    if let onFinished = self.onFinished { onFinished() }
                    else if self.loop {
                        self.player.seek(to: .zero)
                        self.player.playImmediately(atRate: self.speed)
                    } else { self.desiredRate = 0 }
                }
            }
        ]
    }

    private func ready(_ item: AVPlayerItem) {
        // An unsupported video codec may leave a perfectly playable audio-only item.
        guard source != .original || item.tracks.contains(where: { $0.isEnabled && $0.assetTrack?.mediaType == .video }) else {
            failed(URLError(.cannotDecodeContentData))
            return
        }
        watchTracks(item)
        if restoringPosition {
            let target = item.duration.isNumeric ? min(position, item.duration) : position
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak item] _ in
                Task { @MainActor [weak self, weak item] in
                    guard let self, let item, self.isActive(item) else { return }
                    self.restoringPosition = false
                }
            }
        }
        applyRate()
    }

    private func watchTracks(_ item: AVPlayerItem) {
        trackObservations = item.tracks.map { track in
            track.observe(\.isEnabled, options: [.new]) { [weak self, weak item] _, _ in
                Task { @MainActor [weak self, weak item] in
                    guard let self, let item, self.isActive(item) else { return }
                    self.inspect(item)
                }
            }
        }
        inspect(item)
    }

    private func inspect(_ item: AVPlayerItem) {
        trackTask?.cancel()
        guard let source else { return }
        onInfo?(source, .unknown)
        let video = item.tracks.filter { $0.isEnabled && $0.assetTrack?.mediaType == .video }
        guard video.count == 1, let track = video[0].assetTrack else { return }
        trackTask = Task { [weak self, weak item] in
            let range = await VideoDynamicRange.read(track)
            guard !Task.isCancelled, let self, let item, self.isActive(item) else { return }
            self.onInfo?(source, range)
        }
    }

    func stop() {
        source = nil
        trackTask?.cancel()
        trackTask = nil
        trackObservations.removeAll()
        observations.removeAll()
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens.removeAll()
        if let progressToken { player.removeTimeObserver(progressToken) }
        progressToken = nil
        player.pause()
        player.currentItem?.cancelPendingSeeks()
        player.replaceCurrentItem(with: nil)
        resource?.loader?.stop()
        resource?.asset.cancelLoading()
        resource = nil
    }
}
