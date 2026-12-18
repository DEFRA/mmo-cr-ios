//
//  TabBarUITests.swift
//  record-catchUITests
//
//  Journey tests for the root TabView (see ADR-0006, amended 2026-12): tab switching, tab-bar
//  visibility (now visible throughout, including during the "Create a catch record" journey),
//  the Home tab always returning to the Home screen, and the in-progress record surviving a tab
//  switch as a draft.
//

import XCTest

final class TabBarUITests: XCTestCase {

    // NOTE: SwiftUI's `.tabItem { Label(...).accessibilityIdentifier(...) }` does not reliably
    // propagate the custom identifier onto the underlying `UITabBarButton` at the OS level, so
    // tab items are located by their (English, via `-uiTestResetLanguage`) localised label text
    // via `app.tabBars.buttons[...]` instead -- the same stable pattern XCUITest itself uses for
    // system tab bars. The `TabBar.home`/`.notifications`/`.settings` accessibility identifiers
    // are still set in `RootTabView` for VoiceOver/other tooling, but are not relied on here.
    private enum ID {
        static let createRecord = "Home.createRecordButton"
        static let selectVesselGroup = "CatchRecord.selectVessel.radioGroup"
        static let vesselAchilles = "CatchRecord.selectVessel.option.achilles"
        static let tripGroup = "CatchRecord.tripToday.radioGroup"
        static let firstRowDate = "Home.table.row.0.date"
    }

    private enum TabLabel {
        static let home = "Home"
        static let notifications = "Notifications"
        static let settings = "Your settings"
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-uiTestResetLanguage", "-uiTestTabBar"]
        app.forwardReferenceDataAPIToken()
        app.launch()
        return app
    }

    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func tabButton(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.tabBars.buttons[label]
    }

    @MainActor
    func test_tabBar_visibleOnHome_andSwitchesTabs() {
        let app = launch()

        XCTAssertTrue(tabButton(app, TabLabel.home).waitForExistence(timeout: 5))
        XCTAssertTrue(tabButton(app, TabLabel.notifications).exists)
        XCTAssertTrue(tabButton(app, TabLabel.settings).exists)

        // Home content is visible by default.
        XCTAssertTrue(element(app, ID.createRecord).exists)

        tabButton(app, TabLabel.notifications).tap()
        XCTAssertTrue(tabButton(app, TabLabel.home).exists, "Tab bar should remain visible on Notifications")
        XCTAssertTrue(tabButton(app, TabLabel.notifications).exists)
        XCTAssertTrue(tabButton(app, TabLabel.settings).exists)

        tabButton(app, TabLabel.settings).tap()
        XCTAssertTrue(tabButton(app, TabLabel.home).exists, "Tab bar should remain visible on Settings")

        tabButton(app, TabLabel.home).tap()
        XCTAssertTrue(element(app, ID.createRecord).waitForExistence(timeout: 5), "Should return to Home content")
    }

    @MainActor
    func test_tabBar_staysVisible_throughoutJourney() {
        let app = launch()

        let createRecord = element(app, ID.createRecord)
        XCTAssertTrue(createRecord.waitForExistence(timeout: 5))
        XCTAssertTrue(tabButton(app, TabLabel.home).isHittable, "Tab bar should be visible on Home")

        createRecord.tap()

        let selectVesselGroup = element(app, ID.selectVesselGroup)
        XCTAssertTrue(selectVesselGroup.waitForExistence(timeout: 5))
        XCTAssertTrue(
            tabButton(app, TabLabel.home).isHittable,
            "Tab bar should stay visible during the Create-a-catch-record journey (ADR-0006 amendment)"
        )
        XCTAssertTrue(tabButton(app, TabLabel.notifications).isHittable)
        XCTAssertTrue(tabButton(app, TabLabel.settings).isHittable)

        // Navigate back to Home via the custom header's back link -- still works alongside the
        // tab bar.
        let backButton = element(app, "ViewHeader.backButton")
        XCTAssertTrue(backButton.waitForExistence(timeout: 5))
        backButton.tap()

        XCTAssertTrue(createRecord.waitForExistence(timeout: 5))
        XCTAssertTrue(tabButton(app, TabLabel.home).isHittable, "Tab bar should remain visible back on Home")
    }

    @MainActor
    func test_homeTab_alwaysReturnsHomeScreen_whenRetappedMidJourney() {
        let app = launch()

        element(app, ID.createRecord).tap()
        XCTAssertTrue(element(app, ID.selectVesselGroup).waitForExistence(timeout: 5))

        // Re-tap the already-selected Home tab bar item mid-journey.
        tabButton(app, TabLabel.home).tap()

        XCTAssertTrue(
            element(app, ID.createRecord).waitForExistence(timeout: 5),
            "Re-tapping the Home tab mid-journey should always return to the Home screen"
        )
    }

    @MainActor
    func test_homeTab_returnsHomeScreen_andShowsInProgressRecordAsDraft_afterSwitchingTabsAway() {
        let app = launch()

        element(app, ID.createRecord).tap()
        let vessel = element(app, ID.vesselAchilles)
        XCTAssertTrue(vessel.waitForExistence(timeout: 5))
        vessel.tap()

        // Vessel is now committed -- the in-progress record is persisted as a draft (see
        // `CatchRecordHostView`'s `onChange(of: router.path)`/`CatchRecordRouter.shouldPersistDraft`).
        XCTAssertTrue(element(app, ID.tripGroup).waitForExistence(timeout: 5))

        // Navigate away mid-journey using the tab bar, rather than the in-journey back link.
        tabButton(app, TabLabel.notifications).tap()
        XCTAssertTrue(tabButton(app, TabLabel.home).waitForExistence(timeout: 5))

        tabButton(app, TabLabel.home).tap()

        // Back on the Home screen -- not resumed mid-journey.
        XCTAssertTrue(
            element(app, ID.createRecord).waitForExistence(timeout: 5),
            "Returning to the Home tab after navigating away mid-journey should show the Home screen"
        )

        // The in-progress record is there as a draft (status "Draft" -- see
        // `SubmissionStatus.unsent`'s localised label). `SubmissionStatusTag` sets an explicit
        // combined accessibility label of "<header> status>: <status text>" (e.g.
        // "Status: Draft" -- see its own doc comment on WCAG 2.2 AA 1.4.1), so that combined
        // label -- not a bare "Draft" staticText -- is what XCUITest actually sees.
        let firstRowDate = element(app, ID.firstRowDate)
        XCTAssertTrue(firstRowDate.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Status: Draft"].waitForExistence(timeout: 5))
    }
}
