private extension NSBitmapImageRep {
    // The inactive window's switch knobs can render gray. Compare the two
    // ends of the track so a blank row cannot pass for either switch state.
    func switchState(at y: CGFloat) -> Bool? {
        func brightness(_ x: CGFloat) -> CGFloat {
            let color = pixel(x, y)
            return (color.redComponent + color.greenComponent + color.blueComponent) / 3
        }
        let contrast = brightness(609) - brightness(595)
        guard abs(contrast) > 0.3 else { return nil }
        return contrast > 0
    }

    func switchCenter(isOn: Bool, below limit: Int) -> CGFloat {
        let ys = (limit..<590).filter { switchState(at: CGFloat($0)) == isOn }
        guard let end = ys.last else { preconditionFailure("Missing switch with isOn=\(isOn) below y=\(limit)") }
        let run = ys.filter { $0 >= end - 24 }
        precondition(run.count >= 12, "Missing switch knob")
        return CGFloat(run.first! + end) / 2
    }
}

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
    // Sample the Appearance, Photos and Video, and Input sections in pairs.
    for y: CGFloat in [87, 137, 281, 326, 532, 575] {
        let background = general.pixel(10, y).redComponent
        let edge = (15...35).first { abs(general.pixel(CGFloat($0), y).redComponent - background) > 0.012 }
        precondition((19...21).contains(edge ?? 0), "Misaligned General pill or card at y=\(y): \(String(describing: edge))")
    }

    func waitFor(_ name: String, until ready: () -> Bool) {
        let deadline = ContinuousClock.now + .seconds(8)
        while !ready() {
            if ContinuousClock.now >= deadline {
                scene.capture("timeout-\(name)")
                let current = app.store.string(forKey: tab) ?? "nil"
                preconditionFailure("Timed out waiting for \(name): tab=\(current), loads=\(service.loads), writes=\(service.writes.count)")
            }
            settle(0.05)
        }
    }

    func open(_ target: String, _ expected: String) {
        app.store.set(target, forKey: tab)
        // Library publishes the legacy Sharing destination after loading preferences.
        waitFor(target) { app.store.string(forKey: tab) == expected }
        // Allow the page slide and the scroll to the heading to finish.
        settle(0.55)
        scene.capture(target)
    }
    open("finder", "connections")
    open("security", "account")
    open("storage", "storage")
    let top = StorageSettingsView.headingY[.storageOverview]!
    // Only the first section has the form's 20 pt top margin.
    func atTop(_ heading: SettingsHeading) -> Bool {
        guard let y = StorageSettingsView.headingY[heading] else { return false }
        return (top - 20...top).contains(y)
    }
    // Check the final position, not just the selected heading. The last sections
    // share the end of the document when there is too little room to align at top.
    let destinations: [(SettingsHeading, CGFloat)] = [
        (.mediaCache, 70), (.browsingCache, 160), (.libraryIndex, 255), (.offlineAccess, 330), (.otherStorage, 405)
    ]
    for (index, entry) in destinations.enumerated() {
        let (heading, labelX) = entry
        let segmentX = 30 + (CGFloat(index) + 0.5) * 590 / CGFloat(destinations.count)
        for (control, x, offset) in [("segment", segmentX, 80.0), ("legend", labelX, 101.0)] {
            // The shortcut aligns the heading without the initial 20 pt margin.
            scene.click(x, StorageSettingsView.headingY[.storageOverview]! + offset)
            settle(0.35)
            let positions = StorageSettingsView.headingY
            let reachedEnd = StorageSettingsView.lastRowBottom <= scene.host.bounds.height && positions[heading]! >= top - 20
            let nearEnd = [.browsingCache, .offlineAccess, .otherStorage].contains(heading)
            precondition(atTop(heading) || (nearEnd && reachedEnd), "\(heading) \(control) missed: \(positions)")
            open("storageOverview", "storage")
            waitFor("overview") { atTop(.storageOverview) }
        }
    }
    // Details can be requested while the user is already looking at Storage.
    open("libraryIndex", "storage")
    waitFor("index-heading") { atTop(.libraryIndex) }
    open("updates", "general")
    // Exercise a load that outlasts the page animation, even on fast hosts.
    service.loadDelay = .milliseconds(800)
    open("sharing", "library")
    service.loadDelay = .milliseconds(60)
    precondition(service.loads == 2 && service.writes.isEmpty, "Opening pages must not save preferences")
    // Locate the last two switch knobs after async content and text wrapping settle.
    let library = scene.capture("before-edits")
    let sharing = library.switchCenter(isOn: true, below: 460)
    let download = library.switchCenter(isOn: false, below: 320)
    precondition(download < sharing - 50)
    scene.click(602, download)
    scene.click(602, sharing)
    open("general", "general")
    // Leaving Library schedules the final save asynchronously.
    waitFor("preference-edits") {
        service.writes.contains { $0.download?.includeEmbeddedVideos != nil }
            && service.writes.contains { $0.sharedLinks?.enabled != nil }
    }
    // A slow host may cross the debounce boundary between native clicks.
    precondition(service.writes.compactMap { $0.download?.includeEmbeddedVideos } == [true])
    precondition(service.writes.compactMap { $0.sharedLinks?.enabled } == [false])
    precondition(service.writes.allSatisfy { $0.memories == nil })
    // Remove the old preferences view before reloading. Reversing a slide
    // can otherwise reuse its draft without reading the saved values.
    app.services = nil
    open("library", "library")
    let signedOut = scene.capture("signed-out")
    precondition(signedOut.switchState(at: download) == nil && signedOut.switchState(at: sharing) == nil)
    app.services = service
    open("sharing", "library")
    precondition(service.loads == 3, "Reopening Settings must reload preferences")
    let saved = scene.capture("restored")
    precondition(saved.switchState(at: download) == true && saved.switchState(at: sharing) == false,
                 "Download and sharing switches must retain their edits after reloading")
}
