# ADR 0009 — Offline biometric local re-entry (app-lock gate)

- Status: Accepted
- Date: 2026-08
- Deciders: iOS engineering (security-reviewed)
- Context tags: security, authentication, offline-first, native-iOS, accessibility

## Context

ADR-0007 §3 introduced a **UI-only** Face ID preference toggle on "Manage your account" and
explicitly deferred real biometrics behind "a dedicated, security-reviewed ADR" covering
`LAContext` policy selection, Keychain-backed storage keyed to biometric enrolment, graceful
fallback, and the `NSFaceIDUsageDescription` string. This ADR is that follow-up.

There is still **no real backend authentication** in this app (`SignInViewModel`/`SignInView`
call `onSignIn()` unconditionally with no network call, credential, or session object). The
requested feature is explicitly scoped as **local re-entry only**: after a user completes the
(currently stubbed) sign-in once, Face ID/Touch ID should let them re-enter the app on relaunch
or after backgrounding, **fully offline**, instead of redoing the sign-in form. It is **not**
backend credential replay or token refresh — there is no real credential to protect yet.

## Decision

### 1. Two Keychain items — what is actually stored, and why

Because there is no real backend credential, we deliberately store no "authentication secret" of
external value. Instead:

- **Session marker** — a small, non-secret flag meaning "a local session was established on this
  device" (`kSecClassGenericPassword`, `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, **no**
  access-control/biometric flags). Cheap, always-readable; drives the root-view branch between
  "show sign-in" and "show app-lock/home".
- **Biometric re-entry secret** — a locally generated, random 32-byte value
  (`kSecClassGenericPassword`, `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly`, access control
  `SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
  .biometryCurrentSet, &error)`). Retrieving it triggers the Secure Enclave-backed biometric
  prompt; a successful read is the actual re-entry gate. **Its value is opaque and never used for
  anything else** — only its biometric-gated *retrievability* is meaningful. Requires a device
  passcode to exist (implied by `WhenPasscodeSet…`); if none is set, biometric re-entry is not
  offered and the app falls back to the sign-in form.

Neither item is synced to iCloud (`ThisDeviceOnly`), keeping the design fully offline and
device-local, per the DEFRA offline-first and data-at-rest requirements.

### 2. `LAContext` policy — biometrics only, sign-in form as the guaranteed fallback

We use **`.deviceOwnerAuthenticationWithBiometrics`** (biometrics only, no device-passcode
fallback baked into the `LAContext` evaluation) for the pre-flight availability check and the
Settings enable-time enrolment check.

**Alternative considered and rejected:** `.deviceOwnerAuthentication` (adds a device-passcode
fallback inside `evaluatePolicy`). Rejected because the app already provides its own guaranteed
fallback — the existing sign-in form — so a second, device-passcode fallback would duplicate that
path and blur "biometric re-entry" semantics for no benefit.

The **actual security gate is the Keychain-item read** bound to `.biometryCurrentSet`, not a bare
`evaluatePolicy` call. Per OWASP MASTG (MASVS-AUTH, MASTG-TEST-0064), `evaluatePolicy` alone can be
bypassed via runtime instrumentation (e.g. Objection/Frida hooking); a Keychain item protected by a
`SecAccessControl` biometry flag is the MASVS-AUTH-preferred, non-bypassable approach because the
Secure Enclave itself enforces the check to release the item.

### 3. Enrolment-change invalidation — `.biometryCurrentSet`, not `.biometryAny`

We use `kSecAccessControlBiometryCurrentSet` (via `SecAccessControlCreateFlags.biometryCurrentSet`)
so that **adding, removing, or re-enrolling a fingerprint or face automatically invalidates** the
stored re-entry secret (Apple, *SecAccessControlCreateFlags*; OWASP MASTG-TEST-0064). Only the
biometric identities enrolled at the time the secret was provisioned can unlock it. On invalidation
the read fails (`errSecAuthFailed`/similar), the app treats this exactly like "no valid secret" and
forces a full sign-in, re-provisioning the secret afterwards if the preference is still on.
`.biometryAny` was rejected as it survives re-enrolment and is therefore weaker.

### 4. Lock lifecycle

The app-lock screen is shown (when eligible — see §6) on cold launch and whenever the app returns
to the foreground from the background (`scenePhase` transition to `.active` from `.background`).
No auto-unlock timeout/grace period in this phase (kept simple and secure by default); a grace
period can be added later as a product decision without changing this security design.

### 5. `NSFaceIDUsageDescription`

ADR-0007 §3 deliberately omitted `INFOPLIST_KEY_NSFaceIDUsageDescription` because no real
biometric API was called. This ADR **adds it now**, since `LAContext.evaluatePolicy` is genuinely
invoked. Proposed copy (EN): *"We use Face ID to let you sign back in to your catch records
quickly and securely on this device."* Welsh copy is a `needs_review` placeholder pending
translation sign-off, consistent with every other string in this codebase.

### 6. Offline / ATS posture

`LocalAuthentication` and Keychain/Secure Enclave operations are entirely on-device; the re-entry
path makes **zero network calls**, satisfying the user's explicit offline requirement and the
DEFRA offline-first mandate. ATS/TLS posture is unaffected — no new endpoints are introduced.

### 7. Relationship to the still-outstanding real backend auth

This is recorded as a **standing forward obligation**, not a blocker: when real backend
authentication (OAuth2/OIDC, refresh tokens) lands, this local-only design must be revisited so
the Keychain re-entry item wraps a real refresh token (or equivalent) under the same
`.biometryCurrentSet` access-control design, rather than an opaque locally-generated marker. Until
then, this feature must not be mistaken for real authentication — it gates access to local app
state only.

### 8. Settings toggle becomes the real opt-in switch

The existing "Manage your account" Face ID toggle (`BiometricPreferenceStoring`,
`ManageAccountViewModel.faceIDEnabled`) becomes the **real** opt-in switch for this feature.
Turning it **on** now requires a live, successful biometric evaluation before the preference is
persisted and the re-entry secret is provisioned; a failed/unavailable/cancelled check leaves the
preference untouched and surfaces an accessible inline error (never a silent no-op). Turning it
**off** clears the stored re-entry secret and persists the preference as before. This reconciles
ADR-0007 §3 and `docs/design-specs/manage-account.md` deviation #3, both of which flagged this
toggle as **not yet real** pending this ADR.

## Consequences

- A new `Core/Security/` module provides a testable abstraction over `LAContext` and Keychain
  (`BiometricAuthenticating`, `KeychainStoring`, `LocalSessionStoring`, `ReentrySecretStoring`), so
  view models are unit-tested against fakes — no test can exercise real Secure Enclave matching in
  CI or the simulator; a real-device manual QA matrix is required before beta (Face ID device,
  Touch ID device, no-biometrics device, locked-out device, enrolment-changed device, no-passcode
  device).
- `record_catchApp.swift`'s single `isSignedIn` flag becomes a small state machine seeded from the
  session marker + preference + biometry availability, always able to fall back to the existing
  sign-in form — never a dead end.
- The Manage-account Face ID toggle stops being a "does nothing" stub and is reconciled in the same
  change as this ADR (ADR-0007 §3 and the manage-account design spec's deviation #3 are updated to
  point here).
- `NSFaceIDUsageDescription` is added for the first time in this codebase.
- **Standing obligation:** when real backend auth lands, revisit this design per §7.

## Addendum (2026-11): §7's standing obligation is partially answered

ADR-0022 (Entra External ID native authentication) replaces the unconditional sign-in stub with
real authentication and adds a 14-day (originally 7, briefly 10; see ADR-0022's 2026-12
addenda) offline grace period evaluated against a genuine Entra
session, not an unconditional local marker. The biometric re-entry gate described above is
unchanged and still runs on top of that session. Wrapping the re-entry secret itself around the
real refresh token (rather than today's opaque locally-generated value) remains outstanding and is
carried forward as a standing obligation in ADR-0022's Consequences.

## Addendum (2026-12): biometric re-entry is an optional extra layer, not a requirement to resume

**Correction to this ADR's original decision table.** `BiometricReentryPolicy.offer` and
`RootSessionCoordinator.computeLocalPhase` previously treated every reason the biometric gate
wasn't active — preference turned off, biometrics unavailable/not enrolled, or the re-entry secret
not (yet) provisioned — identically to "no local session at all": all four collapsed to
`.fallToSignIn` and forced the user back to the full sign-in form. In practice this meant a user
who had **never opted in** to Face ID/Touch ID re-entry was asked to sign in again on *every* cold
launch and every return from the background, even though their underlying Entra session (ADR-0022
§5's 14-day offline grace period / online silent refresh) was still perfectly valid. That is not
what this ADR intended and is not the product requirement: biometric re-entry was always meant to
be **optional, additional** security a user chooses to turn on — never a precondition for keeping
an already-valid session.

**Decision:** `BiometricReentryOffer` now distinguishes the two situations:

- **No local session at all** (`sessionStore.hasLocalSession() == false`) → `.fallToSignIn`. This is
  the only case that still forces the sign-in form from this policy.
- **A valid local session exists but the biometric gate isn't active** (preference off, biometrics
  unavailable, or the secret isn't provisioned) → `.resumeWithoutBiometrics(reason)`. The app
  resumes straight into `.preparingData`/`.home` — the same destination a successful biometric
  unlock would reach — with no extra prompt. This is not treated as a failure anywhere in the
  stack: `RootSessionCoordinator.computeLocalPhase`, `RootSessionCoordinator.refreshPhase` (the
  foreground re-check) and `AppLockViewModel.evaluateOffer` (the defensive re-check on the app-lock
  screen itself) all resume rather than sign out.
- Only a session that is **genuinely no longer valid** — no local session marker, or offline past
  the ADR-0022 §5 grace period, or an online silent refresh reporting
  `.reauthenticationRequired`/`.noAccount` (`RootSessionCoordinator.verifySessionInBackground`) —
  still returns the user to sign-in. Those checks are unchanged by this addendum.
- `RootSessionCoordinator.refreshPhase()` additionally never re-derives `.home` back down to
  `.preparingData` on a foreground transition for a non-biometric-gated session — there is nothing
  to re-lock or re-prepare, so the screen the user was already on is left alone. The lock lifecycle
  in §4 above (re-showing the app-lock screen itself on every foreground) still applies exactly as
  written, but only when the biometric gate is actually active for that session.

This does not change the opt-in mechanics of §8 (turning the Settings toggle on still requires a
live successful biometric evaluation before the preference is persisted) or the Keychain/Secure
Enclave design in §1–§3. It only corrects what happens when the gate is **not** active: resume,
don't sign out.

## References


- Apple, *Logging a User into Your App with Face ID or Touch ID* —
  https://developer.apple.com/documentation/localauthentication/logging-a-user-into-your-app-with-face-id-or-touch-id
- Apple, *LAPolicy* — https://developer.apple.com/documentation/localauthentication/lapolicy
- Apple, *Accessing Keychain Items with Face ID or Touch ID* —
  https://developer.apple.com/documentation/localauthentication/accessing-keychain-items-with-face-id-or-touch-id
- Apple, *SecAccessControlCreateFlags* —
  https://developer.apple.com/documentation/security/secaccesscontrolcreateflags
- Apple, *Restricting Keychain Item Accessibility* —
  https://developer.apple.com/documentation/security/restricting-keychain-item-accessibility
- OWASP MASTG, *Testing Biometric Authentication* (MASVS-AUTH, MASTG-TEST-0064) —
  https://mas.owasp.org/MASTG/tests/ios/MASVS-AUTH/MASTG-TEST-0064/
- OWASP MASVS — https://mas.owasp.org/MASVS/
- ADR-0001 (architecture pattern), ADR-0007 (Settings navigation and the deferred Face ID stub).
