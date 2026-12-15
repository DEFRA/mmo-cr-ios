//
//  BiometricReentryPolicy.swift
//  record-catch
//
//  Pure, stateless decision logic for the offline biometric local re-entry gate (ADR-0009). No
//  I/O — trivially unit-testable, per ADR-0001's "pure helper" pattern and this being a
//  security-critical path (100% coverage target — testing.instructions.md).
//

import Foundation

/// Whether the app should offer biometric re-entry, resume a valid session straight through with
/// no extra gate (biometric re-entry is an **optional additional layer of security that the user
/// opts in to** — ADR-0009 addendum, 2026-12; it is never a requirement to keep an already-valid
/// session alive), or require a full sign-in because there is genuinely no valid session to
/// resume.
enum BiometricReentryOffer: Sendable, Equatable {
    /// Offer the biometric lock screen — the user has opted in and biometrics are currently usable.
    case offer
    /// A valid local session exists but the biometric gate isn't active (opted out, biometrics
    /// unavailable, or the re-entry secret isn't provisioned) — resume straight into the app with
    /// no extra prompt. This is **not** a failure: the gate is optional, so its absence must never
    /// force a re-sign-in for an otherwise-valid session (ADR-0009 addendum, 2026-12).
    case resumeWithoutBiometrics(BiometricReentrySkipReason)
    /// No valid local session exists at all — a full sign-in is required.
    case fallToSignIn
}

/// Why the biometric gate itself isn't active, when a valid session is nonetheless being resumed
/// without it (`BiometricReentryOffer.resumeWithoutBiometrics`). Informational only — never shown
/// to the user and never a reason to require sign-in.
enum BiometricReentrySkipReason: Sendable, Equatable {
    case preferenceDisabled
    case biometryUnavailable
    case secretNotProvisioned
}

/// Next app-lock screen state after a biometric evaluation attempt.
enum AppLockOutcome: Sendable, Equatable {
    case unlocked
    /// Still locked, but the user may retry biometrics (e.g. one cancelled/failed attempt).
    case retry(message: AppLockFailureMessage)
    /// Retrying would not help (lockout/unavailable) — drop straight to the sign-in form.
    case fallToSignIn(message: AppLockFailureMessage)
}

/// Perceivable (text + icon, never colour-alone — WCAG 2.2 AA) failure reason shown on the
/// app-lock screen.
enum AppLockFailureMessage: Sendable, Equatable {
    case authenticationFailed
    case biometryLockedOut
    case biometryUnavailable
    case cancelled
}

nonisolated enum BiometricReentryPolicy {

    /// Decides whether to show the app-lock (biometric re-entry) screen, resume a valid session
    /// straight through (biometrics are an optional extra layer — ADR-0009 addendum, 2026-12), or
    /// require sign-in because there is no valid session at all. Order of checks matches
    /// ADR-0009 §1/§8.
    static func offer(
        hasLocalSession: Bool,
        preferenceEnabled: Bool,
        availability: BiometricAvailability,
        secretExists: Bool
    ) -> BiometricReentryOffer {
        guard hasLocalSession else { return .fallToSignIn }
        guard preferenceEnabled else { return .resumeWithoutBiometrics(.preferenceDisabled) }
        guard case .available = availability else { return .resumeWithoutBiometrics(.biometryUnavailable) }
        guard secretExists else { return .resumeWithoutBiometrics(.secretNotProvisioned) }
        return .offer
    }

    /// Maps a biometric evaluation result to the next app-lock state.
    ///
    /// Cancellation/plain authentication failure keeps the user on the lock screen so they can
    /// retry or use the always-visible manual fallback link; lockout and unavailability drop
    /// straight to sign-in since retrying biometrics would not help (ADR-0009 §4).
    static func nextState(afterEvaluation result: Result<Void, Error>) -> AppLockOutcome {
        switch result {
        case .success:
            return .unlocked
        case .failure(let error):
            guard let biometricError = error as? BiometricError else {
                return .retry(message: .authenticationFailed)
            }
            switch biometricError {
            case .biometryLockedOut:
                return .fallToSignIn(message: .biometryLockedOut)
            case .biometryNotAvailable, .biometryNotEnrolled, .passcodeNotSet:
                return .fallToSignIn(message: .biometryUnavailable)
            case .userCancelled, .systemCancelled, .userFallback:
                return .retry(message: .cancelled)
            case .authenticationFailed, .other:
                return .retry(message: .authenticationFailed)
            }
        }
    }
}
