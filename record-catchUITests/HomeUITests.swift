//
//  HomeUITests.swift
//  record-catchUITests
//
//  Journey test for the UI-only Home / "Your trips" screen, hosted via the
//  `-uiTestHome` launch argument and driven by accessibility identifiers.
//

import XCTest

final class HomeUITests: XCTestCase {

    private enum ID {
        static let warningBox = "Home.warningBox"
        static let paginationPrevious = "Home.pagination.previous"
        static let paginationNext = "Home.pagination.next"
        static let paginationPage1 = "Home.pagination.page.1"
        static let createRecord = "Home.createRecordButton"
        static let firstRowDate = "Home.table.row.0.date"
        static let howToRecord = "Home.howToRecord"
        static let statusHelp = "Home.statusHelp"
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launchHome() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-uiTestHome"]
        app.forwardReferenceDataAPIToken()
        app.launch()
        return app
    }

    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    func test_homeScreen_showsExpectedElements() {
        let app = launchHome()

        XCTAssertTrue(element(app, ID.warningBox).waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons[ID.createRecord].exists)
    }

    @MainActor
    func test_homeScreen_withNoRecords_showsEmptyStateNotPlaceholderRows() {
        // No stub server records (see `StubServerRecordsProvider`, which returns none — there is
        // no real backend yet) and no local Unsent drafts: Home must show its genuine Empty state
        // rather than padding the list with placeholder/example rows.
        let app = launchHome()

        XCTAssertTrue(element(app, "Home.records.empty").waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["You have no trips yet."].exists)

        // No table row, and no pagination controls — both only render for the `.loaded` state.
        XCTAssertFalse(element(app, ID.firstRowDate).exists)
        XCTAssertFalse(element(app, ID.paginationPage1).exists)
    }

    @MainActor
    func test_pagination_multiplePages_nextAndPageTapsChangeVisibleRows() {
        // Regression test for the reported bug: the pagination control claimed "Showing 1 to 4 of
        // 6" with 2 pages, but every one of the 6 rows was rendered regardless of page, and the
        // Previous/Next/page-number buttons did nothing. `-uiTestHomePaged` seeds exactly 6 rows
        // (`UITestRootView.seedPagedRows`) to reproduce that exact scenario.
        let app = XCUIApplication()
        app.launchArguments += ["-uiTestHomePaged"]
        app.forwardReferenceDataAPIToken()
        app.launch()

        XCTAssertTrue(element(app, ID.paginationPage1).waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Showing 1 to 4 of 6"].exists)

        // Page 1: Previous hidden (nothing before it), Next visible (more rows exist), and only
        // the first page's 4 rows are on screen — not all 6.
        XCTAssertFalse(element(app, ID.paginationPrevious).exists)
        let nextButton = element(app, ID.paginationNext)
        XCTAssertTrue(nextButton.exists)
        XCTAssertTrue(app.staticTexts["ACHILLES 1"].exists)
        XCTAssertFalse(app.staticTexts["ACHILLES 5"].exists)

        nextButton.tap()

        // Page 2: the showing-range text, visible rows and Previous/Next availability all flip
        // together — this is the assertion that would have caught the original bug (the text
        // alone was already correct; only the rendered rows and the button wiring were not).
        XCTAssertTrue(app.staticTexts["Showing 5 to 6 of 6"].waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, ID.paginationPrevious).exists)
        XCTAssertFalse(element(app, ID.paginationNext).exists)
        XCTAssertTrue(app.staticTexts["ACHILLES 5"].exists)
        XCTAssertFalse(app.staticTexts["ACHILLES 1"].exists)

        // Tapping the page-1 number returns to the first page.
        element(app, ID.paginationPage1).tap()

        XCTAssertTrue(app.staticTexts["Showing 1 to 4 of 6"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["ACHILLES 1"].exists)
    }

    @MainActor
    func test_createRecordButton_startsNewCatchRecordJourney() {
        let app = launchHome()

        let button = app.buttons[ID.createRecord]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()

        // No longer inert: routes straight to Select vessel.
        let selectVesselHeading = element(app, "CatchRecord.selectVessel.radioGroup")
        XCTAssertTrue(selectVesselHeading.waitForExistence(timeout: 5))
    }

    @MainActor
    func test_howToRecordSection_isCollapsedByDefaultAndExpandsOnTap() {
        let app = launchHome()

        let disclosure = element(app, ID.howToRecord)
        XCTAssertTrue(disclosure.waitForExistence(timeout: 5))

        // Collapsed by default: sub-heading content is not yet on screen.
        XCTAssertFalse(app.staticTexts["What you need to do"].exists)

        disclosure.tap()

        XCTAssertTrue(app.staticTexts["What you need to do"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["When to create your record"].exists)
        XCTAssertTrue(app.staticTexts["Special cases: ICES areas"].exists)
        XCTAssertTrue(app.staticTexts["Get help with your record"].exists)
    }

    @MainActor
    func test_howToRecordAndStatusHelpSections_expandIndependently() {
        let app = launchHome()

        let howToRecord = element(app, ID.howToRecord)
        let statusHelp = element(app, ID.statusHelp)
        XCTAssertTrue(howToRecord.waitForExistence(timeout: 5))
        XCTAssertTrue(statusHelp.exists)

        statusHelp.tap()

        XCTAssertTrue(app.staticTexts["Draft:"].waitForExistence(timeout: 5))
        // Expanding the status-help section doesn't also reveal How to record.
        XCTAssertFalse(app.staticTexts["What you need to do"].exists)
    }

    // Regression test: the Complete/Pending status (AC3/AC4, ADR-0028) was shown as a live
    // status-tag value but never explained in Home's "Catch record statuses" help section
    // alongside Draft/Submitted/Amended/Late.
    @MainActor
    func test_statusHelpSection_explainsEveryStatusIncludingCompletePending() {
        let app = launchHome()

        let statusHelp = element(app, ID.statusHelp)
        XCTAssertTrue(statusHelp.waitForExistence(timeout: 5))
        statusHelp.tap()

        XCTAssertTrue(app.staticTexts["Draft:"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Submitted:"].exists)
        XCTAssertTrue(app.staticTexts["Complete/Pending:"].exists)
        XCTAssertTrue(app.staticTexts["Amended:"].exists)
        XCTAssertTrue(app.staticTexts["Late:"].exists)
    }
}
