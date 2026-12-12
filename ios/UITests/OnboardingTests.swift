import XCTest

final class OnboardingTests: XCTestCase {
    @MainActor
    func testCanOpenServerFormWithoutAConnection() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchArguments += ["-useNativeWorkspace", "YES"]
        app.launch()
        let manage = app.buttons["Manage Servers"]
        XCTAssertTrue(manage.waitForExistence(timeout: 5))
        manage.tap()
        let add = app.buttons["Add Server"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        XCTAssertTrue(app.secureTextFields["Bearer token"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        let address = app.textFields["server.address"]
        address.tap()
        address.typeText("https://codex.example.com")
        XCTAssertTrue(app.secureTextFields["Web enrollment token"].exists)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(add.waitForExistence(timeout: 5))
    }

    @MainActor
    func testWebLaunchAndPairedRelaunch() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                                "--codex-web-shell-test", "-useNativeWorkspace", "NO"]
        app.launchEnvironment["CODEX_UI_TEST_GATEWAY"] = "1"
        app.launchEnvironment["CODEX_WEB_TEST_SUITE"] = UUID().uuidString
        app.launch()
        let address = app.textFields["web.address"]
        XCTAssertTrue(address.waitForExistence(timeout: 6))
        XCTAssertFalse(app.webViews.firstMatch.exists)
        address.tap()
        address.typeText("http://localhost:49162")
        app.buttons["web.open"].tap()
        let web = app.webViews.firstMatch
        let pair = web.buttons["Pair this browser"]
        XCTAssertTrue(pair.waitForExistence(timeout: 10))
        pair.tap()
        let draft = web.textFields["Draft"]
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        draft.tap()
        draft.typeText("hello")
        XCTAssertTrue(draft.isHittable)
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertEqual(draft.value as? String, "hello")
        XCUIDevice.shared.orientation = .portrait
        app.terminate()
        app.launch()
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        XCTAssertFalse(address.exists)
        XCTAssertFalse(pair.exists)
        let details = web.links["Conversation details"]
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        details.tap()
        XCTAssertTrue(web.staticTexts["Opened same-origin page"].waitForExistence(timeout: 8))
    }
}
