@MainActor
func checkSettings() {
    let app = AppModel()
    let service = app.services!
    let tab = AccountSettingsTabs.selectionKey
    let scene = RenderWindow(AccountSettingsTabs().environment(app).defaultAppStorage(app.store),
                             width: 650, height: 610, dark: true)
    defer { scene.window.orderOut(nil) }
    let general = scene.capture("general")
    // Both the card and pill backgrounds begin 20 pt from the window edge.
    for y: CGFloat in [87, 137, 281, 326, 495, 537] {
        let background = general.pixel(10, y).redComponent
        let edge = (15...35).first { abs(general.pixel(CGFloat($0), y).redComponent - background) > 0.012 }
        precondition((19...21).contains(edge ?? 0), "Misaligned General pill or card at y=\(y): \(String(describing: edge))")
    }

    func open(_ target: String, _ expected: String) {
        app.store.set(target, forKey: tab)
        settle(0.55)
        precondition(app.store.string(forKey: tab) == expected, "Failed to restore \(target)")
        scene.capture(target)
    }
    open("finder", "connections")
    open("security", "account")
    open("updates", "updates")
    open("sharing", "library")
    precondition(service.loads == 2 && service.writes.isEmpty, "Opening pages must not save preferences")
    // Locate the last two switch knobs after async content and text wrapping settle.
    let library = scene.capture("before-edits")
    func knob(_ x: CGFloat, below limit: Int) -> CGFloat {
        let ys = (limit..<590).filter { library.pixel(x, CGFloat($0)).redComponent > 0.92 }
        guard let end = ys.last else { preconditionFailure("Missing switch knob at x=\(x)") }
        let run = ys.filter { $0 >= end - 24 }
        precondition(run.count >= 12, "Missing switch knob")
        return CGFloat(run.first! + end) / 2
    }
    let sharing = knob(609, below: 460)
    let download = knob(595, below: 320)
    precondition(download < sharing - 50)
    scene.click(602, download)
    scene.click(602, sharing)
    open("general", "general")
    // A slow host may cross the debounce boundary between native clicks.
    precondition(service.writes.compactMap { $0.download?.includeEmbeddedVideos } == [true])
    precondition(service.writes.compactMap { $0.sharedLinks?.enabled } == [false])
    precondition(service.writes.allSatisfy { $0.memories == nil })
    open("sharing", "library")
    let saved = scene.capture("restored")
    precondition(saved.pixel(609, download).redComponent > 0.8 && saved.pixel(595, sharing).redComponent > 0.8,
                 "Download and sharing switches must retain their edits after reloading")
    app.services = nil
    settle()
    let signedOut = scene.capture("signed-out")
    precondition(signedOut.pixel(609, download).redComponent < 0.7)
}
