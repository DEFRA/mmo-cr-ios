//
//  AppTabRouterTests.swift
//  record-catchTests
//
//  Unit tests for `AppTabRouter`, the tab-selection model behind the root `TabView`
//  (see ADR-0006). Deliberately free of any View type, so it's tested directly.
//

import XCTest
@testable import record_catch

@MainActor
final class AppTabRouterTests: XCTestCase {

    func test_default_selectionIsHome() {
        let sut = AppTabRouter()
        XCTAssertEqual(sut.selection, .home)
    }

    func test_init_canSeedNonDefaultSelection() {
        let sut = AppTabRouter(selection: .settings)
        XCTAssertEqual(sut.selection, .settings)
    }

    func test_selection_transitionsBetweenAllTabs() {
        let sut = AppTabRouter()

        sut.selection = .notifications
        XCTAssertEqual(sut.selection, .notifications)

        sut.selection = .settings
        XCTAssertEqual(sut.selection, .settings)

        sut.selection = .home
        XCTAssertEqual(sut.selection, .home)
    }

    func test_appTab_equality() {
        XCTAssertEqual(AppTab.home, AppTab.home)
        XCTAssertNotEqual(AppTab.home, AppTab.notifications)
        XCTAssertNotEqual(AppTab.notifications, AppTab.settings)
    }

    func test_appTab_allCases() {
        XCTAssertEqual(AppTab.allCases, [.home, .notifications, .settings])
    }

    func test_homeTabTapToken_startsAtZero() {
        let sut = AppTabRouter()
        XCTAssertEqual(sut.homeTabTapToken, 0)
    }

    func test_selectHome_setsSelectionAndIncrementsToken() {
        let sut = AppTabRouter(selection: .settings)

        sut.selectHome()

        XCTAssertEqual(sut.selection, .home)
        XCTAssertEqual(sut.homeTabTapToken, 1)
    }

    func test_selectHome_calledRepeatedlyWhileAlreadyOnHome_keepsIncrementingToken() {
        // Covers the re-tap case (ADR-0006 amendment): tapping the already-selected Home tab must
        // still be observable, since `selection` itself never changes value in that case.
        let sut = AppTabRouter(selection: .home)

        sut.selectHome()
        sut.selectHome()
        sut.selectHome()

        XCTAssertEqual(sut.selection, .home)
        XCTAssertEqual(sut.homeTabTapToken, 3)
    }

    func test_selectHome_afterSwitchingAwayAndBack_incrementsTokenOnce() {
        let sut = AppTabRouter()

        sut.selection = .notifications
        sut.selectHome()

        XCTAssertEqual(sut.selection, .home)
        XCTAssertEqual(sut.homeTabTapToken, 1)
    }

    // MARK: - resetToHome (programmatic arrival at Home -- see RecordCatchApp's
    // `.onChange(of: sessionCoordinator.phase)` handler)

    func test_resetToHome_setsSelectionToHome_fromAnotherTab() {
        let sut = AppTabRouter(selection: .settings)

        sut.resetToHome()

        XCTAssertEqual(sut.selection, .home)
    }

    func test_resetToHome_doesNotIncrementHomeTabTapToken() {
        let sut = AppTabRouter(selection: .notifications)

        sut.resetToHome()

        XCTAssertEqual(sut.homeTabTapToken, 0)
    }

    func test_resetToHome_calledWhileAlreadyOnHome_leavesSelectionAndTokenUnchanged() {
        let sut = AppTabRouter(selection: .home)

        sut.resetToHome()

        XCTAssertEqual(sut.selection, .home)
        XCTAssertEqual(sut.homeTabTapToken, 0)
    }
}
