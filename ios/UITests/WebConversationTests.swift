import UIKit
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
        app.buttons["server.done"].tap()

        let history = app.buttons["chat.history"].firstMatch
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

// Focused checks on disposable simulators. No real host, model or user message.
final class VisualReviewTests: XCTestCase {
    @MainActor
    func testPhoneConversationAndComposer() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = openFixture()
        let history = app.buttons["chat.history"].firstMatch
        tap(history)
        let row = app.buttons["thread.test-web-thread"]
        XCTAssertTrue(row.waitForExistence(timeout: 12))
        XCTAssertTrue(row.isHittable)
        capture("iphone-history")
        tap(row)
        let composer = verifyConversation(app)
        XCTAssertLessThan(app.frame.width, app.frame.height)
        XCTAssertTrue(history.isHittable)
        XCTAssertTrue(app.descendants(matching: .any)["chat.options"].firstMatch.isHittable)
        XCTAssertTrue(app.descendants(matching: .any)["composer.actions"].firstMatch.isHittable)
        capture("iphone-conversation")

        tap(composer)
        dismissKeyboardIntroduction(in: app)
        composer.typeText("Add a test for whitespace.")
        let send = app.buttons["composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 6))
        XCTAssertTrue(send.isHittable && send.isEnabled)
        XCTAssertTrue(app.buttons["composer.effort"].isHittable)
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "Expected the software keyboard")
        XCTAssertLessThanOrEqual(send.frame.maxY, keyboard.frame.minY + 2, "Keyboard obscures Send")
        XCTAssertLessThanOrEqual(composer.frame.maxY, keyboard.frame.minY + 2, "Keyboard obscures the draft")
        capture("iphone-composer")
    }

    @MainActor
    func testPadSplitConversation() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = openFixture()
        XCTAssertGreaterThan(app.frame.width, app.frame.height, "Run on a landscape iPad")
        let row = app.buttons["thread.test-web-thread"]
        tap(row)
        let composer = verifyConversation(app)
        XCTAssertTrue(row.isHittable, "The selected thread must stay visible beside its conversation")
        XCTAssertLessThanOrEqual(row.frame.maxX, composer.frame.minX, "History must not overlap chat")
        XCTAssertGreaterThan(composer.frame.width, 300)
        capture("ipad-split")
    }

    @MainActor
    private func openFixture() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-theme", "dark", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "--codex-ui-test-gateway"]
        app.launchEnvironment["CODEX_UI_TEST_GATEWAY"] = "1"
        app.launch()
        tap(button(app, "管理服务器", "Manage Servers"))
        tap(button(app, "添加服务器", "Add Server"))
        let address = app.textFields["server.address"]
        tap(address)
        dismissKeyboardIntroduction(in: app)
        address.typeText("http://localhost:49162")
        let token = app.secureTextFields["server.token"]
        tap(token)
        token.typeText("test-enrollment")
        let save = button(app, "保存", "Save")
        tap(save)
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: save)
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 8), .completed)
        // The keyboard also exposes a localized Done. Target the server sheet only.
        let finish = app.buttons["server.done"].firstMatch
        tap(finish)
        // During a nested-sheet transition XCTest can report a hittable
        // toolbar item and still drop its tap. Retry only that same button.
        let gone = NSPredicate(format: "exists == false")
        let closing = XCTNSPredicateExpectation(predicate: gone, object: finish)
        if XCTWaiter.wait(for: [closing], timeout: 4) != .completed && finish.exists {
            tap(finish)
            let dismissed = XCTNSPredicateExpectation(predicate: gone, object: finish)
            XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 8), .completed)
        }
        return app
    }

    @MainActor
    private func verifyConversation(_ app: XCUIApplication) -> XCUIElement {
        let last = app.staticTexts["例如搜索 cafe 也能匹配 Café。"]
        XCTAssertTrue(last.waitForExistence(timeout: 15))
        XCTAssertTrue(last.isHittable, "The last paragraph must be visible above the input")
        let composer = app.descendants(matching: .any)["composer.message"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        XCTAssertTrue(composer.isHittable)
        XCTAssertLessThanOrEqual(last.frame.maxY, composer.frame.minY)
        return composer
    }

    @MainActor
    private func button(_ app: XCUIApplication, _ zh: String, _ en: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@ OR label == %@", zh, en)).firstMatch
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND hittable == true AND enabled == true"),
            object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed, "Missing actionable element: \(element)")
        element.tap()
    }

    @MainActor
    private func dismissKeyboardIntroduction(in app: XCUIApplication) {
        let proceed = button(app, "继续", "Continue")
        if proceed.waitForExistence(timeout: 2), proceed.isHittable { proceed.tap() }
    }

    @MainActor
    private func capture(_ name: String) {
        let shot = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation,
                                 uniformTypeIdentifier: "public.png")
        shot.name = name + ".png"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
