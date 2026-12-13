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
    func testNativeEnrollmentPrefillsConfirmedHostAndOpensChat() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                                "--codex-web-shell-test", "--codex-ui-test-gateway", "-useNativeWorkspace", "NO"]
        app.launchEnvironment["CODEX_UI_TEST_GATEWAY"] = "1"
        app.launchEnvironment["CODEX_WEB_TEST_SUITE"] = UUID().uuidString
        app.launch()
        let endpoint = "http://localhost:49162"
        let address = app.textFields["web.address"]
        XCTAssertTrue(address.waitForExistence(timeout: 8))
        address.tap()
        address.typeText(endpoint)
        app.buttons["web.native"].tap()
        let nativeAddress = app.textFields["server.address"]
        XCTAssertTrue(nativeAddress.waitForExistence(timeout: 8))
        XCTAssertEqual(nativeAddress.value as? String, endpoint + "/")
        let token = app.secureTextFields["server.token"]
        XCTAssertTrue(token.exists)
        token.tap()
        let fixtureCode = "testenrollment"
        token.typeText(fixtureCode)
        XCTAssertEqual((token.value as? String)?.count, fixtureCode.count, "The secure field must receive the complete fixture code")
        app.buttons["Save"].tap()
        let history = app.buttons["chat.history"].firstMatch
        guard history.waitForExistence(timeout: 50) else {
            let shot = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation,
                                     uniformTypeIdentifier: "public.png")
            shot.name = "iphone-native-enrollment-failure.png"
            shot.lifetime = .keepAlways
            add(shot)
            let notice = app.staticTexts["connection.notice"]
            let detail = notice.exists ? notice.label : "no connection notice"
            return XCTFail("Native connection did not reach its chat shell: \(detail)")
        }
        XCTAssertFalse(app.webViews.firstMatch.exists, "Native chat must not be the Web surface")
        XCTAssertFalse(app.buttons["Manage Servers"].exists)
        history.tap()
        XCTAssertTrue(app.buttons["thread.test-web-thread"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testWebLaunchAndPairedRelaunch() {
        continueAfterFailure = false
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                                "--codex-web-shell-test", "-useNativeWorkspace", "NO"]
        app.launchEnvironment["CODEX_UI_TEST_GATEWAY"] = "1"
        app.launchEnvironment["CODEX_WEB_TEST_SUITE"] = UUID().uuidString
        app.launch()
        let address = app.textFields["web.address"]
        guard address.waitForExistence(timeout: 6), !app.webViews.firstMatch.exists else {
            return failedStage("fresh-install", app)
        }
        address.tap()
        let endpoint = "http://localhost:49162"
        address.typeText(endpoint)
        let open = app.buttons["web.open"]
        guard address.value as? String == endpoint, open.isEnabled, open.isHittable else {
            return failedStage("confirm-address", app)
        }
        open.tap()
        let web = app.webViews.firstMatch
        guard shellLoaded(app, stage: "first-load") else { return }
        let pair = web.buttons["Pair this browser"]
        guard web.staticTexts["No stored session"].waitForExistence(timeout: 10),
              pair.exists, pair.isEnabled, pair.isHittable else {
            return failedStage("first-health", app)
        }
        pair.tap()
        let draft = web.textFields["Draft"]
        // WebKit can report a frame before the ready-state accessibility
        // update is fully linked to the native click target.
        if !draft.waitForExistence(timeout: 4),
           web.staticTexts["No stored session"].exists, pair.isEnabled, pair.isHittable {
            pair.tap()
        }
        guard draft.waitForExistence(timeout: 10), web.staticTexts["Authenticated model catalog"].exists else {
            return failedStage("first-catalog", app)
        }
        draft.tap()
        draft.typeText("hello")
        XCTAssertTrue(draft.isHittable)
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertEqual(draft.value as? String, "hello")
        XCUIDevice.shared.orientation = .portrait
        // Exercise a normal background-then-cold-open life cycle. An
        // immediate hard stop tests a different WebKit durability contract.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 4) ||
                      app.state == .runningBackgroundSuspended)
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 6))
        // Simulate a Build 15 upgrade with a saved Web session but no saved
        // native connection. The stale mode must not open a setup dead end.
        if let index = app.launchArguments.firstIndex(of: "-useNativeWorkspace") {
            app.launchArguments[index + 1] = "YES"
        }
        app.launchArguments += ["-lastCodexServer", "00000000-0000-0000-0000-000000000000"]
        app.launch()
        // Never carry a WebKit accessibility subtree across process lifetimes.
        let reopened = app.webViews.firstMatch
        guard shellLoaded(app, stage: "restored-load") else { return }
        guard reopened.textFields["Draft"].waitForExistence(timeout: 10),
              !reopened.buttons["Pair this browser"].exists,
              reopened.staticTexts["Authenticated model catalog"].exists else {
            return failedStage("restored-catalog", app)
        }
        let history = reopened.buttons["Open browser history"]
        XCTAssertTrue(history.waitForExistence(timeout: 8) && history.isHittable)
        history.tap()
        guard reopened.staticTexts["App glass stylesheet active"].waitForExistence(timeout: 8) else {
            return failedStage("restored-web-drawer-style", app)
        }
        let evidence = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation,
                                     uniformTypeIdentifier: "public.png")
        evidence.name = "iphone-web-drawer.png"
        evidence.lifetime = .keepAlways
        add(evidence)
        reopened.buttons["Close browser history"].tap()
        let details = reopened.links["Conversation details"]
        guard details.waitForExistence(timeout: 5), details.isHittable else {
            return failedStage("details-link", app)
        }
        details.tap()
        guard reopened.staticTexts["Opened same-origin page"].waitForExistence(timeout: 8) else {
            return failedStage("same-origin-popup", app)
        }
    }

    @MainActor
    private func shellLoaded(_ app: XCUIApplication, stage: String) -> Bool {
        // WebKit cold launch has the same navigation budget as HostedChat.
        // Do not charge that time to the independent in-page health handshake.
        let web = app.webViews.firstMatch
        guard web.staticTexts["Public Web shell"].waitForExistence(timeout: 35),
              !app.textFields["web.address"].exists else {
            failedStage(stage, app)
            return false
        }
        return true
    }

    @MainActor
    private func failedStage(_ stage: String, _ app: XCUIApplication) {
        let web = app.webViews.firstMatch
        let states = ["Waiting for browser script", "Checking browser session", "Checking device storage",
                      "Missing device storage", "Missing session cookie", "Device storage unavailable",
                      "No stored session", "Pairing browser", "Enrollment failed", "Checking model catalog",
                      "Session not authorized", "Authenticated model catalog", "WebSocket failed",
                      "Invalid catalog", "Browser check failed"]
        let phase = states.first { web.staticTexts[$0].exists } ?? "no fixture state"
        let pair = web.buttons["Pair this browser"]
        let facts = [
            "setup=\(app.textFields["web.address"].exists)",
            "web=\(web.exists)",
            "loadFailure=\(app.staticTexts["Couldn’t open the website"].exists)",
            "blocked=\(app.staticTexts["Navigation blocked"].exists)",
            "shell=\(web.staticTexts["Public Web shell"].exists)",
            "pairVisible=\(pair.exists)",
            "pairEnabled=\(pair.exists && pair.isEnabled)",
            "draftVisible=\(web.textFields["Draft"].exists)"
        ].joined(separator: ", ")
        // Only allowlisted phases and flags. Do not dump credentials, page text,
        // device identifiers, drafts, or URL values into CI logs or attachments.
        let summary = "WEB_STAGE \(stage): \(facts), phase=\(phase)"
        let evidence = XCTAttachment(string: summary)
        evidence.name = "web-fixture-" + stage
        evidence.lifetime = .keepAlways
        add(evidence)
        let snapshot = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation,
                                     uniformTypeIdentifier: "public.png")
        snapshot.name = "iphone-web-failure.png"
        snapshot.lifetime = .keepAlways
        add(snapshot)
        XCTFail(summary)
    }
}
