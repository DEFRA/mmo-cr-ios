//
//  SignInUITests.swift
//  record-catchUITests
//
//  Journey test for the UI-only Sign In screen driven by accessibility identifiers.
//

import XCTest

final class SignInUITests: XCTestCase {

    private enum ID {
        static let heading = "SignIn.heading"
        // NOTE: There is no `SignIn.passwordField` identifier. `TextInputField` is a
        // composite and an outer identifier is swallowed by the inner secure input,
        // so the password field is addressed via `TextInputField.secureInput`.
        static let signIn = "SignIn.signInButton"
        static let forgotten = "SignIn.forgottenPasswordLink"
        static let createAccount = "SignIn.createAccountLink"
        static let trouble = "SignIn.troubleHeading"
        static let languageToggle = "Header.languageToggle"
        static let secureInput = "TextInputField.secureInput"
        static let homeCreateRecord = "Home.createRecordButton"
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Finds an element by accessibility identifier regardless of its exposed type.
    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    func test_signInScreen_showsExpectedElements() {
        let app = XCUIApplication()
        app.forwardReferenceDataAPIToken()
        app.launch()

        XCTAssertTrue(app.staticTexts[ID.heading].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons[ID.signIn].exists)
        XCTAssertTrue(app.staticTexts[ID.trouble].exists)
        XCTAssertTrue(app.buttons[ID.forgotten].exists)
        XCTAssertTrue(app.buttons[ID.createAccount].exists)
    }

    @MainActor
    func test_signInButton_navigatesToHome_withEmptyForm() {
        // DEMO-ONLY BYPASS: no real auth exists yet, so tapping "Sign in" always
        // succeeds and continues to Home regardless of what's in the form.
        let app = XCUIApplication()
        app.forwardReferenceDataAPIToken()
        app.launch()

        app.buttons[ID.signIn].tap()

        // An empty form never reaches the authenticator (ADR-0022 §3/§8): it fails local
        // validation first, so "Sign in" stays on screen with inline errors rather than
        // navigating anywhere. This mirrors `test_signInButton_navigatesToHome_withFilledForm`'s
        // real, validated path below.
        XCTAssertTrue(
            element(app, ID.trouble).exists,
            "An empty form should stay on the Sign In screen rather than navigate to Home"
        )
    }

    @MainActor
    func test_languageToggle_changesVisibleCopy() {
        let app = XCUIApplication()
        app.launchArguments += ["-uiTestResetLanguage"]
        app.forwardReferenceDataAPIToken()
        app.launch()

        let heading = app.staticTexts[ID.heading]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertEqual(heading.label, "Sign in")

        app.buttons[ID.languageToggle].tap()

        // Welsh copy for the heading.
        XCTAssertTrue(
            app.staticTexts["Mewngofnodi"].waitForExistence(timeout: 5),
            "Heading should switch to Welsh copy after toggling language"
        )
    }

    @MainActor
    func test_signInButton_navigatesToHome_withFilledForm() {
        let app = XCUIApplication()
        app.forwardReferenceDataAPIToken()
        // Routes real sign-in through `FakeAuthenticator.makeUITestStub()` (ADR-0022 §10) instead
        // of the real Entra tenant: any email outside its three reserved test addresses succeeds
        // immediately, so this exercises the real validate → authenticate → navigate path
        // end-to-end without a live network dependency.
        app.launchArguments += ["-uiTestAuthStub"]
        app.launch()

        // This is the only test in this file that completes a real sign-in, which persists a real
        // session marker in the Keychain (only the authenticator is faked — see `-uiTestAuthStub`'s
        // doc comment). Scrub it once the test's own assertions are done, via a fresh launch with
        // `-uiTestResetSession`, so it never leaks into a later test's bare `app.launch()` in the
        // same simulator run (ADR-0009 addendum, 2026-12 — a valid session now correctly resumes
        // rather than being masked by the biometric-preference-disabled bug this used to rely on).
        addTeardownBlock {
            let cleanupApp = XCUIApplication()
            cleanupApp.launchArguments += ["-uiTestResetSession"]
            cleanupApp.launch()
        }

        // Type a valid-shaped email + password to demonstrate the form still
        // accepts input, but the sign-in bypass ignores it either way.
        let email = app.textFields.firstMatch
        XCTAssertTrue(email.waitForExistence(timeout: 5))
        email.tap()
        email.typeText("skipper@example.com")

        let password = app.secureTextFields[ID.secureInput]
        XCTAssertTrue(password.waitForExistence(timeout: 5))
        password.tap()
        password.typeText("TestPassword123")

        app.buttons[ID.signIn].tap()

        XCTAssertTrue(
            element(app, ID.homeCreateRecord).waitForExistence(timeout: 5),
            "Tapping Sign in should navigate to Home with a filled form"
        )
    }

    @MainActor
    func test_signInAfterSignOut_alwaysReturnsToHomeTab() {
        // Regression guard: `tabRouter.selection` is owned by `RecordCatchApp` and previously
        // persisted across a sign-out/sign-in cycle within the same app session, so a user who
        // signed out from the Settings tab and signed back in landed on Settings instead of
        // Home — even though `sessionCoordinator.phase` had correctly reached `.home`. Every
        // arrival at Home must now reset the selected tab (see `RecordCatchApp`'s
        // `.onChange(of: sessionCoordinator.phase)`).
        let app = XCUIApplication()
        app.launchArguments += ["-uiTestResetLanguage", "-uiTestAuthStub"]
        app.forwardReferenceDataAPIToken()
        app.launch()

        // Mirrors `test_signInButton_navigatesToHome_withFilledForm`'s teardown: this test signs
        // in twice, so scrub the real Keychain-backed session afterwards (see that test's doc
        // comment for why).
        addTeardownBlock {
            let cleanupApp = XCUIApplication()
            cleanupApp.launchArguments += ["-uiTestResetSession"]
            cleanupApp.launch()
        }

        signIn(app, email: "skipper@example.com", password: "TestPassword123")
        XCTAssertTrue(
            element(app, ID.homeCreateRecord).waitForExistence(timeout: 5),
            "Sign in should land on the Home tab"
        )

        // Switch to Settings and sign out.
        app.tabBars.buttons["Your settings"].tap()
        let signOutLink = element(app, "Settings.link.signOut")
        XCTAssertTrue(signOutLink.waitForExistence(timeout: 5))
        signOutLink.tap()

        let confirm = element(app, "Settings.signOutConfirm.confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()

        XCTAssertTrue(
            app.staticTexts[ID.heading].waitForExistence(timeout: 5),
            "Confirming sign out should return to the Sign In screen"
        )

        // Sign back in and assert Home — not Settings — is showing.
        signIn(app, email: "skipper@example.com", password: "TestPassword123")

        XCTAssertTrue(
            element(app, ID.homeCreateRecord).waitForExistence(timeout: 5),
            "Signing back in should always land on the Home tab, never wherever the tab bar was left"
        )
        XCTAssertFalse(
            app.staticTexts["Your settings"].exists,
            "Signing back in should not leave the Settings tab selected"
        )
    }

    /// Fills and submits the Sign In form.
    private func signIn(_ app: XCUIApplication, email: String, password: String) {
        let emailField = app.textFields.firstMatch
        XCTAssertTrue(emailField.waitForExistence(timeout: 5))
        emailField.tap()
        emailField.typeText(email)

        let passwordField = app.secureTextFields[ID.secureInput]
        XCTAssertTrue(passwordField.waitForExistence(timeout: 5))
        passwordField.tap()
        passwordField.typeText(password)

        app.buttons[ID.signIn].tap()
    }

    @MainActor
    func test_forgottenPasswordLink_opensPasswordResetJourney() {
        // "Forgotten your password?" now opens the self-service reset journey (ADR-0027,
        // supersedes ADR-0022 §8's inert link) — see `ForgottenPasswordUITests` for full coverage
        // of that journey.
        let app = XCUIApplication()
        app.forwardReferenceDataAPIToken()
        app.launch()

        let forgotten = app.buttons[ID.forgotten]
        XCTAssertTrue(forgotten.waitForExistence(timeout: 5))
        forgotten.tap()

        XCTAssertTrue(
            app.staticTexts["PasswordReset.heading"].waitForExistence(timeout: 5),
            "Tapping 'Forgotten your password?' should open the Reset your password screen"
        )
    }

    @MainActor
    func test_createAccountLink_remainsInert() {
        // "Create an account" stays a disclosure-only link (AC9 of the forgotten-password ticket
        // leaves account creation out of scope) — separate from the forgotten-password link above.
        let app = XCUIApplication()
        app.forwardReferenceDataAPIToken()
        app.launch()

        let createAccount = app.buttons[ID.createAccount]
        XCTAssertTrue(createAccount.waitForExistence(timeout: 5))
        createAccount.tap()

        XCTAssertTrue(app.staticTexts[ID.heading].exists)
    }

    @MainActor
    func test_createAccountLink_expandsAndCollapsesHelpContent() {
        let app = XCUIApplication()
        app.launchArguments += ["-uiTestResetLanguage"]
        app.forwardReferenceDataAPIToken()
        app.launch()

        let createAccount = app.buttons[ID.createAccount]
        XCTAssertTrue(createAccount.waitForExistence(timeout: 5))

        // Collapsed by default: the vessel owner / skipper guidance is not yet on screen.
        XCTAssertFalse(app.staticTexts["Vessel owner:"].exists)

        createAccount.tap()

        XCTAssertTrue(app.staticTexts["Vessel owner:"].waitForExistence(timeout: 5))
        XCTAssertTrue(
            app.staticTexts["You will receive an email invitation to register when your vessel is added to the system."].exists
        )
        XCTAssertTrue(app.staticTexts["Skipper or agent:"].exists)
        XCTAssertTrue(app.staticTexts["Ask your vessel owner to add you. They can do this from their account."].exists)

        createAccount.tap()

        // Collapses again: content leaves the accessibility tree.
        XCTAssertFalse(app.staticTexts["Vessel owner:"].exists)
    }
}
