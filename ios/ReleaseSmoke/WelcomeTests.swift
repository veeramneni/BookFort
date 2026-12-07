import XCTest

final class WelcomeTests: XCTestCase {
    @MainActor
    func testWelcome() {
        // Launch the installed artifact. Do not build or substitute a test host.
        let app = XCUIApplication(bundleIdentifier: "app.bookfort")
        app.launch()
        let start = app.buttons["Get Started"]
        guard start.waitForExistence(timeout: 30), start.isHittable else {
            XCTFail("BookFort did not show a tappable Get Started button")
            return
        }
        start.tap()
        XCTAssertTrue(app.staticTexts["Meet your storyteller"].waitForExistence(timeout: 10))
    }
}
