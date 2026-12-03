import XCTest
@testable import record_catch

/// Pure decision logic — ≥95% core-logic coverage target (testing.instructions.md), fully
/// exercised here (ADR-0022 §5: the 14-day offline grace period, amended 2026-12).
final class OfflineAccessPolicyTests: XCTestCase {

    private let referenceNow = Date(timeIntervalSinceReferenceDate: 1_000_000)

    func test_disallowed_neverAllowsOfflineAccess_evenWithRecentVerification() {
        let allowed = OfflineAccessPolicy.disallowed.allowsOfflineAccess(
            lastVerified: referenceNow,
            now: referenceNow
        )
        XCTAssertFalse(allowed)
    }

    func test_disallowed_withNoVerification_returnsFalse() {
        let allowed = OfflineAccessPolicy.disallowed.allowsOfflineAccess(lastVerified: nil, now: referenceNow)
        XCTAssertFalse(allowed)
    }

    func test_indefinite_allowsOfflineAccess_regardlessOfElapsedTime() {
        let longAgo = referenceNow.addingTimeInterval(-365 * 86_400)
        let allowed = OfflineAccessPolicy.indefinite.allowsOfflineAccess(lastVerified: longAgo, now: referenceNow)
        XCTAssertTrue(allowed)
    }

    func test_indefinite_withNoVerification_returnsFalse() {
        let allowed = OfflineAccessPolicy.indefinite.allowsOfflineAccess(lastVerified: nil, now: referenceNow)
        XCTAssertFalse(allowed)
    }

    func test_gracePeriod_withNoVerification_returnsFalse() {
        let allowed = OfflineAccessPolicy.gracePeriod(days: 14).allowsOfflineAccess(lastVerified: nil, now: referenceNow)
        XCTAssertFalse(allowed)
    }

    func test_gracePeriod_withinWindow_returnsTrue() {
        let lastVerified = referenceNow.addingTimeInterval(-13 * 86_400)
        let allowed = OfflineAccessPolicy.gracePeriod(days: 14).allowsOfflineAccess(lastVerified: lastVerified, now: referenceNow)
        XCTAssertTrue(allowed)
    }

    func test_gracePeriod_atExactBoundary_returnsTrue() {
        let lastVerified = referenceNow.addingTimeInterval(-14 * 86_400)
        let allowed = OfflineAccessPolicy.gracePeriod(days: 14).allowsOfflineAccess(lastVerified: lastVerified, now: referenceNow)
        XCTAssertTrue(allowed)
    }

    func test_gracePeriod_justPastBoundary_returnsFalse() {
        let lastVerified = referenceNow.addingTimeInterval(-14 * 86_400 - 1)
        let allowed = OfflineAccessPolicy.gracePeriod(days: 14).allowsOfflineAccess(lastVerified: lastVerified, now: referenceNow)
        XCTAssertFalse(allowed)
    }

    func test_gracePeriod_longPastWindow_returnsFalse() {
        let lastVerified = referenceNow.addingTimeInterval(-30 * 86_400)
        let allowed = OfflineAccessPolicy.gracePeriod(days: 14).allowsOfflineAccess(lastVerified: lastVerified, now: referenceNow)
        XCTAssertFalse(allowed)
    }

    func test_gracePeriod_withFutureDatedVerification_returnsFalse() {
        // Device clock tampering must never extend offline access (ADR-0022 §5).
        let future = referenceNow.addingTimeInterval(86_400)
        let allowed = OfflineAccessPolicy.gracePeriod(days: 14).allowsOfflineAccess(lastVerified: future, now: referenceNow)
        XCTAssertFalse(allowed)
    }

    func test_gracePeriod_withVerificationExactlyNow_returnsTrue() {
        let allowed = OfflineAccessPolicy.gracePeriod(days: 14).allowsOfflineAccess(lastVerified: referenceNow, now: referenceNow)
        XCTAssertTrue(allowed)
    }

    func test_current_isFourteenDayGracePeriod() {
        XCTAssertEqual(OfflineAccessPolicy.current, .gracePeriod(days: 14))
    }

    // MARK: - Defensive edge cases (not expected in product config, but must never misbehave)

    /// A zero-day grace period is a theoretical configuration (never used in production — see
    /// `.current`), but must behave as "online verification required right now", not silently
    /// grant any offline access.
    func test_gracePeriod_zeroDays_allowsOnlyAtTheExactInstantOfVerification() {
        let allowedAtInstant = OfflineAccessPolicy.gracePeriod(days: 0).allowsOfflineAccess(
            lastVerified: referenceNow,
            now: referenceNow
        )
        XCTAssertTrue(allowedAtInstant)

        let allowedOneSecondLater = OfflineAccessPolicy.gracePeriod(days: 0).allowsOfflineAccess(
            lastVerified: referenceNow,
            now: referenceNow.addingTimeInterval(1)
        )
        XCTAssertFalse(allowedOneSecondLater)
    }

    /// A negative-day grace period should never be reachable via product configuration, but this
    /// pure helper must still fail safe (deny access) rather than produce an always-true or
    /// undefined comparison if one is ever constructed by mistake.
    func test_gracePeriod_negativeDays_neverAllowsOfflineAccess() {
        let allowed = OfflineAccessPolicy.gracePeriod(days: -1).allowsOfflineAccess(
            lastVerified: referenceNow,
            now: referenceNow
        )
        XCTAssertFalse(allowed)
    }
}
