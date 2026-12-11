import XCTest

final class WebConversationTests: XCTestCase {
    @MainActor
    func testOpensExistingWebHistoryAndUsesSelectedModel() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["CODEX_UI_TEST_GATEWAY"] = "1"
        app.launch()
        app.buttons["Manage Servers"].tap()
        app.buttons["Add Server"].tap()
        let address = app.textFields["server.address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap()
        address.typeText("http://localhost:49162")
        let token = app.secureTextFields["server.token"]
        token.tap()
        token.typeText("test-enrollment")
        app.buttons["Save"].tap()
        app.buttons["Done"].tap()

        let history = app.buttons["Conversations"]
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        history.tap()
        let thread = app.buttons["thread.test-web-thread"]
        XCTAssertTrue(thread.waitForExistence(timeout: 10))
        thread.tap()
        XCTAssertTrue(app.staticTexts["Final paragraph from the previous reply."].waitForExistence(timeout: 10))
        let earlier = app.buttons["history.load-earlier"]
        XCTAssertTrue(earlier.exists)
        if !earlier.isHittable { app.scrollViews.firstMatch.swipeDown() }
        earlier.tap()
        XCTAssertTrue(app.staticTexts["Earlier message from Web."].waitForExistence(timeout: 10))

        let models = app.buttons["composer.models"]
        XCTAssertTrue(models.waitForExistence(timeout: 5))
        models.tap()
        let secondModel = app.buttons["Model B"]
        XCTAssertTrue(secondModel.waitForExistence(timeout: 10))
        secondModel.tap()
        app.buttons["Done"].tap()
        let composer = app.descendants(matching: .any)["composer.message"].firstMatch
        composer.tap()
        composer.typeText("Use the selected model")
        app.buttons["composer.send"].tap()
        XCTAssertTrue(app.staticTexts["Selected model: go:model-b"].waitForExistence(timeout: 10))
    }
}
