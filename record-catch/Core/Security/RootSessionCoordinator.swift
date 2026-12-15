//
//  RootSessionCoordinator.swift
//  record-catch
//
//  Composition root for the local session / offline biometric re-entry flow (ADR-0009), now
//  backed by real Entra authentication (ADR-0022).
//
//  `phase` decides which of sign-in / app-lock / home `RecordCatchApp` shows. The session check
//  (ADR-0022 §5) runs first, synchronously from local state (never blocking cold launch on the
//  network); a background online refresh can only move the user *to* sign-in after the fact if it
//  discovers the session is no longer valid — it never silently claims success while offline.
//

import Foundation

/// Which of sign-in / app-lock / preparing-data / home the app root should show (ADR-0009,
/// ADR-0024 "Data before Home").
enum RootPhase: Equatable {
    case signIn
    case appLock
    /// Between a successful sign-in/unlock and Home: a reference-data sync must complete and the
    /// required datasets (ports/species/gears) must be present on-device before any picker can be
    /// reached — see `completeDataPreparation()` and `DataPreparationViewModel`.
    case preparingData
    case home
}

/// Bundles the four local-session/offline-re-entry store dependencies (ADR-0009/ADR-0022) into
/// one value, keeping `RootSessionCoordinator.init` within SonarCloud's 7-parameter limit
/// (swift:S107) without changing how the class addresses each store individually internally.
struct SessionStores {
    let sessionStore: LocalSessionStoring
    let secretStore: ReentrySecretStoring
    let preferenceStore: BiometricPreferenceStoring
    let verificationStore: SessionVerificationStoring
}

/// Bundles the two MSAL-backed authentication services (sign-in, self-service password reset —
/// ADR-0022/ADR-0027) into one value, for the same reason as `SessionStores` above: keeping
/// `RootSessionCoordinator.init` within SonarCloud's 7-parameter limit (swift:S107) without
/// changing how the class addresses each service individually internally.
struct AuthenticationServices {
    let authenticator: any Authenticating
    let passwordResetter: any PasswordResetting
}

@MainActor
@Observable
final class RootSessionCoordinator {
    private(set) var phase: RootPhase

    private let authenticator: any Authenticating
    /// Exposes the coordinator's single shared `Authenticating` instance so
    /// `CatchRecordServicesFactory` (ADR-0025) can resolve Catch Recording Service bearer tokens
    /// from the *same* signed-in session/MSAL cache, rather than constructing a second
    /// authenticator. Read-only — only `RootSessionCoordinator` itself drives sign-in/sign-out.
    var sharedAuthenticator: any Authenticating { authenticator }
    /// Self-service password reset (ADR-0027), shared with `SignInFlowView` via `makeSignInView()`.
    private let passwordResetter: any PasswordResetting
    private let biometricAuthenticator: BiometricAuthenticating
    private let sessionStore: LocalSessionStoring
    private let secretStore: ReentrySecretStoring
    private let preferenceStore: BiometricPreferenceStoring
    private let verificationStore: SessionVerificationStoring
    private let connectivityMonitor: ConnectivityMonitoring
    private let offlineAccessPolicy: OfflineAccessPolicy
    /// `true` for every `-uiTest*` launch (ADR-0022 §10): skips the background silent-refresh
    /// check, since `FakeAuthenticator`/`UITestStubAuthenticator.restoreSession()` always reports
    /// `.noAccount` (neither fake tracks a session independently of `signIn` having been called),
    /// which would otherwise incorrectly bounce every UI test that seeds a local session straight
    /// to sign-in.
    private let skipsBackgroundVerification: Bool
    /// `true` for every `-uiTest*` launch: a sign-in/unlock moves straight to `.home`, skipping
    /// `.preparingData` entirely (ADR-0024 "Data before Home") — no XCUITest run should ever
    /// depend on live network access to the reference-data API to reach Home.
    private let isUITesting: Bool

    init(
        authServices: AuthenticationServices,
        biometricAuthenticator: BiometricAuthenticating,
        stores: SessionStores,
        connectivityMonitor: ConnectivityMonitoring,
        offlineAccessPolicy: OfflineAccessPolicy = .current,
        skipsBackgroundVerification: Bool = false,
        isUITesting: Bool = LaunchArguments.current.isUITesting
    ) {
        self.authenticator = authServices.authenticator
        self.passwordResetter = authServices.passwordResetter
        self.biometricAuthenticator = biometricAuthenticator
        self.sessionStore = stores.sessionStore
        self.secretStore = stores.secretStore
        self.preferenceStore = stores.preferenceStore
        self.verificationStore = stores.verificationStore
        self.connectivityMonitor = connectivityMonitor
        self.offlineAccessPolicy = offlineAccessPolicy
        self.skipsBackgroundVerification = skipsBackgroundVerification
        self.isUITesting = isUITesting
        self.phase = Self.computeLocalPhase(
            biometricAuthenticator: biometricAuthenticator,
            sessionStore: sessionStore,
            secretStore: secretStore,
            preferenceStore: preferenceStore,
            verificationStore: verificationStore,
            connectivityMonitor: connectivityMonitor,
            offlineAccessPolicy: offlineAccessPolicy,
            isUITesting: isUITesting
        )
    }

    /// Re-evaluates `phase` from current store state — called when returning to the foreground
    /// after backgrounding (ADR-0009 §4), and kicks off a background silent session check
    /// (ADR-0022 §5) that can move the user to sign-in if the session is no longer valid.
    ///
    /// Biometric re-entry is an **optional extra layer of security** (ADR-0009 addendum,
    /// 2026-12): when it isn't active (opted out, unavailable, or not provisioned) but the
    /// session itself is still valid, returning from the background must not bounce the user back
    /// through `.preparingData` — there's nothing to re-lock or re-prepare, so the screen they were
    /// already on (e.g. `.home`) is left alone. The recomputed phase still applies normally for
    /// every other transition (re-locking a biometric-gated session, or moving to `.signIn` when
    /// the session is genuinely no longer valid).
    func refreshPhase() {
        let recomputed = Self.computeLocalPhase(
            biometricAuthenticator: biometricAuthenticator,
            sessionStore: sessionStore,
            secretStore: secretStore,
            preferenceStore: preferenceStore,
            verificationStore: verificationStore,
            connectivityMonitor: connectivityMonitor,
            offlineAccessPolicy: offlineAccessPolicy,
            isUITesting: isUITesting
        )
        if phase == .home, recomputed == .preparingData {
            // Still a valid, non-biometric-gated session — nothing changed that requires
            // re-preparing data or re-locking; stay on `.home`.
        } else {
            phase = recomputed
        }
        guard !skipsBackgroundVerification else { return }
        Task { await verifySessionInBackground() }
    }

    /// Attempts a silent online session refresh and reconciles `phase` with the outcome
    /// (ADR-0022 §5). A no-op if there is no local session to begin with, or if this coordinator
    /// skips background verification (`-uiTest*` launches — see `skipsBackgroundVerification`).
    func verifySessionInBackground() async {
        guard !skipsBackgroundVerification, sessionStore.hasLocalSession() else { return }

        switch await authenticator.restoreSession() {
        case .success:
            try? verificationStore.markVerified(.now)
        case .noAccount, .reauthenticationRequired:
            try? sessionStore.endSession()
            try? secretStore.clearSecret()
            try? verificationStore.clear()
            phase = .signIn
        case .network:
            // Offline: leave `phase` as already computed from the local policy check.
            break
        }
    }

    /// Runs after a successful sign-in: begins the local session, records the verification time,
    /// and — if the user has previously opted in to Face ID re-entry — re-provisions the secret
    /// defensively (idempotent — a no-op if one is already provisioned). Moves to `.preparingData`
    /// (ADR-0024 "Data before Home") rather than straight to `.home`, except for `-uiTest*`
    /// launches, which skip it — no XCUITest run should ever depend on live network access to the
    /// reference-data API to reach Home.
    func handleSignIn(_: AuthenticatedAccount) {
        try? sessionStore.beginSession()
        try? verificationStore.markVerified(.now)
        if preferenceStore.isFaceIDEnabled() {
            try? secretStore.provisionSecret()
        }
        phase = isUITesting ? .home : .preparingData
    }

    /// Signs out (ADR-0022 §9): clears MSAL's cache, the local session marker, the biometric
    /// re-entry secret, and the session-verification time, then returns to the sign-in screen.
    func handleSignOut() {
        Task { await authenticator.signOut() }
        try? sessionStore.endSession()
        try? secretStore.clearSecret()
        try? verificationStore.clear()
        phase = .signIn
    }

    /// Builds a fully-configured `AppLockViewModel` for the app-lock branch of the app root.
    /// Unlocking moves to `.preparingData` (see `handleSignIn`'s doc comment — the same
    /// UI-test-skip rule applies here).
    func makeAppLockViewModel(unlockReason: String) -> AppLockViewModel {
        let viewModel = AppLockViewModel(
            biometricAuthenticator: biometricAuthenticator,
            sessionStore: sessionStore,
            secretStore: secretStore,
            preferenceStore: preferenceStore,
            unlockReason: unlockReason
        )
        viewModel.onUnlocked = { [weak self] in
            guard let self else { return }
            self.phase = self.isUITesting ? .home : .preparingData
        }
        viewModel.onFallbackToSignIn = { [weak self] in self?.phase = .signIn }
        return viewModel
    }

    /// Moves from `.preparingData` to `.home` once the required reference data is present (see
    /// `DataPreparationViewModel`/ADR-0024 "Data before Home"). A no-op from any other phase.
    func completeDataPreparation() {
        guard phase == .preparingData else { return }
        phase = .home
    }

    /// Builds a `SignInFlowView` sharing this coordinator's authenticator and password resetter
    /// (ADR-0027 §8) — the Sign In screen plus the self-service password-reset journey pushed on
    /// top of it.
    func makeSignInView() -> SignInFlowView {
        SignInFlowView(authenticator: authenticator, passwordResetter: passwordResetter, onSignIn: { [weak self] account in
            self?.handleSignIn(account)
        })
    }

    /// Decides the phase from local state only (no network): no local session → sign-in;
    /// otherwise, online presumed reachable (a background check corrects this — see
    /// `verifySessionInBackground()`) or within the offline grace period → fall through to the
    /// biometric re-entry decision; past the grace period while offline → sign-in (ADR-0022 §5).
    ///
    /// Biometric re-entry is an **optional extra layer of security** (ADR-0009 addendum,
    /// 2026-12): a valid session resumes straight to `.preparingData`/`.home` whether or not that
    /// gate is active — only `.offer` adds the app-lock screen on top, and only a genuinely
    /// invalid/expired session ever falls back to `.signIn`.
    private static func computeLocalPhase(
        biometricAuthenticator: BiometricAuthenticating,
        sessionStore: LocalSessionStoring,
        secretStore: ReentrySecretStoring,
        preferenceStore: BiometricPreferenceStoring,
        verificationStore: SessionVerificationStoring,
        connectivityMonitor: ConnectivityMonitoring,
        offlineAccessPolicy: OfflineAccessPolicy,
        isUITesting: Bool
    ) -> RootPhase {
        guard sessionStore.hasLocalSession() else { return .signIn }

        if !connectivityMonitor.isOnline {
            let allowed = offlineAccessPolicy.allowsOfflineAccess(lastVerified: verificationStore.lastVerified())
            guard allowed else { return .signIn }
        }

        let offer = BiometricReentryPolicy.offer(
            hasLocalSession: true,
            preferenceEnabled: preferenceStore.isFaceIDEnabled(),
            availability: biometricAuthenticator.biometricAvailability(),
            secretExists: secretStore.secretExists()
        )
        switch offer {
        case .offer: return .appLock
        case .resumeWithoutBiometrics: return isUITesting ? .home : .preparingData
        case .fallToSignIn: return .signIn
        }
    }
}

// MARK: - Factory

extension RootSessionCoordinator {
    /// Builds the coordinator with real (Keychain/`LocalAuthentication`/MSAL-backed) dependencies,
    /// or deterministic in-memory fakes when a UI-test launch argument requests a specific state
    /// (ADR-0009/ADR-0022) — mirroring the `-uiTest*` launch-arg pattern used elsewhere in the app.
    ///
    /// - Parameter connectivityMonitor: the app-wide connectivity signal (ADR-0019). The real app
    ///   launch (`RecordCatchApp`) must pass its own, already-started `connectivityMonitor` here,
    ///   so `MSALNativeAuthenticator` and this coordinator's offline check observe the *same*
    ///   `NWPathMonitor` instance rather than standing up a second one. Defaults to `nil`, which
    ///   falls back to an always-online stub — fine for tests and for `-uiTest*` launches that
    ///   fall through to this real-store branch (e.g. a bare `-uiTestOffline`, which forces its
    ///   own offline state at the `ConnectivityMonitoring` seam closer to the UI instead; see
    ///   `RecordCatchApp.makeConnectivityMonitor()`).
    static func make(
        launchArguments: LaunchArguments = .current,
        connectivityMonitor: (any ConnectivityMonitoring)? = nil
    ) -> RootSessionCoordinator {
        // Any `-uiTest*` launch forces the authenticator stub (ADR-0022 §10) so no XCUITest run
        // ever depends on network access to a real Entra tenant.
        let resolvedConnectivityMonitor = connectivityMonitor ?? StubConnectivityMonitor(isOnline: true)
        let authenticator: any Authenticating = launchArguments.isUITesting
            ? FakeAuthenticator.makeUITestStub()
            : MSALNativeAuthenticator.make(connectivityMonitor: resolvedConnectivityMonitor)
        // Any `-uiTest*` launch forces the password-resetter stub too (ADR-0027, mirrors
        // ADR-0022 §10), so no XCUITest run ever depends on network access to a real Entra tenant.
        let passwordResetter: any PasswordResetting = launchArguments.isUITesting
            ? UITestStubPasswordResetter()
            : MSALNativePasswordResetter.make(connectivityMonitor: resolvedConnectivityMonitor)

        if launchArguments.contains(.appLockLocked) {
            return RootSessionCoordinator(
                authServices: AuthenticationServices(authenticator: authenticator, passwordResetter: passwordResetter),
                biometricAuthenticator: FakeBiometricAuthenticator(availability: .available(.faceID)),
                stores: SessionStores(
                    sessionStore: InMemoryLocalSessionStore(hasSession: true),
                    secretStore: InMemoryReentrySecretStore(exists: true),
                    preferenceStore: InMemoryBiometricPreferenceStore(initialValue: true),
                    verificationStore: InMemorySessionVerificationStore(storedDate: .now)
                ),
                connectivityMonitor: StubConnectivityMonitor(isOnline: true),
                skipsBackgroundVerification: true,
                isUITesting: launchArguments.isUITesting
            )
        }

        if launchArguments.contains(.appLockFallback) {
            // Biometrics unavailable with preference off/secret unprovisioned no longer forces
            // sign-in (ADR-0009 addendum, 2026-12 — biometrics are an optional extra layer): this
            // fixture now represents a valid session resuming straight through without the
            // biometric gate.
            return RootSessionCoordinator(
                authServices: AuthenticationServices(authenticator: authenticator, passwordResetter: passwordResetter),
                biometricAuthenticator: FakeBiometricAuthenticator(availability: .unavailable(.noBiometryEnrolled)),
                stores: SessionStores(
                    sessionStore: InMemoryLocalSessionStore(hasSession: true),
                    secretStore: InMemoryReentrySecretStore(exists: false),
                    preferenceStore: InMemoryBiometricPreferenceStore(initialValue: false),
                    verificationStore: InMemorySessionVerificationStore(storedDate: .now)
                ),
                connectivityMonitor: StubConnectivityMonitor(isOnline: true),
                skipsBackgroundVerification: true,
                isUITesting: launchArguments.isUITesting
            )
        }

        // Deterministic starting point for Settings/Manage-account UI tests (mirrors
        // `-uiTestResetLanguage`): the real `UserDefaultsBiometricPreferenceStore` persists across
        // launches, and the toggle's "on" path now requires a real (simulator-absent) biometric
        // check, so tests need a known "off" starting value.
        if launchArguments.contains(.manageAccount) || launchArguments.contains(.settings) {
            UserDefaults.standard.removeObject(forKey: UserDefaultsBiometricPreferenceStore.storageKey)
        }

        // Scrubs the real, Keychain-backed session marker/re-entry secret/verification timestamp
        // before this launch's phase is computed (see `.resetSession`'s doc comment) — otherwise a
        // real sign-in performed by an earlier `-uiTestAuthStub` launch (e.g. `SignInUITests`)
        // would persist in the Keychain and leak into every later bare launch in the same
        // simulator run, now that a valid session correctly resumes rather than being masked by
        // the biometric-preference-disabled bug this coordinator used to have (ADR-0009 addendum,
        // 2026-12).
        if launchArguments.contains(.resetSession) {
            try? KeychainLocalSessionStore().endSession()
            try? KeychainReentrySecretStore().clearSecret()
            try? KeychainSessionVerificationStore().clear()
        }

        // Every other `-uiTest*` launch falls through to the real, store-backed coordinator below
        // (still with the authenticator stub from above). Most UI-test launch arguments are
        // handled by `UITestRootView`, which substitutes its own seeded screen *before*
        // `sessionCoordinator.phase` is ever consulted — but a handful (e.g. a bare
        // `-uiTestOffline`) are not, and rely on this coordinator's phase genuinely starting at
        // `.signIn` on a fresh simulator run, exactly as a real first launch would.
        return RootSessionCoordinator(
            authServices: AuthenticationServices(authenticator: authenticator, passwordResetter: passwordResetter),
            biometricAuthenticator: LABiometricAuthenticator(),
            stores: SessionStores(
                sessionStore: KeychainLocalSessionStore(),
                secretStore: KeychainReentrySecretStore(),
                preferenceStore: UserDefaultsBiometricPreferenceStore(),
                verificationStore: KeychainSessionVerificationStore()
            ),
            connectivityMonitor: resolvedConnectivityMonitor,
            isUITesting: launchArguments.isUITesting
        )
    }
}
