import AppKit
import XCTest

@MainActor
final class InteractionTests: XCTestCase {
    let app = XCUIApplication()
    private var window: XCUIElement { app.windows.firstMatch }

    func launch(_ page: String) {
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["FIXTURE_PAGE"] = page
        app.launch()
        XCTAssertTrue(window.waitForExistence(timeout: 5))
    }

    func capture(_ name: String) {
        let image = XCTAttachment(screenshot: window.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    func testFixtureLaunches() {
        launch("smoke")
        XCTAssertTrue(window.buttons["ready"].firstMatch.waitForExistence(timeout: 3))
        capture("fixture")
    }

    func testNativeHoverAndExit() {
        launch("hover")
        let outside = window.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.91))
        outside.hover()
        for id in ["tab", "row", "label", "asset", "Album", "Memory", "Person"] {
            let target = window.descendants(matching: .any).matching(identifier: id).firstMatch
            XCTAssertTrue(target.waitForExistence(timeout: 3), id)
            let frame = target.frame
            let idle = pixels(target)
            target.hover()
            XCTAssertTrue(waitForImage(target, idle, changed: true), id)
            XCTAssertEqual(target.frame, frame, id)
            capture("hover-" + id)
            outside.hover()
            XCTAssertTrue(waitForImage(target, idle, changed: false), id)
        }
    }

    // Ignore PNG metadata, single-pixel noise and tiny differences in text antialiasing.
    private func pixels(_ element: XCUIElement) -> [CGFloat] {
        let image = NSBitmapImageRep(data: element.screenshot().pngRepresentation)!
        return stride(from: 0, to: image.pixelsHigh, by: 2).flatMap { y in
            stride(from: 0, to: image.pixelsWide, by: 2).map { x -> CGFloat in
                let c = image.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                return (c.redComponent + c.greenComponent + c.blueComponent) / 3
            }
        }
    }

    private func waitForImage(_ target: XCUIElement, _ reference: [CGFloat], changed: Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: 3)
        repeat {
            let current = pixels(target)
            guard current.count == reference.count, !current.isEmpty else { return false }
            let differences = zip(reference, current).filter { abs($0 - $1) > 0.015 }.count
            if changed ? differences > current.count / 30 : differences <= current.count / 200 {
                return true
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
        } while Date() < deadline
        return false
    }

    func testOneSettingsPagePerTab() {
        launch("settings")
        let general = window.buttons["General"].firstMatch
        XCTAssertTrue(general.waitForExistence(timeout: 3))
        let original = general.frame
        XCTAssertFalse(window.buttons["Updates"].exists)
        for (tab, title) in [("Account", "Profile"), ("Library", "Sharing"), ("Storage", "Storage Overview"),
                             ("Connections", "Servers"), ("General", "Updates")] {
            window.buttons[tab].firstMatch.click()
            let scroll = window.scrollViews.firstMatch
            let matches = NSPredicate(format: "label == %@ OR title == %@ OR value == %@", title, title, title)
            let heading = scroll.descendants(matching: .any).matching(matches).firstMatch
            XCTAssertTrue(heading.waitForExistence(timeout: 4), title)
            XCTAssertEqual(window.scrollViews.count, 1)
            XCTAssertEqual(general.frame, original)
            XCTAssertFalse(scroll.buttons[title].exists)
            capture("settings-" + tab)
            if tab == "Storage" {
                let other = scroll.buttons["Other"].firstMatch
                XCTAssertTrue(other.wait(for: \.isHittable, toEqual: true, timeout: 3))
                other.click()
                let details = scroll.staticTexts["App Support and Caches"].firstMatch
                XCTAssertTrue(details.wait(for: \.isHittable, toEqual: true, timeout: 3))
            }
        }
    }

    func testStorageOverviewScrollsToMediaCache() {
        launch("settings")
        let storage = window.buttons["Storage"].firstMatch
        XCTAssertTrue(storage.waitForExistence(timeout: 3))
        storage.click()
        let form = window.scrollViews.firstMatch
        let media = form.buttons["Media Cache"].firstMatch
        XCTAssertTrue(media.wait(for: \.isHittable, toEqual: true, timeout: 3))
        let details = form.staticTexts["Keep Offline"].firstMatch
        XCTAssertFalse(details.isHittable)
        media.click()
        XCTAssertTrue(details.wait(for: \.isHittable, toEqual: true, timeout: 3))
        XCTAssertFalse(media.isHittable)
    }

    func testSettingsAccessibilityAndKeyboard() throws {
        launch("settings")
        let connections = window.buttons["Connections"].firstMatch
        XCTAssertTrue(connections.waitForExistence(timeout: 3))
        connections.click()
        let form = window.scrollViews.firstMatch
        let fields = form.textFields
        let server = fields["photon-url"]
        let language = form.buttons["photon-language"]
        let enabled = form.descendants(matching: .any)["photon-enabled"]
        XCTAssertTrue(enabled.waitForExistence(timeout: 3))
        XCTAssertFalse(server.exists)
        XCTAssertFalse(language.exists)
        try auditConnections()
        enabled.click()
        XCTAssertTrue(server.waitForExistence(timeout: 3))
        XCTAssertTrue(language.waitForExistence(timeout: 3))

        try auditConnections()

        server.click()
        server.typeKey("a", modifierFlags: .command)
        server.typeText("example")
        // The server draft and selection must survive focus changes and sheet dismissal.
        func assertEdits(_ expectedLanguage: String) {
            XCTAssertEqual(fields.count, 1)
            XCTAssertEqual(server.value as? String, "example")
            XCTAssertTrue([language.label, language.title].contains(expectedLanguage))
            let message = "Enter a Photon base URL."
            let validation = NSPredicate(format: "label == %@ OR value == %@", message, message)
            XCTAssertTrue(form.staticTexts.matching(validation).firstMatch.exists)
            XCTAssertFalse(form.buttons["photon-save"].isEnabled)
        }
        assertEdits("English")
        server.typeKey(.tab, modifierFlags: [])
        assertEdits("English")
        language.click()
        let search = app.textFields["photon-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        search.click()
        search.typeText("French")
        XCTAssertTrue(app.buttons["photon-language-fr"].waitForExistence(timeout: 3))
        search.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(search.waitForNonExistence(timeout: 3))
        assertEdits("English")
        language.click()
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        search.click()
        search.typeText("French")
        app.buttons["photon-language-fr"].click()
        XCTAssertTrue(search.waitForNonExistence(timeout: 3))
        assertEdits("French")
        capture("connections-keyboard")
        try auditConnections()
    }

    func testPhotonServerAndCountry() {
        launch("settings")
        window.buttons["Connections"].firstMatch.click()
        let field = window.textFields["photon-url"]
        let enabled = window.descendants(matching: .any)["photon-enabled"]
        XCTAssertTrue(enabled.waitForExistence(timeout: 3))
        XCTAssertFalse(field.exists)
        enabled.click()
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        func save(_ endpoint: String, expecting message: String) {
            field.click()
            field.typeKey("a", modifierFlags: .command)
            field.typeText(endpoint)
            window.buttons["photon-save"].click()
            let matches = NSPredicate(format: "label == %@ OR value == %@", message, message)
            XCTAssertTrue(window.staticTexts.matching(matches).firstMatch.waitForExistence(timeout: 3))
        }
        save("https://regional.invalid/base", expecting: "Connected. Settings saved.")
        save("https://failed.invalid", expecting: "Test failed. Saved settings are unchanged.")
        window.buttons["General"].firstMatch.click()
        window.buttons["Connections"].firstMatch.click()
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, "https://regional.invalid/base")
        window.buttons["photon-add-country"].click()
        let search = app.textFields["photon-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        search.click()
        search.typeText("China")
        app.buttons["photon-country-CN"].click()
        let country = window.popUpButtons["photon-override-CN"]
        XCTAssertTrue(country.waitForExistence(timeout: 3))
        XCTAssertEqual(country.value as? String, "Local")
        enabled.click()
        XCTAssertTrue(field.waitForNonExistence(timeout: 3))
        XCTAssertFalse(window.buttons["photon-save"].exists)
        enabled.click()
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, "https://regional.invalid/base")
        XCTAssertTrue(country.waitForExistence(timeout: 3))
        XCTAssertEqual(country.value as? String, "Local")
        window.buttons["photon-reset"].click()
        XCTAssertEqual(field.value as? String, "https://photon.komoot.io")
        XCTAssertEqual(country.value as? String, "Local")
        country.click()
        app.menuItems["Default (English)"].click()
        XCTAssertTrue(country.waitForNonExistence(timeout: 3))
    }

    private func auditConnections() throws {
        // macOS 26 reports the disabled window host and empty Touch Bar as
        // unnamed, and the zoom button's remote group as a child of the window.
        let bounds = window.frame
        let zoom = window.children(matching: .button)["_XCUI:ZoomWindow"]
        let zoomGroup = zoom.children(matching: .group).firstMatch
        let zoomFrame = zoomGroup.exists ? zoomGroup.frame : .null
        let bar = app.children(matching: .touchBar).firstMatch
        let barFrame = bar.exists ? bar.frame : .null
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .parentChild]) { issue in
            guard let item = try? issue.element?.snapshot(), !item.isEnabled,
                  item.identifier.isEmpty, item.label.isEmpty, !item.frame.isEmpty else { return false }
            let children = item.children.map(\.elementType)
            switch (issue.auditType, item.elementType) {
            case (.sufficientElementDescription, .group):
                return item.frame == bounds && children == [.button, .button, .button, .button, .button, .scrollView]
            case (.sufficientElementDescription, .touchBar):
                return item.frame == barFrame && children.isEmpty
            case (.parentChild, .group):
                return item.frame == zoomFrame && children == [.group]
            default:
                return false
            }
        }
    }
}
