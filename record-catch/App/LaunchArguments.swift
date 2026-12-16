//
//  LaunchArguments.swift
//  record-catch
//
//  Centralises the `-uiTest*` launch-argument flags used to seed deterministic app state for
//  XCUITest hosting (see ADR-0006/ADR-0009). Named, typed flags replace scattered
//  `ProcessInfo.processInfo.arguments.contains("-uiTest...")` string literals, so a typo becomes a
//  compile error instead of a silently-never-matching UI-test seam.
//

import Foundation

/// Thin, testable wrapper around the process's launch arguments.
struct LaunchArguments {
    /// Named `-uiTest*` seams recognised across the app entry point. Grouped by the area of the
    /// app they seed.
    enum Flag: String {
        // Root session / app-lock (ADR-0009)
        case appLockLocked = "-uiTestAppLockLocked"
        case appLockFallback = "-uiTestAppLockFallback"
        /// Scrubs the **real**, Keychain-backed session marker/re-entry secret/verification
        /// timestamp before this launch's phase is computed — the counterpart to
        /// `-uiTestResetLanguage` for `UserDefaults`. Needed because `-uiTestAuthStub` (ADR-0022
        /// §10) performs a real sign-in through `KeychainLocalSessionStore`/
        /// `KeychainSessionVerificationStore` (only the authenticator itself is faked), which
        /// otherwise leaks a persisted local session into every later bare `app.launch()` in the
        /// same simulator run (see `SignInUITests`'s teardown use of this flag).
        case resetSession = "-uiTestResetSession"

        // Tab / feature hosting
        case home = "-uiTestHome"
        /// Seeds Home with 6 stubbed records (pageSize 4, so 2 pages) to UI-test the pagination
        /// control's Previous/Next/page-number interactions, which `-uiTestHome`'s 3-record,
        /// single-page fixture can't exercise.
        case homePaged = "-uiTestHomePaged"
        case settings = "-uiTestSettings"
        case manageAccount = "-uiTestManageAccount"
        case notifications = "-uiTestNotifications"
        case tabBar = "-uiTestTabBar"

        // Catch record journey (ADR-0006)
        case catchRecordDraft = "-uiTestCatchRecordDraft"
        case catchRecordNew = "-uiTestCatchRecordNew"
        case catchRecordAddPort = "-uiTestCatchRecordAddPort"
        case catchRecordSelectPort = "-uiTestCatchRecordSelectPort"
        case catchRecordSelectGear = "-uiTestCatchRecordSelectGear"
        case catchRecordCatchLocationNearestAreas = "-uiTestCatchRecordCatchLocationNearestAreas"
        case catchRecordCatchLocationManualEntry = "-uiTestCatchRecordCatchLocationManualEntry"
        case catchRecordSpeciesWeights = "-uiTestCatchRecordSpeciesWeights"
        case catchRecordLandingStorage = "-uiTestCatchRecordLandingStorage"
        case catchRecordSubmissionNudge = "-uiTestCatchRecordSubmissionNudge"
        case catchRecordRecordSpeciesWeights = "-uiTestCatchRecordRecordSpeciesWeights"
        case catchRecordRemoveSpecies = "-uiTestCatchRecordRemoveSpecies"
        case catchRecordRemoveGear = "-uiTestCatchRecordRemoveGear"
        case catchRecordCheckYourAnswers = "-uiTestCatchRecordCheckYourAnswers"
        case catchRecordSubmissionSuccess = "-uiTestCatchRecordSubmissionSuccess"
        /// Same seed as `.catchRecordSubmissionSuccess`, but `CatchRecordServicesFactory` wires the
        /// stub connector to fail `downloadSubmissionArtifact` (ADR-0029) — for UI testing the
        /// "Download PDF" button's generic error banner/retry without a real network dependency.
        case catchRecordSubmissionSuccessDownloadFails = "-uiTestCatchRecordSubmissionSuccessDownloadFails"
        /// Seeds the offline "Your catch record has been recorded" screen directly — used only to
        /// regression-test that it never grows a "Download PDF" button (ADR-0029 only added that
        /// button to `.submissionSuccess`, never to this always-offline counterpart).
        case catchRecordSubmissionSaved = "-uiTestCatchRecordSubmissionSaved"

        // Connectivity (ADR-0019): forces the offline banner on deterministically, without
        // relying on Airplane Mode or simulator network conditioning in CI.
        case offline = "-uiTestOffline"
    }

    /// The live process's launch arguments, read once per `LaunchArguments` value.
    static var current: LaunchArguments { LaunchArguments() }

    private let raw: Set<String>

    init(raw: [String] = ProcessInfo.processInfo.arguments) {
        self.raw = Set(raw)
    }

    func contains(_ flag: Flag) -> Bool {
        raw.contains(flag.rawValue)
    }

    /// Whether *any* `-uiTest*` seam is active for this launch.
    ///
    /// Used to keep on-device persistence (the `SwiftDataCatchRecordDraftStore`-backed
    /// `ModelContainer` — see `RecordCatchApp`) in-memory-only for UI test runs, so drafts saved
    /// by one UI test (e.g. resuming a journey, or Home's own "Create a catch record" flow) never
    /// leak into another test's launch of the app within the same simulator/test-run. Without
    /// this, Home's drafts + records pagination control (and any other screen reading persisted
    /// drafts) would accumulate state across tests and make exact assertions non-deterministic —
    /// the same class of bug as a pagination control that doesn't reflect the real draft count.
    var isUITesting: Bool {
        raw.contains { $0.hasPrefix("-uiTest") }
    }
}
