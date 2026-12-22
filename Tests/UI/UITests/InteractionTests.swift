import AppKit
import XCTest

@MainActor
final class InteractionTests: XCTestCase {
    let app = XCUIApplication()

    func launch(_ page: String) {
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["FIXTURE_PAGE"] = page
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 5))
    }

    func capture(_ name: String) {
        let image = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    func testFixtureLaunches() {
        launch("smoke")
        XCTAssertTrue(app.buttons["ready"].waitForExistence(timeout: 3))
        capture("fixture")
    }

    func testNativeHoverAndExit() {
        launch("hover")
        let window = app.windows.firstMatch
        let outside = window.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.91))
        for id in ["tab", "row", "label", "asset", "Album", "Memory", "Person"] {
            let target = app.descendants(matching: .any).matching(identifier: id).firstMatch
            XCTAssertTrue(target.waitForExistence(timeout: 3), id)
            outside.hover()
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
        let general = app.buttons["General"]
        XCTAssertTrue(general.waitForExistence(timeout: 3))
        let original = general.frame
        for (tab, title) in [("Library", "Sharing"), ("Account", "Profile"), ("Connections", "Servers"),
                             ("Updates", "Updates"), ("General", "Input")] {
            app.buttons[tab].click()
            let scroll = app.scrollViews.firstMatch
            let matches = NSPredicate(format: "label == %@ OR title == %@ OR value == %@", title, title, title)
            let heading = scroll.descendants(matching: .any).matching(matches).firstMatch
            XCTAssertTrue(heading.waitForExistence(timeout: 4), title)
            XCTAssertEqual(app.scrollViews.count, 1)
            XCTAssertEqual(general.frame, original)
            XCTAssertFalse(scroll.buttons[title].exists)
            capture("settings-" + tab)
        }
    }

    func testSettingsAccessibilityAndKeyboard() throws {
        launch("settings")
        XCTAssertTrue(app.buttons["Connections"].waitForExistence(timeout: 3))
        app.buttons["Connections"].click()
        let fields = app.scrollViews.firstMatch.textFields
        let first = fields.element(boundBy: 0)
        let second = fields.element(boundBy: 1)
        XCTAssertTrue(second.waitForExistence(timeout: 3))
        first.click()
        app.typeText("example")
        app.typeKey(.tab, modifierFlags: [])
        app.typeText("en")
        XCTAssertEqual(first.value as? String, "example")
        XCTAssertEqual(second.value as? String, "en")
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .parentChild])
        capture("connections-keyboard")
    }
}
