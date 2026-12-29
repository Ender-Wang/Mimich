import AppKit
import SwiftUI

extension EnvironmentValues {
    @Entry var viewerContext: ViewerState? = nil
}

// NSHostingView windows do not publish scene focus to the app's Window scene.
@MainActor @Observable
final class ViewerCommandContext {
    static let shared = ViewerCommandContext()
    var presentation: ViewerState?
}

@MainActor
private func copyViewerImage(_ press: KeyPress, state: ViewerState?) -> KeyPress.Result {
    guard press.modifiers == .command, press.characters == "c",
          !(NSApp.keyWindow?.firstResponder is NSText),
          !(NSApp.keyWindow?.firstResponder is NSTextField),
          let state, let id = state.currentID, state.model.item(id)?.isVideo == false else { return .ignored }
    state.copy()
    return .handled
}

extension FocusedValues {
    @Entry var viewerState: ViewerState?
}

struct ViewerIntegration: ViewModifier {
    @Environment(LibrarySession.self) private var session
    let model: AssetGridModel
    let active: Bool
    @State private var state: ViewerState?

    func body(content: Content) -> some View {
        content
            .environment(\.viewerContext, state)
            .focusedSceneValue(\.viewerState, active ? state : nil)
            .toolbar(id: mimichWindowToolbarID) {
                if active, let state {
                    ToolbarItem(id: "slideshow", showsByDefault: false) { // View > Start Slideshow
                        Button { state.present(slideshow: true) } label: { Label("Slideshow", systemImage: "play.rectangle") }
                            .disabled(model.totalCount == 0 || state.preparing)
                    }
                    if model.viewerID != nil {
                        ToolbarItem(id: "fullScreen", showsByDefault: false) {
                            Button { state.present(slideshow: false) } label: { Label("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") }
                        }
                    }
                }
            }
            .onKeyPress(keys: ["c"]) { copyViewerImage($0, state: state) }
            .onAppear {
                if state == nil { state = ViewerState(model: model, session: session) }
            }
            .onChange(of: model.viewerID) { state?.rotation = 0; state?.elapsed = 0 }
            .onDisappear { state?.close() }
    }
}

struct ViewerCommands: Commands {
    @FocusedValue(\.viewerState) private var focusedState
    @State private var context = ViewerCommandContext.shared
    private var state: ViewerState? { context.presentation ?? focusedState }
    private var canRotate: Bool {
        guard let state, let id = state.model.viewerID else { return false }
        return state.model.item(id)?.isVideo == false
    }

    var body: some Commands {
        CommandGroup(after: .pasteboard) {
            Button("Copy Image") { state?.copy() }
                .disabled(state?.currentID == nil || state?.model.item(state?.currentID ?? "")?.isVideo == true)
            Button("Copy Original Image") { state?.copy(original: true) }
                .disabled(state?.currentID == nil || state?.model.item(state?.currentID ?? "")?.isVideo == true)
            Button("Copy as File") { state?.copy(asFile: true) }.disabled(state?.currentID == nil)
        }
        CommandGroup(after: .toolbar) {
            Button("Start Slideshow") { state?.present(slideshow: true) }.disabled(state == nil || state?.model.totalCount == 0)
            Button("Open Full-Screen Viewer") { state?.present(slideshow: false) }.disabled(state?.currentID == nil)
            Button("Rotate View Temporarily Left") { state?.rotation -= 90 }.disabled(!canRotate)
            Button("Rotate View Temporarily Right") { state?.rotation += 90 }.disabled(!canRotate)
            Button("Show in All Photos") { state?.showInLibrary() }.disabled(state?.currentID == nil || state?.model.source == .locked)
        }
    }
}

struct ViewerContextMenu: View {
    @Environment(LibrarySession.self) private var session
    let model: AssetGridModel
    let asset: AssetItem
    var body: some View {
        Button("Show in All Photos", systemImage: "photo.on.rectangle.angled") {
            if !model.selection.contains(asset.id) { model.selection = [asset.id] }
            ViewerState.showInLibrary(id: asset.id, model: model, session: session)
        }
    }
}

struct ViewerRendition: Equatable, Sendable {
    let id: String
    let quality: MediaQuality
    let width: Int
    let height: Int
    let bytes: Int?

    var description: String {
        var parts = [quality.label]
        if width > 0, height > 0 { parts.append("\(width) × \(height) px") }
        if let bytes { parts.append(Int64(bytes).formatted(.byteCount(style: .file))) }
        return parts.joined(separator: " · ")
    }
}

struct ViewerRenditionKey: PreferenceKey {
    static let defaultValue: ViewerRendition? = nil
    static func reduce(value: inout ViewerRendition?, nextValue: () -> ViewerRendition?) {
        if let next = nextValue() { value = next }
    }
}

struct ViewerQualityLabel: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let id: String
    @Binding var rendition: ViewerRendition?
    var videoOptionsEdge: Edge? = nil

    var body: some View {
        let current = rendition?.id == id ? rendition : nil
        HStack(spacing: MimichChromeMetrics.toolbarButtonSpacing) {
            if let current {
                if let videoOptionsEdge, current.quality == .playback || current.quality == .original {
                    ViewerVideoOptions(arrowEdge: videoOptionsEdge)
                        .transition(.opacity)
                }
                ViewThatFits(in: .horizontal) {
                    Text(current.quality.label).fixedSize()
                    Text(current.quality.label.prefix(1)).fixedSize()
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .help(current.description)
                .accessibilityLabel(current.description)
                .id(current.quality)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: current?.quality)
    }
}

struct ViewerPresentation: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rendition: ViewerRendition?
    @Bindable var state: ViewerState
    @State private var live = false
    @State private var sphereID: String?
    @State private var zoomRequest: PhotoZoomRequest?

    private func zoom(_ value: PhotoZoomRequest.Zoom) {
        zoomRequest = PhotoZoomRequest(zoom: value, generation: (zoomRequest?.generation ?? 0) + 1)
    }
    @State private var lastInteraction = Date()
    @State private var overControls = false
    @State private var videoOptionsPresented = false

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            if let id = state.model.viewerID, let item = state.model.item(id) {
                AssetViewer(model: state.model, item: item, playLive: $live, sphereID: $sphereID, onDelete: { _ in },
                            zoomRequest: zoomRequest, onZoom: zoom, isPresentation: true)
                    .id(id)
                    .transition(state.fade ? .opacity : .identity)
            }
            if state.controlsVisible || state.model.infoAnchor == .fullScreen || state.model.infoSwipeProgress > 0 {
                HStack(spacing: 8) {
                    Button { state.close() } label: { MimichToolbarIcon(title: "Exit Full Screen", symbol: "arrow.down.right.and.arrow.up.left") }
                    Button { state.step(-1) } label: { MimichToolbarIcon(title: "Previous", symbol: "chevron.left") }
                    if state.slideshow {
                        Button { state.paused.toggle() } label: {
                            MimichToolbarIcon(title: state.paused ? "Play" : "Pause", symbol: state.paused ? "play.fill" : "pause.fill")
                        }
                    }
                    Button { state.step(1) } label: { MimichToolbarIcon(title: "Next", symbol: "chevron.right") }
                    if let id = state.model.viewerID {
                        ViewerQualityLabel(id: id, rendition: $rendition,
                                           videoOptionsEdge: state.model.item(id)?.isVideo == true ? .bottom : nil)
                    }
                    AssetInfoButton(model: state.model, anchor: .fullScreen, step: state.step)
                    if state.model.source != .locked {
                        Button { state.showInLibrary() } label: { MimichToolbarIcon(title: "Show in All Photos", symbol: "square.grid.2x2") }
                    }
                    Button { state.settingsPresented.toggle() } label: { MimichToolbarIcon(title: "Slideshow Settings", symbol: "gearshape") }
                        .popover(isPresented: $state.settingsPresented) { ViewerSlideshowSettings(state: state) }
                }
                .buttonStyle(MimichControlStyle())
                .padding(16)
                .adaptiveGlass(in: .capsule)
                .padding(24)
                .onHover { overControls = $0 }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: state.controlsVisible)
        .environment(\.colorScheme, .dark)
        .animation(state.fade && !reduceMotion ? .easeInOut(duration: 0.35) : nil, value: state.model.viewerID)
        .focusedSceneValue(\.viewerState, state)
        .focusedSceneValue(\.photoZoom, state.currentID.flatMap(state.model.item)?.isVideo == false ? PhotoZoomAction(zoom: zoom) : nil)
        .onChange(of: state.model.viewerID) { sphereID = nil }
        .onPreferenceChange(ViewerRenditionKey.self) { rendition = $0 }
        .onPreferenceChange(VideoOptionsPresented.self) { videoOptionsPresented = $0 }
        .alert("Something Went Wrong", isPresented: Binding(get: { state.model.lastError != nil }, set: { if !$0 { state.model.lastError = nil } })) {
            Button("OK") {}
        } message: { Text(state.model.lastError ?? "") }
        .onKeyPress(keys: ["c"]) { copyViewerImage($0, state: state) }
        .onContinuousHover { phase in
            guard case .active = phase else { return }
            if !state.controlsVisible { state.controlsVisible = true }
            if Date().timeIntervalSince(lastInteraction) > 0.25 { lastInteraction = .now }
        }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard !state.settingsPresented, !videoOptionsPresented, state.model.infoAnchor != .fullScreen,
                      state.model.infoSwipeProgress == 0 else { continue }
                if Date().timeIntervalSince(lastInteraction) > 2.5 && !overControls {
                    if state.controlsVisible {
                        state.controlsVisible = false
                        NSCursor.setHiddenUntilMouseMoves(true)
                    }
                }
                guard state.slideshow, !state.paused else { continue }
                let isVideo = state.model.viewerID.flatMap(state.model.item)?.isVideo == true
                if isVideo {
                    state.videoStalledElapsed += 0.25
                    if state.videoStalledElapsed >= 30 { state.step(1); state.videoStalledElapsed = 0; continue }
                }
                guard !isVideo || state.limitVideos else { continue }
                state.elapsed += 0.25
                if state.elapsed >= state.interval { state.elapsed = 0; state.step(1) }
            }
        }
    }
}

struct ViewerSlideshowSettings: View {
    @Bindable var state: ViewerState
    var body: some View {
        ViewOptionsPanel(title: "Slideshow Settings") {
            ViewOptionsGroup("Interval", symbol: "timer") {
                Picker("Interval", selection: $state.interval) {
                    ForEach([2.0, 3, 5, 10, 15, 30], id: \.self) { Text("\(Int($0)) seconds").tag($0) }
                }
                .pickerStyle(.menu)
            }
            Divider()
            Toggle("Shuffle", isOn: $state.shuffle).mimichRowHover()
            Toggle("Fade Transition", isOn: $state.fade).mimichRowHover()
            Toggle("Limit Videos to Slide Interval", isOn: $state.limitVideos).mimichRowHover()
            Text("Videos otherwise play to the end. Space pauses or resumes playback.").font(.caption).foregroundStyle(.secondary)
        }
        .frame(width: 320)
    }
}
