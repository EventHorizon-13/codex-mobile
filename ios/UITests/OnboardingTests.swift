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
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 6))
        app.launch()
        // Never carry a WebKit accessibility subtree across process lifetimes.
        let reopened = app.webViews.firstMatch
        guard reopened.textFields["Draft"].waitForExistence(timeout: 10) else {
            let states = ["Checking browser session", "Missing device storage", "Missing session cookie",
                          "No stored session", "Checking model catalog", "Session not authorized",
                          "Authenticated model catalog", "WebSocket failed", "Browser check failed"]
            let phase = states.first { reopened.staticTexts[$0].exists } ?? "no fixture state"
            // Only booleans and known fixture phases. No URLs, cookies, device
            // identifiers, contents of the draft, or accessibility tree dump.
            let setup = app.textFields["web.address"].exists
            let failed = app.staticTexts["Couldn’t open the website"].exists
            let pairing = reopened.buttons["Pair this browser"].exists
            XCTFail("Relaunch: setup=\(setup), web=\(reopened.exists), loadFailure=\(failed), pairing=\(pairing), phase=\(phase)")
            return
        }
        XCTAssertFalse(app.textFields["web.address"].exists)
        XCTAssertFalse(reopened.buttons["Pair this browser"].exists)
        XCTAssertTrue(reopened.staticTexts["Authenticated model catalog"].exists)
        let details = reopened.links["Conversation details"]
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        details.tap()
        XCTAssertTrue(reopened.staticTexts["Opened same-origin page"].waitForExistence(timeout: 8))
    }
}
