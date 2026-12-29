#!/usr/bin/env python3
"""Run production navigation/close methods with in-memory mocks, never the app."""
from pathlib import Path
import subprocess
import tempfile

repo = Path(__file__).resolve().parent.parent
source = (repo / 'Mimich/App/ViewerState.swift').read_text()

def method(name, source=source):
    source = source.replace('    private func ', '    func ')
    start = source.index('    func ' + name + '(')
    opening = source.index('{', start)
    depth = 1
    end = opening + 1
    while depth:
        depth += (source[end] == '{') - (source[end] == '}')
        end += 1
    return source[start:end]

harness = r'''
import CoreGraphics
import Foundation
class NSText: NSObject {}
struct TestWindow { var firstResponder: NSObject? }
@MainActor enum NSApp { static var keyWindow: TestWindow? }
enum NSCursor { static func setHiddenUntilMouseMoves(_ hidden: Bool) {} }
struct AssetItem { let id: String; var isVideo = false; var livePhotoVideoID: String? = nil }
struct AuditedBitmapValue {
    enum Owner { case viewerTransition }
    let image: CGImage
    init(_ image: CGImage, owner: Owner) { self.image = image }
}
enum PressKey {
    case leftArrow, rightArrow, upArrow, downArrow, home, end, pageUp, pageDown
    case space, escape, `return`, delete, deleteForward, character
}
struct PressModifiers: OptionSet {
    let rawValue: Int
    static let command = PressModifiers(rawValue: 1)
    static let shift = PressModifiers(rawValue: 2)
    static let option = PressModifiers(rawValue: 4)
    static let control = PressModifiers(rawValue: 8)
}
enum ZoomRequest { case zoomIn, zoomOut, toggle }
struct GridSourceStub { var albumID: String? }
struct KeyPress {
    enum Result: Equatable { case handled, ignored }
    enum Phase { case down, `repeat`, up }
    let key: PressKey
    var modifiers: PressModifiers = []
    var characters = ""
    var phase: Phase = .down
}
@MainActor final class MemoryPlayback {
    var paused = false
    func toggle(in model: AssetGridModel) { paused.toggle() }
}
@MainActor final class AssetGridModel {
    var memoryPlayback: MemoryPlayback?
    enum InfoAnchor { case grid, viewer }
    var infoAnchor: InfoAnchor?
    var viewerID: String? = "a"
    var viewerDirection = 1
    var selection: Set<String> = ["a"]
    var focusedID: String?
    func endSelection() { selection = []; focusedID = nil }
    var ids = ["a", "b", "c"]
    var selectedItems: [AssetItem] { selection.compactMap { item($0) } }
    func open(_ id: String) { viewerID = id; selection = [id] }
    func move(_ direction: Int, extending: Bool) async {}
    var delay = false
    var source = GridSourceStub()
    var favoriteToggles: [[String]] = []
    func toggleFavorite(_ ids: [String]) async { favoriteToggles.append(ids) }
    func item(_ id: String) -> AssetItem? { ids.contains(id) ? AssetItem(id: id) : nil }
    func neighbor(of id: String, delta: Int) async -> AssetItem? {
        if delay { try? await Task.sleep(for: .milliseconds(20)) }
        guard let index = ids.firstIndex(of: id), ids.indices.contains(index + delta) else { return nil }
        return item(ids[index + delta])
    }
}
@MainActor final class ViewerCommandContext {
    static let shared = ViewerCommandContext()
    var presentation: ViewerState?
}
@MainActor final class ViewerState {
    func close() { windowWillClose(Notification(name: Notification.Name("close"))) }
    let model = AssetGridModel()
    var sequence: [String] = []
    var sequenceIndex: [String: Int] = [:]
    var navigating = false
    var pendingStep = 0
    var playbackGeneration = 0
    var elapsed = 5.0
    var videoStalledElapsed = 5.0
    var rotation = 90
    var paused = false
    var window: NSObject? = NSObject()
    var slideshow = true
    var settingsPresented = true
    var controlsVisible = false
'''
harness += '\n'.join(method(name) for name in ['neighbor', 'stepWithoutWrapping', 'step', 'windowWillClose'])
harness += r'''
}
@MainActor final class ViewerKeyHarness {
    var grid: AssetGridModel? { model }
    var viewer: ViewerState?
    var isPresentation = true
    let model: AssetGridModel
    var item = AssetItem(id: "a")
    var playLive = false
    enum LiveHold { case keyboard, pointer }
    var liveHold: LiveHold?
    var videoToggle = false
    var zooms: [ZoomRequest] = []
    var deleted: [[String]] = []
    var removed: [[String]] = []
    lazy var onZoom: (ZoomRequest) -> Void = { [unowned self] in self.zooms.append($0) }
    lazy var onDelete: ([String]) -> Void = { [unowned self] in self.deleted.append($0) }
    lazy var onRemove: ([String]) -> Void = { [unowned self] in self.removed.append($0) }
    var closeAction: (() -> Void)?
    init(_ state: ViewerState) { viewer = state; model = state.model }
    var pendingSteps: [Int] = []
    var stepTask: Task<Void, Never>?
    var reduceMotion = false
    var playback: MemoryPlayback? { model.memoryPlayback }
    let pageSize = CGSize(width: 800, height: 500)
    struct ViewerPagePosition {}
    var turns: [Int] = []
    func commitPage(to next: AssetItem, step: Int, from: ViewerPagePosition, velocity: CGFloat, viewport: CGSize) {
        turns.append(step)
        model.open(next.id)
    }
'''
viewer_source = (repo / 'Mimich/Views/Viewer/AssetViewer.swift').read_text()
harness += '\n'.join(method(name, viewer_source) for name in [
    'handleKey', 'beginLiveHold', 'endLiveHold', 'finishLivePhoto', 'step', 'cancelSteps', 'delete', 'dismissAsset'
])
harness += r'''
}
@MainActor final class GridKeyHarness {
    let model = AssetGridModel()
    static func move(for key: PressKey, modifiers: PressModifiers) -> Int? { nil }
    func delete(_ ids: [String], command: Bool) {}
'''
harness += method('handleKey', (repo / 'Mimich/Views/Grid/AssetGridView.swift').read_text())
harness += '\n}\n'
preview_source = (repo / 'Mimich/Views/Grid/GridAssetPreview.swift').read_text()
harness += preview_source[preview_source.index('enum GridPreviewPhase'):preview_source.index('struct GridAssetPreview:')]
flight_source = (repo / 'Mimich/Views/Viewer/MimichViewerFlight.swift').read_text()
harness += flight_source[flight_source.index('struct ViewerFlight {'):flight_source.index('struct ViewerFlightImage:')]
harness += r'''
@main struct Check {
    @MainActor static func main() async {
        let viewport = CGRect(x: 8, y: 64, width: 1100, height: 700)
        let tile = CGRect(x: 190, y: 310, width: 160, height: 120)
        let preview = GridPreviewLayout.frame(for: tile, ratio: 4.0 / 3, in: viewport)
        assert(preview.midX == tile.midX && preview.midY == tile.midY, "The preview stays over its source")
        assert(preview.width == 280 && preview.height == 210)
        let edge = CGRect(x: 0, y: 20, width: 160, height: 160)
        let portrait = GridPreviewLayout.frame(for: edge, ratio: 0.75, in: viewport)
        assert(portrait.minX == viewport.minX && portrait.minY == viewport.minY)
        assert(portrait.width == 210 && portrait.height == 280)
        let narrow = CGRect(x: 8, y: 64, width: 180, height: 250)
        let constrained = GridPreviewLayout.frame(for: edge, ratio: 0.75, in: narrow)
        assert(narrow.contains(constrained) && constrained.width == 180 && constrained.height == 240)
        let bottom = GridPreviewLayout.frame(for: tile.offsetBy(dx: 820, dy: 380), ratio: 1, in: viewport)
        assert(bottom.maxX == viewport.maxX && bottom.maxY == viewport.maxY)

        let popup = GridPreviewLayout.frame(for: edge, ratio: 2, in: viewport)
        assert(popup.size == CGSize(width: 280, height: 140) && viewport.contains(popup))
        let image = CGContext(data: nil, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 16,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        var flight = ViewerFlight(assetID: "sphere", image: image, tile: edge, stage: viewport, returning: false,
                                  sphereStageOrigin: viewport.origin, previewOrigin: popup)
        assert(flight.fromPreview && flight.tile == popup && flight.fitted == viewport)
        flight.returning = true
        assert(!flight.fromPreview && flight.tile == edge, "Reversing a popup open must land on the original grid tile")
        assert(flight.sphereTile == edge.offsetBy(dx: -viewport.minX, dy: -viewport.minY))

        for asset in [AssetItem(id: "video", isVideo: true), AssetItem(id: "photo", livePhotoVideoID: "live")] {
            var phase = GridPreviewPhase.opening
            assert(phase.expanded && !phase.ready && phase.needsPlayer, "Prepare motion during expansion")
            phase.finishOpening(for: asset)
            assert(phase == .playing && phase.ready && phase.needsPlayer)
            phase.finishPlayback()
            phase.finishOpening(for: asset)
            assert(phase == .still && phase.ready && phase.expanded && !phase.needsPlayer, "A completed preview stays open without replaying")
            phase = .opening
            phase.finishPlayback()
            phase.finishOpening(for: asset)
            assert(phase == .still && !phase.needsPlayer, "A failed preload must not restart after expansion")
            phase = .closing
            phase.finishOpening(for: asset)
            phase.finishPlayback()
            assert(!phase.expanded && !phase.ready && !phase.needsPlayer, "Late callbacks must not reopen a closing preview")
        }
        var still = GridPreviewPhase.opening
        still.finishOpening(for: AssetItem(id: "photo"))
        assert(still == .still)

        let grid = GridKeyHarness()
        grid.model.viewerID = nil
        grid.model.selection = []
        assert(grid.handleKey(KeyPress(key: .space)) == .ignored)
        grid.model.focusedID = "c"
        assert(grid.handleKey(KeyPress(key: .escape)) == .handled && grid.model.focusedID == nil)
        grid.model.focusedID = "b"
        assert(grid.handleKey(KeyPress(key: .return)) == .handled && grid.model.viewerID == "b")
        grid.model.viewerID = nil
        grid.model.focusedID = nil
        grid.model.selection = ["b"]
        for modifier in [PressModifiers.option, .command, .control, .shift] {
            assert(grid.handleKey(KeyPress(key: .space, modifiers: modifier)) == .ignored)
        }
        NSApp.keyWindow = TestWindow(firstResponder: NSText())
        assert(grid.handleKey(KeyPress(key: .space)) == .ignored)
        NSApp.keyWindow = nil
        assert(grid.handleKey(KeyPress(key: .space, phase: .repeat)) == .handled && grid.model.viewerID == nil)
        assert(grid.handleKey(KeyPress(key: .space)) == .handled && grid.model.viewerID == "b")
        grid.model.viewerID = nil
        assert(grid.handleKey(KeyPress(key: .return)) == .handled && grid.model.viewerID == "b")

        for delayed in [false, true] {
            let arrows = ViewerKeyHarness(ViewerState())
            arrows.isPresentation = false
            arrows.model.delay = delayed
            _ = arrows.handleKey(KeyPress(key: .rightArrow))
            if delayed { try? await Task.sleep(for: .milliseconds(5)) }
            _ = arrows.handleKey(KeyPress(key: .rightArrow, phase: .repeat))
            await arrows.stepTask?.value
            assert(arrows.model.viewerID == "c" && arrows.model.selection == ["c"])
            assert(arrows.turns == [2])
            _ = arrows.handleKey(KeyPress(key: .leftArrow))
            _ = arrows.handleKey(KeyPress(key: .leftArrow, phase: .repeat))
            await arrows.stepTask?.value
            assert(arrows.model.viewerID == "a" && arrows.turns.last == -2)
            _ = arrows.handleKey(KeyPress(key: .rightArrow))
            _ = arrows.handleKey(KeyPress(key: .leftArrow))
            await arrows.stepTask?.value
            assert(arrows.model.viewerID == "a", "A reversal must resolve against the pending destination")
            arrows.reduceMotion = true
            let count = arrows.turns.count
            _ = arrows.handleKey(KeyPress(key: .rightArrow))
            await arrows.stepTask?.value
            assert(arrows.model.viewerID == "b" && arrows.turns.count == count)
            _ = arrows.handleKey(KeyPress(key: .rightArrow))
            let pending = arrows.stepTask
            _ = arrows.handleKey(KeyPress(key: .escape))
            await pending?.value
            assert(arrows.model.viewerID == nil, "A delayed key press must not reopen the viewer")
        }

        let keyboardState = ViewerState()
        keyboardState.slideshow = false
        let keys = ViewerKeyHarness(keyboardState)
        assert(keys.handleKey(KeyPress(key: .space)) == .handled)
        assert(keys.handleKey(KeyPress(key: .return)) == .handled)
        assert(keyboardState.model.viewerID == "a" && !keyboardState.paused, "Space/Return must preserve non-slideshow viewer")
        keyboardState.slideshow = true
        _ = keys.handleKey(KeyPress(key: .space))
        assert(keyboardState.paused && keyboardState.model.viewerID == "a")
        _ = keys.handleKey(KeyPress(key: .escape))
        assert(keyboardState.model.viewerID == nil)
        keyboardState.model.viewerID = "a"
        NSApp.keyWindow = TestWindow(firstResponder: NSText())
        assert(keys.handleKey(KeyPress(key: .rightArrow)) == .ignored)
        assert(keys.handleKey(KeyPress(key: .space)) == .ignored)
        assert(keys.handleKey(KeyPress(key: .return, characters: ".")) == .ignored)
        assert(keyboardState.model.viewerID == "a", "Editing photo details must not navigate or close the viewer")
        NSApp.keyWindow = nil
        keys.isPresentation = false
        var returned = false
        keys.closeAction = { returned = true }
        keyboardState.model.memoryPlayback = MemoryPlayback()
        assert(keys.handleKey(KeyPress(key: .space)) == .handled)
        assert(keyboardState.model.memoryPlayback?.paused == true && !returned)
        assert(keys.handleKey(KeyPress(key: .space)) == .handled)
        assert(keyboardState.model.memoryPlayback?.paused == false && !returned)
        keyboardState.model.infoAnchor = .viewer
        assert(keys.handleKey(KeyPress(key: .escape)) == .handled && !returned && keyboardState.model.infoAnchor == nil)
        assert(keys.handleKey(KeyPress(key: .escape)) == .handled && returned, "Inline dismissal uses the transition owner")
        keyboardState.model.memoryPlayback = nil
        returned = false
        assert(keys.handleKey(KeyPress(key: .space)) == .handled && !returned, "Space leaves a still open")
        keys.closeAction = nil
        keys.isPresentation = true

        // A Space held across the grid-to-viewer transition must not trigger playback.
        keyboardState.slideshow = false
        keys.isPresentation = false
        keys.item = AssetItem(id: "a", livePhotoVideoID: "live")
        assert(keys.handleKey(KeyPress(key: .space, phase: .repeat)) == .handled && !keys.playLive)
        assert(keys.handleKey(KeyPress(key: .space)) == .handled && keys.playLive)
        assert(keys.handleKey(KeyPress(key: .space, phase: .repeat)) == .handled && keys.playLive)
        assert(keys.handleKey(KeyPress(key: .space, phase: .up)) == .handled && !keys.playLive)
        assert(keys.handleKey(KeyPress(key: .space)) == .handled && keys.playLive)
        keys.endLiveHold()
        assert(!keys.playLive && keys.liveHold == nil, "Interrupted holds must release playback")
        keys.beginLiveHold(.pointer)
        assert(keys.playLive && keys.liveHold == .pointer)
        _ = keys.handleKey(KeyPress(key: .space, phase: .up))
        assert(keys.playLive, "A stray Space release must not cancel a pointer hold")
        keys.endLiveHold(.pointer)
        assert(!keys.playLive && keys.liveHold == nil)
        keys.beginLiveHold(.keyboard)
        keys.beginLiveHold(.pointer)
        keys.endLiveHold(.pointer)
        assert(keys.playLive && keys.liveHold == .keyboard)
        keys.finishLivePhoto()
        assert(!keys.playLive && keys.liveHold == nil, "Finishing a clip clears the held input")
        assert(keys.handleKey(KeyPress(key: .space, modifiers: .option)) == .ignored)
        assert(!keys.playLive && keyboardState.model.viewerID == "a")
        keys.playLive = true
        _ = keys.handleKey(KeyPress(key: .space))
        _ = keys.handleKey(KeyPress(key: .space, phase: .up))
        assert(keys.playLive, "Releasing Space must not cancel playback started by a toggle")
        keys.item = AssetItem(id: "a")
        assert(keys.handleKey(KeyPress(key: .space, modifiers: .option)) == .ignored)
        assert(keys.playLive && keyboardState.model.viewerID == "a", "Option-Space without a Live Photo neither closes nor toggles")
        keys.playLive = false
        keys.beginLiveHold(.pointer)
        assert(!keys.playLive && keys.liveHold == nil, "Holding a regular photo has no playback action")
        assert(keys.handleKey(KeyPress(key: .character, characters: "z")) == .handled && keys.zooms == [.toggle], "Z zooms the photo")
        assert(keys.handleKey(KeyPress(key: .character, modifiers: .command, characters: "z")) == .ignored && keys.zooms == [.toggle])
        keys.item = AssetItem(id: "a", isVideo: true)
        assert(keys.handleKey(KeyPress(key: .space)) == .handled && keys.videoToggle)
        assert(keys.handleKey(KeyPress(key: .space, phase: .repeat)) == .handled && keys.videoToggle)
        _ = keys.handleKey(KeyPress(key: .space, phase: .up))
        assert(keys.videoToggle && keyboardState.model.viewerID == "a")
        assert(keys.handleKey(KeyPress(key: .space)) == .handled && !keys.videoToggle)
        assert(keys.handleKey(KeyPress(key: .character, characters: "z")) == .ignored && keys.zooms == [.toggle], "Z doesn't zoom a video")
        keys.item = AssetItem(id: "a")
        assert(keys.handleKey(KeyPress(key: .character, characters: ".")) == .handled)
        try? await Task.sleep(for: .milliseconds(20))
        assert(keyboardState.model.favoriteToggles == [["a"]], "Period toggles Favorite")
        assert(keys.handleKey(KeyPress(key: .character, characters: "q")) == .ignored)
        assert(keys.handleKey(KeyPress(key: .deleteForward, modifiers: .shift)) == .ignored && keys.deleted.isEmpty)
        assert(keys.handleKey(KeyPress(key: .delete, modifiers: .option)) == .ignored && keys.deleted.isEmpty)
        assert(keys.handleKey(KeyPress(key: .delete, modifiers: .control)) == .ignored && keys.deleted.isEmpty)
        assert(keys.handleKey(KeyPress(key: .delete)) == .handled && keys.deleted == [["a"]] && keys.removed.isEmpty, "Delete outside an album deletes")
        keyboardState.model.source.albumID = "album"
        assert(keys.handleKey(KeyPress(key: .delete)) == .handled && keys.removed == [["a"]] && keys.deleted == [["a"]], "Delete in an album removes from it")
        assert(keys.handleKey(KeyPress(key: .deleteForward, modifiers: .command)) == .handled && keys.deleted == [["a"], ["a"]], "Command-Delete deletes even in an album")
        keyboardState.model.source.albumID = nil
        assert(keyboardState.model.viewerID == "a", "Deleting is left to the caller; the key doesn't close the viewer")

        let state = ViewerState()
        state.sequence = ["a", "c", "b"]
        state.sequenceIndex = Dictionary(uniqueKeysWithValues: state.sequence.enumerated().map { ($0.element, $0.offset) })
        let next = await state.neighbor(of: "a", delta: 1)
        let previous = await state.neighbor(of: "a", delta: -1)
        assert(next?.id == "c" && previous?.id == "b", "Use slideshow sequence, including backward wrap")
        state.step(1)
        try? await Task.sleep(for: .milliseconds(50))
        assert(state.model.viewerID == "c" && state.model.selection == ["c"])
        assert(state.elapsed == 0 && state.videoStalledElapsed == 0 && state.rotation == 0)

        state.stepWithoutWrapping(1)
        try? await Task.sleep(for: .milliseconds(50))
        assert(state.model.viewerID == "b", "Swipes move forward through the sequence")
        state.stepWithoutWrapping(1)
        try? await Task.sleep(for: .milliseconds(50))
        assert(state.model.viewerID == "b", "Swipes stop at the end of a repeating sequence")
        state.model.viewerID = "a"
        state.stepWithoutWrapping(-1)
        try? await Task.sleep(for: .milliseconds(50))
        assert(state.model.viewerID == "a", "Swipes stop at the start of a repeating sequence")
        state.model.viewerID = "c"

        state.sequence = ["c"]
        state.sequenceIndex = ["c": 0]
        let generation = state.playbackGeneration
        state.step(1)
        try? await Task.sleep(for: .milliseconds(50))
        assert(state.model.viewerID == "c" && state.playbackGeneration == generation + 1, "Restart same-item video")

        state.sequence = []
        state.sequenceIndex = [:]
        state.model.viewerID = "a"
        state.model.delay = true
        state.step(1)
        try? await Task.sleep(for: .milliseconds(5))
        state.step(1)
        try? await Task.sleep(for: .milliseconds(100))
        assert(state.model.viewerID == "c", "Navigation arriving during loading must be coalesced")
        state.step(1)
        try? await Task.sleep(for: .milliseconds(50))
        assert(state.paused, "Ordered collection pauses at boundary")

        ViewerCommandContext.shared.presentation = state
        state.windowWillClose(Notification(name: Notification.Name("close")))
        assert(state.model.viewerID == nil && state.model.selection == ["c"])
        assert(!state.slideshow && !state.settingsPresented && state.controlsVisible && state.window == nil)
        assert(ViewerCommandContext.shared.presentation == nil)

        let closing = ViewerState()
        closing.model.delay = true
        closing.step(1)
        try? await Task.sleep(for: .milliseconds(5))
        closing.windowWillClose(Notification(name: Notification.Name("close")))
        try? await Task.sleep(for: .milliseconds(50))
        assert(closing.model.viewerID == nil, "An in-flight navigation must not reopen the inline viewer")
        print("Viewer state checks passed: keyboard, sequence, wraparound, swipe boundaries, coalescing, restart, boundary and close")
    }
}
'''
(repo / 'build').mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(prefix='viewer-state-check-', dir=repo / 'build') as directory:
    swift = Path(directory) / 'Checks.swift'
    executable = Path(directory) / 'checks'
    swift.write_text(harness)
    subprocess.run(['swiftc', '-parse-as-library', str(swift), '-o', str(executable)], check=True)
    subprocess.run([str(executable)], check=True)
