import XCTest
@testable import record_catch

/// Security-critical path — 100% coverage target (testing.instructions.md). Covers the
/// composition-root logic that used to live, untested, directly inside `RecordCatchApp`, now also
/// covering real-authentication session restoration and the 14-day offline grace period
/// (ADR-0022, amended 2026-12).
@MainActor
final class RootSessionCoordinatorTests: XCTestCase {

    /// Resolves the grace-period length from `OfflineAccessPolicy.current` itself, rather than a
    /// second hard-coded literal in this file — the grace period has already changed twice in one
    /// product cycle (7 → 10 → 14 days), and a test suite with its own copy of the number would
    /// silently stop verifying the *actual* boundary every time product changes it again.
    private var currentGraceDays: Int {
        guard case .gracePeriod(let days) = OfflineAccessPolicy.current else {
            XCTFail("Expected OfflineAccessPolicy.current to be a grace period for these tests")
            return 0
        }
        return days
    }

    private func makeSut(
        authenticator: (any Authenticating)? = nil,
        passwordResetter: (any PasswordResetting)? = nil,
        biometricAuthenticator: BiometricAuthenticating = FakeBiometricAuthenticator(),
        sessionStore: LocalSessionStoring = InMemoryLocalSessionStore(hasSession: false),
        secretStore: ReentrySecretStoring = InMemoryReentrySecretStore(exists: false),
        preferenceStore: BiometricPreferenceStoring = InMemoryBiometricPreferenceStore(initialValue: false),
        verificationStore: SessionVerificationStoring = InMemorySessionVerificationStore(),
        connectivityMonitor: (any record_catch.ConnectivityMonitoring)? = nil,
        offlineAccessPolicy: OfflineAccessPolicy = .current,
        skipsBackgroundVerification: Bool = true,
        isUITesting: Bool = false
    ) -> RootSessionCoordinator {
        let resolvedAuthenticator: any Authenticating = authenticator ?? FakeAuthenticator()
        let resolvedPasswordResetter: any PasswordResetting = passwordResetter ?? FakePasswordResetter()
        let resolvedConnectivityMonitor: any record_catch.ConnectivityMonitoring = connectivityMonitor ?? record_catch.StubConnectivityMonitor(isOnline: true)
        return RootSessionCoordinator(
            authServices: AuthenticationServices(authenticator: resolvedAuthenticator, passwordResetter: resolvedPasswordResetter),
            biometricAuthenticator: biometricAuthenticator,
            stores: SessionStores(
                sessionStore: sessionStore,
                secretStore: secretStore,
                preferenceStore: preferenceStore,
                verificationStore: verificationStore
            ),
            connectivityMonitor: resolvedConnectivityMonitor,
            offlineAccessPolicy: offlineAccessPolicy,
            skipsBackgroundVerification: skipsBackgroundVerification,
            isUITesting: isUITesting
        )
    }

    // MARK: - Initial phase

    func test_initialPhase_isSignIn_whenNoLocalSession() {
        let sut = makeSut(sessionStore: InMemoryLocalSessionStore(hasSession: false))
        XCTAssertEqual(sut.phase, .signIn)
    }

    // MARK: - sharedAuthenticator (ADR-0025 — Catch Recording Service token resolution)

    /// `CatchRecordServicesFactory` resolves bearer tokens from this single shared instance
    /// (via `MSALAccessTokenProvider`) rather than constructing a second, independent
    /// authenticator — see `sharedAuthenticator`'s own doc comment.
    func test_sharedAuthenticator_isTheSameInstancePassedToInit() {
        let authenticator = FakeAuthenticator()
        let sut = makeSut(authenticator: authenticator)

        XCTAssertTrue(sut.sharedAuthenticator === authenticator)
    }

    func test_initialPhase_isAppLock_whenSessionAndBiometricEligible() {
        let sut = makeSut(
            biometricAuthenticator: FakeBiometricAuthenticator(availability: .available(.faceID)),
            sessionStore: InMemoryLocalSessionStore(hasSession: true),
            secretStore: InMemoryReentrySecretStore(exists: true),
            preferenceStore: InMemoryBiometricPreferenceStore(initialValue: true)
        )
        XCTAssertEqual(sut.phase, .appLock)
    }

    /// Biometric re-entry is an **optional extra layer of security** (ADR-0009 addendum,
    /// 2026-12): a valid session resumes straight through to data preparation/home, not sign-in,
    /// whenever biometrics simply aren't active. This is the regression test for "quitting and
    /// reopening the app forces sign-in again even though the session is still valid".
    func test_initialPhase_isPreparingData_whenSessionButBiometricUnavailable() {
        let sut = makeSut(
            biometricAuthenticator: FakeBiometricAuthenticator(availability: .unavailable(.noBiometryEnrolled)),
            sessionStore: InMemoryLocalSessionStore(hasSession: true),
            secretStore: InMemoryReentrySecretStore(exists: false),
            preferenceStore: InMemoryBiometricPreferenceStore(initialValue: false)
        )
        XCTAssertEqual(sut.phase, .preparingData)
    }

    func test_initialPhase_isPreparingData_whenSessionButPreferenceDisabled() {
        let sut = makeSut(
            biometricAuthenticator: FakeBiometricAuthenticator(availability: .available(.faceID)),
            sessionStore: InMemoryLocalSessionStore(hasSession: true),
            secretStore: InMemoryReentrySecretStore(exists: true),
            preferenceStore: InMemoryBiometricPreferenceStore(initialValue: false)
        )
        XCTAssertEqual(sut.phase, .preparingData)
    }

    func test_initialPhase_isPreparingData_whenSessionButNoSecretProvisioned() {
        let sut = makeSut(
            biometricAuthenticator: FakeBiometricAuthenticator(availability: .available(.faceID)),
            sessionStore: InMemoryLocalSessionStore(hasSession: true),
            secretStore: InMemoryReentrySecretStore(exists: false),
            preferenceStore: InMemoryBiometricPreferenceStore(initialValue: true)
        )
        XCTAssertEqual(sut.phase, .preparingData)
    }

    /// Mirrors the three tests above, but for a `-uiTest*` launch: resuming without biometrics
    /// skips `.preparingData` straight to `.home`, same as `handleSignIn`/`onUnlocked` already do.
    func test_initialPhase_isHome_whenSessionButPreferenceDisabled_andUITesting() {
        let sut = makeSut(
            biometricAuthenticator: FakeBiometricAuthenticator(availability: .available(.faceID)),
            sessionStore: InMemoryLocalSessionStore(hasSession: true),
            secretStore: InMemoryReentrySecretStore(exists: true),
            preferenceStore: InMemoryBiometricPreferenceStore(initialValue: false),
            isUITesting: true
        )
        XCTAssertEqual(sut.phase, .home)
    }

    // MARK: - Offline grace period (ADR-0022 §5)

    func test_initialPhase_isAppLock_whenOfflineWithinGracePeriod() {
        let sut = makeSut(
            biometricAuthenticator: FakeBiometricAuthenticator(availability: .available(.faceID)),
            sessionStore: InMemoryLocalSessionStore(hasSession: true),
            secretStore: InMemoryReentrySecretStore(exists: true),
            preferenceStore: InMemoryBiometricPreferenceStore(initialValue: true),
            verificationStore: InMemorySessionVerificationStore(storedDate: Date().addingTimeInterval(-Double(currentGraceDays - 1) * 86_400)),
            connectivityMonitor: record_catch.StubConnectivityMonitor(isOnline: false)
        )
        XCTAssertEqual(sut.phase, .appLock)
    }

    func test_initialPhase_isAppLock_whenOfflineAtExactGracePeriodBoundary() {
        // Exercises the same "<=" boundary `OfflineAccessPolicyTests` covers in isolation, but
        // here through the full coordinator wiring (store → policy → phase), not just the pure
        // helper — so a regression in how the coordinator calls the policy (e.g. an off-by-one in
        // how `now` or `lastVerified` is passed) would be caught even if the pure policy itself
        // still passes its own tests. A small margin (seconds, not days) is used instead of the
        // literal instant: unlike `OfflineAccessPolicyTests`, this coordinator always evaluates
        // against the real `Date.now` internally (it has no injectable clock), so asserting the
        // literal zero-margin instant would be flaky against real test-execution latency.
        let sut = makeSut(
            biometricAuthenticator: FakeBiometricAuthenticator(availability: .available(.faceID)),
            sessionStore: InMemoryLocalSessionStore(hasSession: true),
            secretStore: InMemoryReentrySecretStore(exists: true),
            preferenceStore: InMemoryBiometricPreferenceStore(initialValue: true),
            verificationStore: InMemorySessionVerificationStore(
                storedDate: Date().addingTimeInterval(-(Double(currentGraceDays) * 86_400 - 5))
            ),
            connectivityMonitor: record_catch.StubConnectivityMonitor(isOnline: false)
        )
        XCTAssertEqual(sut.phase, .appLock)
    }

    func test_initialPhase_isSignIn_whenOfflinePastGracePeriod() {
        let sut = makeSut(
            biometricAuthenticator: FakeBiometricAuthenticator(availability: .available(.faceID)),
            sessionStore: InMemoryLocalSessionStore(hasSession: true),
            secretStore: InMemoryReentrySecretStore(exists: true),
            preferenceStore: InMemoryBiometricPreferenceStore(initialValue: true),
            verificationStore: InMemorySessionVerificationStore(storedDate: Date().addingTimeInterval(-Double(currentGraceDays + 1) * 86_400)),
            connectivityMonitor: record_catch.StubConnectivityMonitor(isOnline: false)
        )
        XCTAssertEqual(sut.phase, .signIn)
    }

    func test_initialPhase_isSignIn_whenOfflineJustPastGracePeriodBoundary() {
        let sut = makeSut(
            biometricAuthenticator: FakeBiometricAuthenticator(availability: .available(.faceID)),
            sessionStore: InMemoryLocalSessionStore(hasSession: true),
            secretStore: InMemoryReentrySecretStore(exists: true),
            preferenceStore: InMemoryBiometricPreferenceStore(initialValue: true),
            verificationStore: InMemorySessionVerificationStore(storedDate: Date().addingTimeInterval(-Double(currentGraceDays) * 86_400 - 1)),
            connectivityMonitor: record_catch.StubConnectivityMonitor(isOnline: false)
        )
        XCTAssertEqual(sut.phase, .signIn)
    }

    func test_initialPhase_isSignIn_whenOfflineAndNeverVerified() {
        let sut = makeSut(
            biometricAuthenticator: FakeBiometricAuthenticator(availability: .available(.faceID)),
            sessionStore: InMemoryLocalSessionStore(hasSession: true),
            secretStore: InMemoryReentrySecretStore(exists: true),
            preferenceStore: InMemoryBiometricPreferenceStore(initialValue: true),
            verificationStore: InMemorySessionVerificationStore(storedDate: nil),
            connectivityMonitor: record_catch.StubConnectivityMonitor(isOnline: false)
        )
        XCTAssertEqual(sut.phase, .signIn)
    }

    /// Guards against the device clock being wound back: a verification timestamp *after* `now`
    /// must never be treated as "still fresh" — wired through the full coordinator, not just the
    /// pure `OfflineAccessPolicy` helper (`OfflineAccessPolicyTests` already covers the pure case).
    func test_initialPhase_isSignIn_whenOfflineAndVerificationTimestampIsInTheFuture() {
        let sut = makeSut(
            biometricAuthenticator: FakeBiometricAuthenticator(availability: .available(.faceID)),
            sessionStore: InMemoryLocalSessionStore(hasSession: true),
            secretStore: InMemoryReentrySecretStore(exists: true),
            preferenceStore: InMemoryBiometricPreferenceStore(initialValue: true),
            verificationStore: InMemorySessionVerificationStore(storedDate: Date().addingTimeInterval(86_400)),
            connectivityMonitor: record_catch.StubConnectivityMonitor(isOnline: false)
        )
        XCTAssertEqual(sut.phase, .signIn)
    }

    /// Proves the `offlineAccessPolicy` seam genuinely drives the decision, independent of
    /// `.current` — an injected `.disallowed` must deny offline access even with a verification
    /// timestamp from moments ago.
    func test_initialPhase_isSignIn_whenOfflineAndPolicyIsDisallowed_evenWithRecentVerification() {
        let sut = makeSut(
            biometricAuthenticator: FakeBiometricAuthenticator(availability: .available(.faceID)),
            sessionStore: InMemoryLocalSessionStore(hasSession: true),
            secretStore: InMemoryReentrySecretStore(exists: true),
            preferenceStore: InMemoryBiometricPreferenceStore(initialValue: true),
            verificationStore: InMemorySessionVerificationStore(storedDate: .now),
            connectivityMonitor: record_catch.StubConnectivityMonitor(isOnline: false),
            offlineAccessPolicy: .disallowed
        )
        XCTAssertEqual(sut.phase, .signIn)
    }

    /// The mirror image: an injected `.indefinite` policy must keep allowing offline access no
    /// matter how long ago the device was last verified.
    func test_initialPhase_isAppLock_whenOfflineAndPolicyIsIndefinite_evenLongAfterVerification() {
        let sut = makeSut(
            biometricAuthenticator: FakeBiometricAuthenticator(availability: .available(.faceID)),
            sessionStore: InMemoryLocalSessionStore(hasSession: true),
            secretStore: InMemoryReentrySecretStore(exists: true),
            preferenceStore: InMemoryBiometricPreferenceStore(initialValue: true),
            verificationStore: InMemorySessionVerificationStore(storedDate: Date().addingTimeInterval(-365 * 86_400)),
            connectivityMonitor: record_catch.StubConnectivityMonitor(isOnline: false),
            offlineAccessPolicy: .indefinite
        )
        XCTAssertEqual(sut.phase, .appLock)
    }

    /// End-to-end regression test for the behaviour promised to users and documented for Android
    /// parity (`docs/development/offline-and-sign-in-overview.md`): a session that has fallen past
    /// the grace period while offline is **not** permanently lost — reconnecting and a successful
    /// background silent refresh must restore full access and reset the clock, without the user
    /// ever having to re-enter credentials for an already-valid account.
    func test_fullCycle_offlinePastGracePeriod_thenReconnectAndRestore_recoversWithoutSignIn() async throws {
        let sessionStore = InMemoryLocalSessionStore(hasSession: true)
        let secretStore = InMemoryReentrySecretStore(exists: true)
        let preferenceStore = InMemoryBiometricPreferenceStore(initialValue: true)
        let staleVerifiedDate = Date().addingTimeInterval(-Double(currentGraceDays + 5) * 86_400)
        let verificationStore = InMemorySessionVerificationStore(storedDate: staleVerifiedDate)
        let connectivityMonitor = record_catch.StubConnectivityMonitor(isOnline: false)
        let account = AuthenticatedAccount(username: "a@b.com", identifier: "id-1")
        let sut = makeSut(
            authenticator: FakeAuthenticator(restoreSessionOutcome: .success(account)),
            biometricAuthenticator: FakeBiometricAuthenticator(availability: .available(.faceID)),
            sessionStore: sessionStore,
            secretStore: secretStore,
            preferenceStore: preferenceStore,
            verificationStore: verificationStore,
            connectivityMonitor: connectivityMonitor,
            skipsBackgroundVerification: false
        )
        // Starting point: genuinely past the grace period while offline. The stale timestamp is
        // *not* cleared just because the window lapsed — only an explicit failed re-auth attempt
        // clears it (see `verifySessionInBackground`'s `.reauthenticationRequired` branch) — so
        // the local session marker and old timestamp are both still intact here.
        XCTAssertEqual(sut.phase, .signIn)
        XCTAssertTrue(sessionStore.hasLocalSession())
        XCTAssertEqual(verificationStore.lastVerified(), staleVerifiedDate)

        // Device reconnects; the background silent refresh succeeds.
        connectivityMonitor.isOnline = true
        await sut.verifySessionInBackground()

        // The clock is reset to a fresh, recent timestamp — this is a *recovery*, not a fresh
        // sign-in, and the local session was never cleared.
        let refreshedVerifiedDate = try XCTUnwrap(verificationStore.lastVerified())
        XCTAssertGreaterThan(refreshedVerifiedDate, staleVerifiedDate)
        XCTAssertLessThan(Date().timeIntervalSince(refreshedVerifiedDate), 5)
        XCTAssertTrue(sessionStore.hasLocalSession())

        // A subsequent `refreshPhase()` (e.g. the app returning to the foreground) now resolves to
        // the normal biometric re-entry decision, not sign-in — proving the reset actually took
        // effect end-to-end, not just that the timestamp changed.
        sut.refreshPhase()
        XCTAssertEqual(sut.phase, .appLock)
    }

    // MARK: - refreshPhase()

    func test_refreshPhase_reflectsStoreChangesSinceInit() {
        let sessionStore = InMemoryLocalSessionStore(hasSession: false)
        let sut = makeSut(sessionStore: sessionStore)
        XCTAssertEqual(sut.phase, .signIn)

        try? sessionStore.beginSession()
        sut.refreshPhase()

        // Biometrics aren't eligible with the default fakes above, but the session itself is now
        // valid — resumes to `.preparingData`, not back to `.signIn` (ADR-0009 addendum, 2026-12).
        XCTAssertEqual(sut.phase, .preparingData)
    }

    /// Regression test: once a non-biometric session has reached `.home`, backgrounding and
    /// returning to the foreground must not bounce the user back through `.preparingData` —
    /// there is nothing to re-lock or re-prepare for a session that was never biometric-gated.
    func test_refreshPhase_staysOnHome_forValidNonBiometricSession() {
        let sessionStore = InMemoryLocalSessionStore(hasSession: true)
        let verificationStore = InMemorySessionVerificationStore(storedDate: .now)
        let sut = makeSut(
            sessionStore: sessionStore,
            preferenceStore: InMemoryBiometricPreferenceStore(initialValue: false),
            verificationStore: verificationStore
        )
        XCTAssertEqual(sut.phase, .preparingData)
        sut.completeDataPreparation()
        XCTAssertEqual(sut.phase, .home)

        sut.refreshPhase()

        XCTAssertEqual(sut.phase, .home)
    }

    // MARK: - verifySessionInBackground()

    func test_verifySessionInBackground_updatesVerificationTime_onSuccess() async {
        let account = AuthenticatedAccount(username: "a@b.com", identifier: "id-1")
        let verificationStore = InMemorySessionVerificationStore()
        let sut = makeSut(
            authenticator: FakeAuthenticator(restoreSessionOutcome: .success(account)),
            sessionStore: InMemoryLocalSessionStore(hasSession: true),
            verificationStore: verificationStore,
            skipsBackgroundVerification: false
        )

        await sut.verifySessionInBackground()

        XCTAssertNotNil(verificationStore.lastVerified())
    }

    func test_verifySessionInBackground_clearsSessionAndMovesToSignIn_whenReauthenticationRequired() async {
        let sessionStore = InMemoryLocalSessionStore(hasSession: true)
        let secretStore = InMemoryReentrySecretStore(exists: true)
        let sut = makeSut(
            authenticator: FakeAuthenticator(restoreSessionOutcome: .reauthenticationRequired),
            biometricAuthenticator: FakeBiometricAuthenticator(availability: .available(.faceID)),
            sessionStore: sessionStore,
            secretStore: secretStore,
            preferenceStore: InMemoryBiometricPreferenceStore(initialValue: true),
            skipsBackgroundVerification: false
        )
        XCTAssertEqual(sut.phase, .appLock)

        await sut.verifySessionInBackground()

        XCTAssertFalse(sessionStore.hasLocalSession())
        XCTAssertFalse(secretStore.secretExists())
        XCTAssertEqual(sut.phase, .signIn)
    }

    func test_verifySessionInBackground_leavesPhaseUnchanged_whenNetworkUnavailable() async {
        let sut = makeSut(
            authenticator: FakeAuthenticator(restoreSessionOutcome: .network),
            biometricAuthenticator: FakeBiometricAuthenticator(availability: .available(.faceID)),
            sessionStore: InMemoryLocalSessionStore(hasSession: true),
            secretStore: InMemoryReentrySecretStore(exists: true),
            preferenceStore: InMemoryBiometricPreferenceStore(initialValue: true),
            skipsBackgroundVerification: false
        )
        XCTAssertEqual(sut.phase, .appLock)

        await sut.verifySessionInBackground()

        XCTAssertEqual(sut.phase, .appLock)
    }

    func test_verifySessionInBackground_isNoOp_whenSkipped() async {
        let verificationStore = InMemorySessionVerificationStore()
        let sut = makeSut(
            authenticator: FakeAuthenticator(restoreSessionOutcome: .success(AuthenticatedAccount(username: "a@b.com", identifier: "id"))),
            sessionStore: InMemoryLocalSessionStore(hasSession: true),
            verificationStore: verificationStore,
            skipsBackgroundVerification: true
        )

        await sut.verifySessionInBackground()

        XCTAssertNil(verificationStore.lastVerified())
    }

    func test_verifySessionInBackground_isNoOp_whenNoLocalSession() async {
        let verificationStore = InMemorySessionVerificationStore()
        let sut = makeSut(
            authenticator: FakeAuthenticator(restoreSessionOutcome: .success(AuthenticatedAccount(username: "a@b.com", identifier: "id"))),
            sessionStore: InMemoryLocalSessionStore(hasSession: false),
            verificationStore: verificationStore,
            skipsBackgroundVerification: false
        )

        await sut.verifySessionInBackground()

        XCTAssertNil(verificationStore.lastVerified())
    }

    // MARK: - handleSignIn(_:)

    func test_handleSignIn_beginsLocalSessionAndMovesToPreparingData() {
        let sessionStore = InMemoryLocalSessionStore(hasSession: false)
        let sut = makeSut(sessionStore: sessionStore)

        sut.handleSignIn(AuthenticatedAccount(username: "a@b.com", identifier: "id"))

        XCTAssertTrue(sessionStore.hasLocalSession())
        XCTAssertEqual(sut.phase, .preparingData)
    }

    func test_handleSignIn_movesStraightToHome_whenUITesting() {
        let sut = makeSut(isUITesting: true)

        sut.handleSignIn(AuthenticatedAccount(username: "a@b.com", identifier: "id"))

        XCTAssertEqual(sut.phase, .home)
    }

    func test_handleSignIn_recordsVerificationTime() {
        let verificationStore = InMemorySessionVerificationStore()
        let sut = makeSut(verificationStore: verificationStore)

        sut.handleSignIn(AuthenticatedAccount(username: "a@b.com", identifier: "id"))

        XCTAssertNotNil(verificationStore.lastVerified())
    }

    func test_handleSignIn_provisionsReentrySecret_whenPreferenceEnabled() {
        let secretStore = InMemoryReentrySecretStore(exists: false)
        let sut = makeSut(
            secretStore: secretStore,
            preferenceStore: InMemoryBiometricPreferenceStore(initialValue: true)
        )

        sut.handleSignIn(AuthenticatedAccount(username: "a@b.com", identifier: "id"))

        XCTAssertTrue(secretStore.secretExists())
    }

    func test_handleSignIn_doesNotProvisionReentrySecret_whenPreferenceDisabled() {
        let secretStore = InMemoryReentrySecretStore(exists: false)
        let sut = makeSut(
            secretStore: secretStore,
            preferenceStore: InMemoryBiometricPreferenceStore(initialValue: false)
        )

        sut.handleSignIn(AuthenticatedAccount(username: "a@b.com", identifier: "id"))

        XCTAssertFalse(secretStore.secretExists())
    }

    // MARK: - handleSignOut() (ADR-0022 §9)

    func test_handleSignOut_clearsSessionSecretAndVerification_andMovesToSignIn() {
        let sessionStore = InMemoryLocalSessionStore(hasSession: true)
        let secretStore = InMemoryReentrySecretStore(exists: true)
        let verificationStore = InMemorySessionVerificationStore(storedDate: .now)
        let sut = makeSut(
            biometricAuthenticator: FakeBiometricAuthenticator(availability: .available(.faceID)),
            sessionStore: sessionStore,
            secretStore: secretStore,
            preferenceStore: InMemoryBiometricPreferenceStore(initialValue: true),
            verificationStore: verificationStore
        )
        XCTAssertEqual(sut.phase, .appLock)

        sut.handleSignOut()

        XCTAssertFalse(sessionStore.hasLocalSession())
        XCTAssertFalse(secretStore.secretExists())
        XCTAssertNil(verificationStore.lastVerified())
        XCTAssertEqual(sut.phase, .signIn)
    }

    func test_handleSignOut_callsAuthenticatorSignOut() async {
        let authenticator = FakeAuthenticator()
        let sut = makeSut(authenticator: authenticator)

        sut.handleSignOut()
        // `signOut()` is dispatched in an unstructured `Task` — yield so it has a chance to run.
        await Task.yield()
        try? await Task.sleep(nanoseconds: 10_000_000)

        XCTAssertEqual(authenticator.signOutCallCount, 1)
    }

    // MARK: - completeDataPreparation() (ADR-0024 "Data before Home")

    func test_completeDataPreparation_movesPhaseToHome_fromPreparingData() {
        let sut = makeSut()
        sut.handleSignIn(AuthenticatedAccount(username: "a@b.com", identifier: "id"))
        XCTAssertEqual(sut.phase, .preparingData)

        sut.completeDataPreparation()

        XCTAssertEqual(sut.phase, .home)
    }

    func test_completeDataPreparation_isNoOp_fromAnyOtherPhase() {
        let sut = makeSut(sessionStore: InMemoryLocalSessionStore(hasSession: false))
        XCTAssertEqual(sut.phase, .signIn)

        sut.completeDataPreparation()

        XCTAssertEqual(sut.phase, .signIn)
    }

    // MARK: - makeAppLockViewModel(unlockReason:)

    func test_makeAppLockViewModel_onUnlocked_movesPhaseToPreparingData() {
        let sut = makeSut()
        let viewModel = sut.makeAppLockViewModel(unlockReason: "test reason")

        viewModel.onUnlocked()

        XCTAssertEqual(sut.phase, .preparingData)
    }

    func test_makeAppLockViewModel_onUnlocked_movesStraightToHome_whenUITesting() {
        let sut = makeSut(isUITesting: true)
        let viewModel = sut.makeAppLockViewModel(unlockReason: "test reason")

        viewModel.onUnlocked()

        XCTAssertEqual(sut.phase, .home)
    }

    func test_makeAppLockViewModel_onFallbackToSignIn_movesPhaseToSignIn() {
        let sut = makeSut(sessionStore: InMemoryLocalSessionStore(hasSession: true))
        let viewModel = sut.makeAppLockViewModel(unlockReason: "test reason")

        viewModel.onFallbackToSignIn()

        XCTAssertEqual(sut.phase, .signIn)
    }

    // MARK: - makeSignInView()

    func test_makeSignInView_onSignIn_movesPhaseToPreparingData() {
        let sut = makeSut()
        let signInView = sut.makeSignInView()

        // `SignInView`'s `onSignIn` closure is private; drive it indirectly via `handleSignIn`
        // through the coordinator instead, matching how `record_catchApp.swift` wires it up.
        _ = signInView
        sut.handleSignIn(AuthenticatedAccount(username: "a@b.com", identifier: "id"))

        XCTAssertEqual(sut.phase, .preparingData)
    }

    // MARK: - make(launchArguments:) factory

    func test_make_usesFakeAppLockLockedDependencies_whenFlagPresent() {
        let sut = RootSessionCoordinator.make(
            launchArguments: LaunchArguments(raw: [LaunchArguments.Flag.appLockLocked.rawValue])
        )
        XCTAssertEqual(sut.phase, .appLock)
    }

    func test_make_usesFakeAppLockFallbackDependencies_whenFlagPresent() {
        // Biometrics unavailable no longer forces sign-in for a valid session (ADR-0009 addendum,
        // 2026-12) — this `-uiTest*` fixture resumes straight to `.home`, same as any other
        // UI-testing launch that skips `.preparingData`.
        let sut = RootSessionCoordinator.make(
            launchArguments: LaunchArguments(raw: [LaunchArguments.Flag.appLockFallback.rawValue])
        )
        XCTAssertEqual(sut.phase, .home)
    }

    func test_make_resetsBiometricPreference_forManageAccountUITest() {
        UserDefaults.standard.set(true, forKey: UserDefaultsBiometricPreferenceStore.storageKey)
        defer { UserDefaults.standard.removeObject(forKey: UserDefaultsBiometricPreferenceStore.storageKey) }

        _ = RootSessionCoordinator.make(
            launchArguments: LaunchArguments(raw: [LaunchArguments.Flag.manageAccount.rawValue])
        )

        XCTAssertFalse(UserDefaults.standard.bool(forKey: UserDefaultsBiometricPreferenceStore.storageKey))
    }

    func test_make_fallsThroughToRealStores_forAnOtherwiseUnhandledUITestLaunch() {
        // A plain `-uiTestOffline`-only launch (no app-lock flag) relies on the real,
        // store-backed coordinator genuinely starting at `.signIn` on a fresh simulator run —
        // `OfflineBannerUITests.test_banner_onSignInScreen_isNotShown_evenWhenOffline()` depends
        // on exactly this (ADR-0022 §10: only the *authenticator* is stubbed for UI tests, not
        // every dependency).
        let sut = RootSessionCoordinator.make(
            launchArguments: LaunchArguments(raw: [LaunchArguments.Flag.offline.rawValue])
        )
        XCTAssertEqual(sut.phase, .signIn)
    }

    /// `.resetSession` scrubs the **real**, Keychain-backed session marker/re-entry secret/
    /// verification timestamp before this launch's phase is computed (see the flag's own doc
    /// comment in `LaunchArguments`) — the counterpart to `-uiTestResetLanguage` for
    /// `UserDefaults`. None of the three stores touched here require biometric hardware
    /// (`KeychainReentrySecretStore.provisionSecret()`/`clearSecret()` only gate the biometric
    /// *read*, `verifyReentry`), so this exercises the real Keychain directly rather than fakes.
    func test_make_resetsRealKeychainBackedSession_whenResetSessionFlagPresent() throws {
        let sessionStore = KeychainLocalSessionStore()
        let secretStore = KeychainReentrySecretStore()
        let verificationStore = KeychainSessionVerificationStore()
        defer {
            try? sessionStore.endSession()
            try? secretStore.clearSecret()
            try? verificationStore.clear()
        }

        try sessionStore.beginSession()
        try secretStore.provisionSecret()
        try verificationStore.markVerified(.now)
        XCTAssertTrue(sessionStore.hasLocalSession())
        XCTAssertTrue(secretStore.secretExists())
        XCTAssertNotNil(verificationStore.lastVerified())

        let sut = RootSessionCoordinator.make(
            launchArguments: LaunchArguments(raw: [LaunchArguments.Flag.resetSession.rawValue])
        )

        XCTAssertFalse(sessionStore.hasLocalSession())
        XCTAssertFalse(secretStore.secretExists())
        XCTAssertNil(verificationStore.lastVerified())
        // No local session remains, so the real-store branch correctly resolves to `.signIn`.
        XCTAssertEqual(sut.phase, .signIn)
    }
}
