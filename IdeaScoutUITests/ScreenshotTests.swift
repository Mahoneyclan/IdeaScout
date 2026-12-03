// ScreenshotTests.swift
// Takes the App Store screenshots (owner, 17 Nov 2026; quick ideas for build 8, 3 Dec 2026) in sealed test mode with
// made-up sample data: a scan's quick ideas, an idea, what the web look-up found, Start building, Reimagine an app, and
// Support. It runs
// only when asked (environment IDEASCOUT_SCREENSHOTS=1, passed as TEST_RUNNER_IDEASCOUT_SCREENSHOTS=1 to xcodebuild),
// so normal test runs skip it. Each screenshot is attached to the test result, named for its order.

import XCTest

@MainActor
final class ScreenshotTests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["IDEASCOUT_SCREENSHOTS"] == "1", "screenshots only on request")
        continueAfterFailure = false
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func element(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func button(_ app: XCUIApplication, startingWith text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
    }

    private func tab(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        let inTabBar = app.tabBars.buttons[name]
        return inTabBar.exists ? inTabBar : app.buttons[name].firstMatch
    }

    /// Scans a typed area and confirms the cost pop-up (a repeat today asks too, with the same button).
    private func scan(_ app: XCUIApplication) {
        let box = app.textFields["areaBox"]
        XCTAssertTrue(box.waitForExistence(timeout: 10))
        box.tap()
        box.typeText("invoicing")
        app.buttons["scanButton"].tap()
        let confirm = button(app, startingWith: "Scan (")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
    }

    func testAppStoreScreenshots() {
        // Portrait on both: Apple accepts portrait 13" iPad screenshots, and captures taken in landscape come out sideways.
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        // US English, so prices read "$40" rather than "USD 40".
        app.launchArguments = ["-ui-testing", "-ui-skip-welcome", "-ui-screenshots", "-AppleLanguages", "(en-US)", "-AppleLocale", "en_US"]
        app.launch()

        // 1. A scan's quick ideas, with the web look-up's closest app (quick ideas; owner, 3 Dec 2026: build 8).
        scan(app)
        let idea = element(app, containing: "NudgeBill")
        XCTAssertTrue(idea.waitForExistence(timeout: 40))
        XCTAssertTrue(element(app, containing: "Closest app:").waitForExistence(timeout: 40))
        sleep(2)
        shot(app, "1-ideas")

        // 2. The idea: the problem, who it's for, the money and the build.
        for _ in 0..<4 where !idea.isHittable { app.swipeUp() }
        idea.tap()
        XCTAssertTrue(element(app, containing: "Problem it solves").waitForExistence(timeout: 10))
        sleep(1)
        shot(app, "2-idea")

        // 3. What the web look-up found, with links.
        let web = element(app, containing: "On the web")
        for _ in 0..<6 where !web.isHittable { app.swipeUp() }
        sleep(1)
        shot(app, "3-on-the-web")

        // 4. Start building: the first prompt, made by the scripted AI.
        button(app, startingWith: "Start building").tap()
        let make = button(app, startingWith: "Make build plan")
        XCTAssertTrue(make.waitForExistence(timeout: 10))
        make.tap()
        XCTAssertTrue(button(app, startingWith: "Share first prompt").waitForExistence(timeout: 20))
        sleep(1)
        shot(app, "4-start-building")
        // Back to the home page by restarting (the back button differs between iPhone and iPad layouts).
        app.terminate()
        app.launch()

        // 5. Reimagine an app: explained, with a way to reimagine it chosen.
        // Opened from "Recent apps" (test mode saves a sample run), so no typing is needed.
        let reimagine = app.buttons["Reimagine an app"].firstMatch
        XCTAssertTrue(reimagine.waitForExistence(timeout: 10))
        reimagine.tap()
        let recent = element(app, containing: "TaskTidy")
        XCTAssertTrue(recent.waitForExistence(timeout: 10))
        recent.tap()
        let direction = element(app, containing: "Share a weekly chore rota")
        for _ in 0..<6 where !direction.exists { app.swipeUp() }   // the list loads rows as they scroll in
        XCTAssertTrue(direction.waitForExistence(timeout: 10))
        direction.tap()
        sleep(1)
        shot(app, "5-reimagine")
        app.buttons["Close"].firstMatch.tap()

        // 6. Support IdeaScout, at the bottom of Settings.
        tab(app, "Settings").tap()
        let support = element(app, containing: "Small coffee")
        for _ in 0..<8 where !support.isHittable { app.swipeUp() }
        XCTAssertTrue(support.exists)
        sleep(1)
        shot(app, "6-support")
    }
}
