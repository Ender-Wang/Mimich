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
}
