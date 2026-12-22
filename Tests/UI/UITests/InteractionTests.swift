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
        for (tab, title) in [("Library", "Sharing"), ("Account", "Profile"), ("Connections", "Servers"),
                             ("Updates", "Updates"), ("General", "Input")] {
            window.buttons[tab].firstMatch.click()
            let scroll = window.scrollViews.firstMatch
            let matches = NSPredicate(format: "label == %@ OR title == %@ OR value == %@", title, title, title)
            let heading = scroll.descendants(matching: .any).matching(matches).firstMatch
            XCTAssertTrue(heading.waitForExistence(timeout: 4), title)
            XCTAssertEqual(window.scrollViews.count, 1)
            XCTAssertEqual(general.frame, original)
            XCTAssertFalse(scroll.buttons[title].exists)
            capture("settings-" + tab)
        }
    }

    func testSettingsAccessibilityAndKeyboard() throws {
        launch("settings")
        let connections = window.buttons["Connections"].firstMatch
        XCTAssertTrue(connections.waitForExistence(timeout: 3))
        connections.click()
        let form = window.scrollViews.firstMatch
        let fields = form.textFields
        let first = fields.element(boundBy: 0)
        let second = fields.element(boundBy: 1)
        XCTAssertTrue(second.waitForExistence(timeout: 3))

        try auditConnections()

        first.click()
        first.typeText("example")
        first.typeKey(.tab, modifierFlags: [])
        second.typeText("en")
        // Both fields must stay in the accessible form while the second is
        // being edited and after the shared field editor resigns.
        func assertEdits() {
            XCTAssertEqual(fields.count, 2)
            XCTAssertEqual(first.value as? String, "example")
            XCTAssertEqual(second.value as? String, "en")
            let message = "Enter a Photon base URL."
            let validation = NSPredicate(format: "label == %@ OR value == %@", message, message)
            XCTAssertTrue(form.staticTexts.matching(validation).firstMatch.exists)
        }
        assertEdits()
        capture("connections-keyboard")
        second.typeKey(.return, modifierFlags: [])
        assertEdits()
        try auditConnections()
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
