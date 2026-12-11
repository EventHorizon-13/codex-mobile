import XCTest

final class WebConversationTests: XCTestCase {
    @MainActor
    func testOpensExistingWebHistoryAndUsesSelectedModel() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "--codex-ui-test-gateway"]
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
        let save = app.buttons["Save"]
        save.tap()
        XCTAssertTrue(waitForGone(save), app.debugDescription)
        app.buttons["Done"].tap()

        let history = app.buttons["chat.history"]
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        XCTAssertTrue(history.isHittable, app.debugDescription)
        history.tap()
        let closeHistory = app.buttons["Close History"]
        XCTAssertTrue(closeHistory.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertLessThan(closeHistory.frame.maxX, app.frame.maxX - 8)
        let thread = app.buttons["thread.test-web-thread"]
        XCTAssertTrue(thread.waitForExistence(timeout: 15), app.debugDescription)
        capture("01-history-drawer")
        thread.tap()
        XCTAssertTrue(app.staticTexts["Final paragraph from the previous reply."].waitForExistence(timeout: 10))
        capture("02-existing-conversation")
        if !app.buttons["history.load-earlier"].isHittable { app.scrollViews.firstMatch.swipeDown() }
        let earlier = app.buttons["history.load-earlier"]
        XCTAssertTrue(earlier.isHittable, app.debugDescription)
        earlier.tap()
        let older = app.staticTexts["Earlier message from Web."]
        if !older.isHittable { app.scrollViews.firstMatch.swipeDown() }
        XCTAssertTrue(older.waitForExistence(timeout: 8), app.debugDescription)

        let composer = app.descendants(matching: .any)["composer.message"].firstMatch
        composer.tap()
        app.buttons["composer.effort"].tap()
        let models = app.buttons["composer.models"]
        XCTAssertTrue(models.waitForExistence(timeout: 5))
        models.tap()
        let secondModel = app.buttons["Model B"]
        XCTAssertTrue(secondModel.waitForExistence(timeout: 10))
        capture("03-model-picker")
        secondModel.tap()
        app.buttons["Done"].tap()
        composer.tap()
        composer.typeText("Use the selected model")
        let keyboardIntroduction = app.buttons["Continue"]
        if keyboardIntroduction.waitForExistence(timeout: 2) {
            keyboardIntroduction.tap()
        }
        capture("04-expanded-composer")
        let effort = app.buttons["composer.effort"]
        effort.tap()
        let high = app.buttons["effort.high"]
        XCTAssertTrue(high.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        capture("04a-reasoning-control")
        high.tap()
        app.buttons["Return to Message"].tap()
        XCTAssertTrue(effort.waitForExistence(timeout: 5))
        app.buttons["composer.send"].tap()
        XCTAssertTrue(app.staticTexts["Selected model: go:model-b"].waitForExistence(timeout: 10), app.debugDescription)

        XCTAssertTrue(app.staticTexts["Reasoning: high"].waitForExistence(timeout: 5))
        history.tap()
        let settings = app.buttons["settings.open"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5), app.debugDescription)
        settings.tap()
        let theme = app.descendants(matching: .any)["settings.theme"].firstMatch
        XCTAssertTrue(theme.waitForExistence(timeout: 5))
        theme.tap()
        app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "theme.dark", "Dark")).firstMatch.tap()
        app.buttons["Done"].tap()

        XCTAssertTrue(app.staticTexts["Selected model: go:model-b"].waitForExistence(timeout: 5))
        capture("05-dark-conversation")
        history.tap()
        XCTAssertTrue(closeHistory.waitForExistence(timeout: 5))
        capture("06-dark-history")
        closeHistory.tap()
        composer.tap()
        XCTAssertTrue(app.buttons["Dictate Message"].isHittable)
        capture("07-dark-expanded-composer")
        effort.tap()
        XCTAssertTrue(high.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        capture("08-dark-reasoning-control")
        app.buttons["Return to Message"].tap()
        app.buttons["Context Usage"].tap()
        XCTAssertTrue(app.staticTexts["85%"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        composer.tap()
        app.buttons["Execution Permissions"].tap()
        XCTAssertTrue(app.staticTexts["workspaceWrite"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func waitForGone(_ element: XCUIElement) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter.wait(for: [gone], timeout: 5) == .completed
    }

    @MainActor
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
