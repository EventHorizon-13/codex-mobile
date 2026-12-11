import XCTest

final class OnboardingTests: XCTestCase {
    @MainActor
    func testCanOpenServerFormWithoutAConnection() throws {
        let app = XCUIApplication()
        app.launch()
        let manage = app.buttons["Manage Servers"]
        XCTAssertTrue(manage.waitForExistence(timeout: 5))
        manage.tap()
        let add = app.buttons["Add Server"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        XCTAssertTrue(app.secureTextFields["Bearer token"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(add.waitForExistence(timeout: 5))
    }
}
