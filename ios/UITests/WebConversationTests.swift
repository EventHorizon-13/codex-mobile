import UIKit
import XCTest

final class WebConversationTests: XCTestCase {
    @MainActor
    func testOpensExistingWebHistoryAndUsesSelectedModel() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "--codex-ui-test-gateway"]
        app.launchEnvironment["CODEX_UI_TEST_GATEWAY"] = "1"
        app.launchArguments += ["-useNativeWorkspace", "YES"]
        app.launch()
        app.buttons["Manage Servers"].tap()
        app.buttons["Add Server"].tap()
        let address = app.textFields["server.address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap()
        address.typeText("http://localhost:49162")
        let token = app.secureTextFields["server.token"]
        token.tap()
        token.typeText("testenrollment")
        let save = app.buttons["Save"]
        save.tap()
        XCTAssertTrue(waitForGone(save), app.debugDescription)
        let serverBack = app.buttons["Back"]
        XCTAssertTrue(serverBack.waitForExistence(timeout: 5), app.debugDescription)
        serverBack.tap()

        let history = app.buttons["chat.history"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        XCTAssertTrue(history.isHittable, app.debugDescription)
        history.tap()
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
        app.buttons["composer.actions"].tap()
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
        app.buttons["composer.actions"].tap()
        app.buttons["composer.effort"].tap()
        let high = app.buttons["effort.high"]
        XCTAssertTrue(high.waitForExistence(timeout: 5), app.debugDescription)
        capture("04a-reasoning-control")
        high.tap()
        app.buttons["Return to Message"].tap()
        XCTAssertTrue(waitForGone(high))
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
        app.buttons["Back"].tap()
        XCTAssertTrue(app.buttons["settings.theme"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Back"].tap()

        XCTAssertTrue(app.staticTexts["Selected model: go:model-b"].waitForExistence(timeout: 5))
        capture("05-dark-conversation")
        history.tap()
        XCTAssertTrue(app.buttons["thread.test-web-thread"].waitForExistence(timeout: 5), app.debugDescription)
        capture("06-dark-history")
        app.buttons["history.close"].tap()
        composer.tap()
        XCTAssertTrue(app.buttons["Dictate Message"].isHittable)
        capture("07-dark-expanded-composer")
        app.buttons["composer.actions"].tap()
        app.buttons["composer.effort"].tap()
        XCTAssertTrue(high.waitForExistence(timeout: 5))
        capture("08-dark-reasoning-control")
        app.buttons["Return to Message"].tap()
        app.buttons["composer.actions"].tap()
        app.buttons["Context Usage"].tap()
        XCTAssertTrue(app.staticTexts["85%"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        app.buttons["composer.actions"].tap()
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
    func testDisconnectedNativeScreenDoesNotRenderChatGlass() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-theme", "light", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                                "-useNativeWorkspace", "YES", "-lastCodexServer", ""]
        app.launch()
        let action = app.buttons["Manage Servers"]
        waitForActionable(action)
        XCTAssertFalse(app.buttons["chat.history"].exists, "A disconnected screen must not overlay a glass chat toolbar on its setup CTA")
        XCTAssertGreaterThan(action.frame.minY, app.frame.minY + 180)
        XCTAssertLessThan(action.frame.maxY, app.frame.maxY - 44)
        capture("iphone-offline")
    }

    @MainActor
    func testPhoneConversationAndComposer() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = openFixture()
        let history = app.buttons["chat.history"].firstMatch
        waitForActionable(history, timeout: 50, diagnostic: "iphone-connection-failure")
        history.tap()
        let row = app.buttons["thread.test-web-thread"]
        waitForActionable(row)
        let home = app.buttons["history.close"]
        waitForActionable(home)
        capture("iphone-history")
        let new = app.buttons["history.new"].firstMatch
        waitForActionable(new)
        for item in [home, row, new, app.buttons["history.search"], app.buttons["settings.open"]] {
            XCTAssertTrue(item.isHittable, item.identifier)
            XCTAssertGreaterThanOrEqual(item.frame.minX, app.frame.minX + 6, "The drawer clips \(item.identifier) on the left")
            XCTAssertLessThanOrEqual(item.frame.maxX, app.frame.maxX - 6, "The drawer clips \(item.identifier) on the right")
        }
        tap(app.buttons["settings.open"])
        let theme = app.descendants(matching: .any)["settings.theme"].firstMatch
        waitForActionable(theme)
        XCTAssertTrue(app.staticTexts["Mock"].waitForExistence(timeout: 5))
        capture("iphone-settings")
        tap(app.buttons["page.back"])
        XCTAssertTrue(waitForGone(theme))
        waitForActionable(history, diagnostic: "iphone-connection-failure")

        history.tap()
        waitForActionable(row)
        waitForActionable(home)
        home.tap()
        guard waitForGone(home, timeout: 12) else {
            capture("iphone-connection-failure")
            return XCTFail("The first close action left the drawer on screen")
        }
        waitForActionable(history, diagnostic: "iphone-connection-failure")
        // Reopen by direct touch as well, not just by querying its AX frame.
        history.tap()
        waitForActionable(home, diagnostic: "iphone-connection-failure")
        home.tap()
        XCTAssertTrue(waitForGone(home))
        waitForActionable(history, diagnostic: "iphone-connection-failure")
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.45))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.76, dy: 0.45))
        start.press(forDuration: 0.04, thenDragTo: end)
        waitForActionable(row)
        XCTAssertGreaterThanOrEqual(row.frame.minX, app.frame.minX + 6)
        row.tap()
        let composer = verifyConversation(app)
        XCTAssertLessThan(app.frame.width, app.frame.height)
        XCTAssertTrue(history.isHittable)
        XCTAssertTrue(app.descendants(matching: .any)["chat.options"].firstMatch.isHittable)
        XCTAssertTrue(app.descendants(matching: .any)["composer.actions"].firstMatch.isHittable)
        capture("iphone-conversation")

        // Scroll up a little so the jump button and the glass blur over
        // transcript text are both exercised on the phone.
        let dragStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.52))
        let dragEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.68))
        dragStart.press(forDuration: 0.05, thenDragTo: dragEnd)
        let jump = app.buttons["chat.scroll-bottom"]
        waitForActionable(jump)
        capture("iphone-conversation-scrolled")
        jump.tap()
        XCTAssertTrue(waitForGone(jump))

        // Empty landing screens can't show whether the transcript actually
        // blurs through the drawer. Capture the drawer over readable content.
        history.tap()
        waitForActionable(home)
        capture("iphone-history-over-conversation")
        home.tap()

        waitForActionable(composer, diagnostic: "iphone-connection-failure")
        composer.tap()
        dismissKeyboardIntroduction(in: app)
        composer.typeText("Add a test for whitespace.")
        let send = app.buttons["composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 6))
        XCTAssertTrue(send.isHittable && send.isEnabled)
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "Expected the software keyboard")
        XCTAssertLessThanOrEqual(send.frame.maxY, keyboard.frame.minY + 2, "Keyboard obscures Send")
        XCTAssertLessThanOrEqual(composer.frame.maxY, keyboard.frame.minY + 2, "Keyboard obscures the draft")
        capture("iphone-composer")
        XCTAssertTrue(button(app, "语音输入", "Dictate Message").isHittable)
        let add = app.descendants(matching: .any)["composer.actions"].firstMatch
        tap(add)
        XCTAssertTrue(app.buttons["composer.photos"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["composer.files"].isHittable)
        capture("iphone-attachments")
        // Tap the transcript, outside the menu, to dismiss without opening
        // system Photos or sending any real file.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.28)).tap()
        XCTAssertTrue(waitForGone(app.buttons["composer.photos"]))
        waitForActionable(send)
        tap(add)
        tap(app.buttons["composer.models"])
        tap(app.buttons["Mock B"])
        let done = button(app, "完成", "Done")
        tap(done)
        XCTAssertTrue(waitForGone(done))
        waitForActionable(add)
        tap(add)
        tap(app.buttons["composer.effort"])
        waitForActionable(app.buttons["effort.high"])
        tap(app.buttons["effort.high"])
        let returnToMessage = app.buttons["Return to Message"]
        tap(returnToMessage)
        XCTAssertTrue(waitForGone(returnToMessage))
        if !send.isHittable { composer.tap() }
        waitForActionable(send)
        send.tap()
        let reply = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Selected model: go:model-b")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 12), "Expected the explicit model override to reach the mock gateway")
        let reasoning = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Reasoning: high")).firstMatch
        XCTAssertTrue(reasoning.waitForExistence(timeout: 5), "Expected the selected reasoning effort to reach the mock gateway")
        let input = app.descendants(matching: .any)["composer.message"].firstMatch
        tap(input)
        // Confirm the input is focused in the reopened composer (a single
        // tap can otherwise still be consumed by the previous transition).
        input.typeText("Local test draft")
        tap(add)
        let permissions = app.descendants(matching: .any)["composer.permissions"].firstMatch
        tap(permissions)
        XCTAssertTrue(app.staticTexts["workspaceWrite"].waitForExistence(timeout: 5))
        capture("iphone-permissions")
    }

    @MainActor
    func testRepeatedHistoryScreenTouches() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = openFixture()
        let history = app.buttons["chat.history"].firstMatch
        waitForActionable(history, timeout: 45, diagnostic: "iphone-connection-failure")

        // Record the known-good visible target before opening the overlay.
        // Send the same real screen touch on each attempt, independent of
        // whether XCTest can resolve the glass hierarchy's AX hit point.
        let target = history.frame
        let bounds = app.frame
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let touch = origin.withOffset(CGVector(dx: target.midX - bounds.minX,
                                               dy: target.midY - bounds.minY))
        let close = app.buttons["history.close"]
        let row = app.buttons["thread.test-web-thread"]
        for attempt in 1...3 {
            print("DRAWER_TOUCH attempt=\(attempt) axHittableBefore=\(history.isHittable)")
            touch.tap()
            guard row.waitForExistence(timeout: 10), close.isHittable else {
                capture("iphone-connection-failure")
                return XCTFail("Physical screen tap \(attempt) did not reveal the history row")
            }
            if attempt < 3 {
                close.tap()
                let closed = XCTNSPredicateExpectation(
                    predicate: NSPredicate(format: "exists == false"), object: close)
                guard XCTWaiter.wait(for: [closed], timeout: 10) == .completed else {
                    capture("iphone-connection-failure")
                    return XCTFail("Drawer did not close after physical screen tap \(attempt)")
                }
            }
        }
        row.tap()
        _ = verifyConversation(app)
        capture("iphone-touch-history")
    }

    @MainActor
    func testPadSplitConversation() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = openFixture()
        XCTAssertGreaterThan(app.frame.width, app.frame.height, "Run on a landscape iPad")
        // Let the transport publish the connected workspace before asking
        // XCTest to resolve hittability repeatedly throughout the split view.
        let chrome = app.buttons["chat.history"].firstMatch
        guard chrome.waitForExistence(timeout: 30) else {
            capture("ipad-connection-failure")
            return XCTFail("The tablet did not publish its connected workspace")
        }
        let row = app.buttons["thread.test-web-thread"]
        guard row.waitForExistence(timeout: 50) else {
            capture("ipad-connection-failure")
            return XCTFail("Connected tablet did not receive its first history row")
        }
        waitForActionable(row, timeout: 15, diagnostic: "ipad-connection-failure")
        row.tap()
        let composer = verifyConversation(app)
        XCTAssertTrue(row.isHittable, "The selected thread must stay visible beside its conversation")
        XCTAssertLessThanOrEqual(row.frame.maxX, composer.frame.minX, "History must not overlap chat")
        XCTAssertGreaterThan(composer.frame.width, 300)
        capture("ipad-split")
    }

    @MainActor
    private func openFixture() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-theme", "system", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                                "--codex-ui-test-gateway", "--codex-visual-review"]
        app.launchEnvironment["CODEX_UI_TEST_GATEWAY"] = "1"
        app.launchEnvironment["CODEX_VISUAL_REVIEW"] = "1"
        app.launchArguments += ["-useNativeWorkspace", "YES"]
        app.launch()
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
        waitForActionable(element)
        element.tap()
    }

    @MainActor
    private func waitForGone(_ element: XCUIElement, timeout: TimeInterval = 12) -> Bool {
        let gone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter.wait(for: [gone], timeout: timeout) == .completed
    }

    @MainActor
    private func waitForActionable(_ element: XCUIElement, timeout: TimeInterval = 15, diagnostic: String? = nil) {
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND hittable == true AND enabled == true"),
            object: element)
        let result = XCTWaiter.wait(for: [ready], timeout: timeout)
        if result != .completed, let diagnostic { capture(diagnostic) }
        if result != .completed {
            print("Review control exists=\(element.exists), enabled=\(element.exists && element.isEnabled), hittable=\(element.exists && element.isHittable)")
        }
        XCTAssertEqual(result, .completed, "Missing actionable element: \(element)")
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
