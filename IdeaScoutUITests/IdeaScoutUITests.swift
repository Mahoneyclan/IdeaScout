// IdeaScoutUITests.swift
// The few screen tests run before a release (owner, 16 Nov 2026: unit tests cover the logic; screens are checked
// by hand from the release list): first launch with consent, the main action (a refresh, the idea with its
// principles and price cap, and a second refresh asking first), and "Delete all my data". The app runs in its sealed
// test mode (TestMode.swift): in-memory database, separate settings and Keychain, fake sources and a scripted AI.
// So these tests never touch the owner's real data, never use the network and never spend money.

import XCTest

@MainActor
final class IdeaScoutUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    /// Launches the app in test mode with extra arguments.
    private func launch(_ arguments: String...) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing"] + arguments
        app.launch()
        return app
    }

    /// Any element whose label contains `text` (SwiftUI merges a NavigationLink's texts into one button label).
    private func element(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// A tab: in the tab bar on iPhone; on iPad the tabs sit at the top (or in the sidebar) as plain buttons.
    private func tab(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        let inTabBar = app.tabBars.buttons[name]
        return inTabBar.exists ? inTabBar : app.buttons[name].firstMatch
    }

    private func button(_ app: XCUIApplication, startingWith text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
    }


    /// First launch: welcome pages (including the user's area and tool, and guided key setup), then the consent screen
    /// before any data goes to a cloud AI.
    func testWelcomeAsksForConsentThenOpensTheApp() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["Welcome to IdeaScout"].waitForExistence(timeout: 10))
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.navigationBars["About you"].waitForExistence(timeout: 5), "should ask about the user's area and tool")
        app.buttons["Continue"].tap()
        XCTAssertTrue(element(app, containing: "Paste it here").waitForExistence(timeout: 5), "key setup should be guided")
        app.buttons["Done"].tap()
        let anyway = app.buttons["Continue anyway"]
        if anyway.waitForExistence(timeout: 3) { anyway.tap() }   // no key saved in test mode: it says what that means
        XCTAssertTrue(app.buttons["Agree"].waitForExistence(timeout: 5), "consent screen should appear")
        XCTAssertTrue(element(app, containing: "confidential").exists, "confidential-data warning should show")
        app.buttons["Agree"].tap()
        XCTAssertTrue(app.navigationBars["Ideas"].waitForExistence(timeout: 10))
    }

    /// The main action: typing an area in the home's search box and tapping the magnifying glass asks first in a
    /// pop-up (it costs money), then opens the scan's results page with its idea; the idea's screen lists the
    /// principles, the competitor and how the price compares with the 25% cap. Saving the area makes it a tile on the
    /// home; tapping it scans at once, except that a second scan of the same area today asks first (owner, 29 Nov 2026:
    /// "No, scan at once"; "pop-up for repeats only"; Google-style home, 30 Nov 2026).
    func testScanShowsTheIdeaAndASecondScanAsksFirst() {
        let app = launch("-ui-skip-welcome")
        let box = app.textFields["areaBox"]
        XCTAssertTrue(box.waitForExistence(timeout: 10))
        box.tap()
        box.typeText("invoicing")
        app.buttons["scanButton"].tap()
        XCTAssertTrue(element(app, containing: "Takes a few minutes").waitForExistence(timeout: 5), "a typed scan asks first")
        button(app, startingWith: "Scan (").tap()
        XCTAssertTrue(element(app, containing: "complaints and trends").waitForExistence(timeout: 20), "the scan should finish")
        let idea = element(app, containing: "NudgeBill")
        for _ in 0..<4 where !idea.isHittable { app.swipeUp() }
        XCTAssertTrue(idea.waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, containing: "Undercuts DunningDesk").exists, "the card should say which competitor it undercuts")
        idea.tap()
        let payback = element(app, containing: "Sales cover the build cost")
        for _ in 0..<5 where !payback.exists { app.swipeUp() }
        XCTAssertTrue(payback.exists, "the principles should be listed")
        let cap = element(app, containing: "the cap is 25%")
        for _ in 0..<3 where !cap.exists { app.swipeUp() }
        XCTAssertTrue(cap.exists, "the price should be compared with the 25% cap")
        app.navigationBars.buttons.firstMatch.tap()
        let save = button(app, startingWith: "Save invoicing")
        for _ in 0..<4 where !save.isHittable { app.swipeDown() }
        save.tap()
        app.navigationBars.buttons.firstMatch.tap()   // back to the home page
        let area = app.buttons["Scan invoicing"]
        XCTAssertTrue(area.waitForExistence(timeout: 5), "the saved area should appear as a tile on the home page")
        area.tap()
        XCTAssertTrue(element(app, containing: "again today?").waitForExistence(timeout: 5), "a repeat scan asks first")
        app.alerts.buttons["Cancel"].tap()
    }

    /// "Delete all my data" asks first, then returns to the welcome screens.
    func testDeleteAllMyDataReturnsToWelcome() {
        let app = launch("-ui-skip-welcome")
        tab(app, "Settings").tap()
        let about = element(app, containing: "About & privacy")
        for _ in 0..<6 where !about.isHittable { app.swipeUp() }
        about.tap()
        XCTAssertTrue(app.navigationBars["About"].waitForExistence(timeout: 5), "About screen should open")
        let delete = app.buttons["Delete all my data"]
        for _ in 0..<8 where !(delete.exists && delete.isHittable) { app.swipeUp() }
        delete.tap()
        let confirm = app.buttons["Delete everything"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "should ask before deleting")
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Welcome to IdeaScout"].waitForExistence(timeout: 10))
    }
}
