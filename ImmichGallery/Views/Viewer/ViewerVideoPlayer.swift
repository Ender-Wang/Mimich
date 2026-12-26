import AVKit
import SwiftUI

struct AssetVideoPlayer: View {
    let client: ImmichClient
    let assetID: String
    var showsControls = true
    var optionsVisible: Bool?
    var playing = true
    var isCurrent: @MainActor () -> Bool = { true }
    var onFinished: (@MainActor () -> Void)?
    var onProgress: (@MainActor () -> Void)?
    var onFailed: (@MainActor () -> Void)?
    @AppStorage("viewer.preferOriginalVideo") private var preferOriginal = false
    @State private var error: String?
    @State private var source: VideoSource?
    @State private var range: VideoDynamicRange = .unknown

    var body: some View {
        Group {
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").padding()
            } else {
                VideoPlayerView(client: client, assetID: assetID, showsControls: showsControls,
                                preferOriginal: showsControls && preferOriginal, playing: playing, isCurrent: isCurrent,
                                onFinished: onFinished, onProgress: onProgress, onInfo: { source = $0; range = $1 },
                                onFailed: { failure in
                    range = .unknown
                    source = nil
                    error = failure?.localizedDescription ?? (client.proxy == nil
                        ? String(localized: "Couldn’t play this video.")
                        : String(localized: "Couldn’t stream this video through the proxy."))
                    onFailed?()
                })
                .id(ObjectIdentifier(client))
            }
        }
        .onChange(of: preferOriginal) { error = nil }
        .modifier(ViewerVideoOptions(visible: optionsVisible, preferOriginal: $preferOriginal,
                                     source: source, range: range))
    }
}

/// macOS 15 draws AVPlayerView over SwiftUI overlays, so keep the menu in a strip there.
private struct ViewerVideoOptions: ViewModifier {
    let visible: Bool?
    @Binding var preferOriginal: Bool
    let source: VideoSource?
    let range: VideoDynamicRange
    @State private var display = VideoDisplayRange.unknown
    @AppStorage("viewer.videoLoop") private var loop = false
    @AppStorage("viewer.videoSpeed") private var speed = 1.0

    func body(content: Content) -> some View {
        if visible == nil {
            content
        } else if #available(macOS 26, *) {
            content.overlay(alignment: .topTrailing) { options.padding() }
        } else {
            content.safeAreaInset(edge: .top, spacing: 0) {
                HStack { Spacer(); options }.padding(.horizontal, 12).padding(.vertical, 4)
            }
        }
    }

    private var options: some View {
        Menu {
            Toggle("Prefer Original Video", isOn: $preferOriginal)
            Toggle("Loop Video", isOn: $loop)
            Picker("Playback Speed", selection: $speed) {
                ForEach([0.5, 0.75, 1, 1.25, 1.5, 2], id: \.self) { Text("\($0.formatted())×").tag($0) }
            }
            Divider()
            if source == .original { Text("Original Video") }
            else if preferOriginal && source == .server { Text("Server Playback (Fallback)") }
            else if source == .server { Text("Server Playback") }
            if let label = range.label { Text("Video Track · \(label)") }
            else { Text("Video range unknown") }
            switch display {
            case .edr: Text("Display · EDR")
            case .sdr: Text("Display · SDR")
            case .unknown: Text("Display range unknown")
            }
        } label: { Label("Video Options", systemImage: "slider.horizontal.3") }
        .menuStyle(.borderlessButton)
        .background(VideoDisplayReader { display = $0 })
        .fixedSize()
        .opacity(visible == true ? 1 : 0)
        .allowsHitTesting(visible == true)
    }
}

private struct VideoPlayerView: NSViewRepresentable {
    let client: ImmichClient
    let assetID: String
    let showsControls: Bool
    let preferOriginal: Bool
    let playing: Bool
    let isCurrent: @MainActor () -> Bool
    let onFinished: (@MainActor () -> Void)?
    let onProgress: (@MainActor () -> Void)?
    let onInfo: (VideoSource, VideoDynamicRange) -> Void
    let onFailed: (Error?) -> Void
    @AppStorage("viewer.videoLoop") private var loop = false
    @AppStorage("viewer.videoSpeed") private var speed = 1.0

    func makeCoordinator() -> VideoPlayback {
        VideoPlayback { [client, assetID] in VideoResource(client: client, assetID: assetID, source: $0) }
    }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = showsControls ? .floating : .none
        view.allowsPictureInPicturePlayback = showsControls
        view.showsFullScreenToggleButton = false
        view.videoGravity = .resizeAspect
        if #available(macOS 26, *) { view.preferredDisplayDynamicRange = .high }
        view.player = context.coordinator.player
        context.coordinator.onPlayerChanged = { [weak view] in view?.player = $0 }
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        let coordinator = context.coordinator
        coordinator.isCurrent = isCurrent
        coordinator.onFinished = onFinished
        coordinator.onProgress = onProgress
        coordinator.onFailed = onFailed
        coordinator.onInfo = onInfo
        coordinator.loop = loop && showsControls
        coordinator.update(preferOriginal: preferOriginal, playing: playing, speed: Float(speed))
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: VideoPlayback) {
        coordinator.stop()
        view.player = nil
    }
}

/// The menu's actual window, including when a presentation opens on a different screen.
private struct VideoDisplayReader: NSViewRepresentable {
    let report: (VideoDisplayRange) -> Void

    func makeNSView(context: Context) -> Reader { Reader() }
    func updateNSView(_ view: Reader, context: Context) { view.onDisplay = report }
    static func dismantleNSView(_ view: Reader, coordinator: ()) { view.onDisplay = nil }

    final class Reader: NSView {
        var onDisplay: ((VideoDisplayRange) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didChangeScreenNotification, object: nil)
            center.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
            if let window {
                center.addObserver(self, selector: #selector(updateDisplay(_:)), name: NSWindow.didChangeScreenNotification, object: window)
                center.addObserver(self, selector: #selector(updateDisplay(_:)), name: NSApplication.didChangeScreenParametersNotification, object: nil)
            }
            updateDisplay()
        }

        @objc private func updateDisplay(_ notification: Notification? = nil) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.onDisplay?(VideoDisplayRange(headroom: self.window?.screen?.maximumExtendedDynamicRangeColorComponentValue))
            }
        }
    }
}
