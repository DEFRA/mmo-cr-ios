# Offline access & sign-in — platform parity reference

**Audience:** the Android developer, to match this behaviour on Android. This is a plain-English
summary of decisions already made for iOS — not a spec for Android to copy code from, since MSAL,
Keychain and the data layer are iOS-specific. Match the **behaviour and numbers**, using whatever
the equivalent Android building blocks are (Microsoft Authentication Library (MSAL) for Android,
Android Keystore/EncryptedSharedPreferences, BiometricPrompt, Room/SQLite, WorkManager, etc.).

**Source of truth:** [`docs/adr/0022-entra-external-id-native-authentication.md`](../adr/0022-entra-external-id-native-authentication.md)
and its 2026-12 addendum, plus [`docs/adr/0009-offline-biometric-local-reentry.md`](../adr/0009-offline-biometric-local-reentry.md)
and the catch-record submission queue ADR. Where this document and an ADR disagree, the ADR wins.

---

## 1. The three things that are offline-first, and how they differ

| | What it is | Where the "last known good" state lives | What happens offline |
|---|---|---|---|
| **A. Signing in** | Email + password against Microsoft Entra External ID (CIAM tenant), via MSAL's **Native Authentication** SDK (no browser/redirect) | MSAL's own encrypted token cache | Cannot sign in for the first time offline — there's nothing to authenticate against |
| **B. Staying signed in** | A previously-authenticated session continuing to work without connectivity | A single **"last verified online" timestamp**, not a token | Works for up to a fixed number of days since the last successful online check (see §2) |
| **C. Using the app day to day** (recording catches, reference data) | All screens/data work from on-device storage; network calls are best-effort | The on-device store (reference data cache + a local submission queue) | Full read/write access to already-downloaded reference data and draft catch records; new catch records queue locally and send automatically once back online |

These are three separate mechanisms. A does not need to succeed today for B and C to keep working
(that's the whole point of offline-first) — B and C depend on **having signed in at least once
before**, not on being online **now**.

---

## 2. Sign-in and the offline grace period (A + B)

### How sign-in works

1. User enters email + password on the Sign In screen.
2. The app calls Entra directly (no in-app browser). Possible outcomes:
   - **Success** → signed in.
   - **Invalid credentials** → one generic message, deliberately the same whether the email
     doesn't exist, the username is malformed, or the password is wrong. This stops the screen
     being used to find out which email addresses have accounts — **never show separate messages
     for "no such user" vs "wrong password".**
   - **No network** → a "check your connection" message; sign-in is not attempted at all.
   - **Anything else** (MFA step, browser-required step, rate-limited/locked out, etc.) → one
     generic "service unavailable" message. This app's sign-in screen does not support MFA email
     codes — only "Email with password" needs to be configured on the Entra side.
   - **Not configured** → if this build's Entra client ID/tenant aren't set up yet, sign-in says so
     rather than silently failing or falling back to a different backend.
3. A password is held in memory only for the duration of the attempt and is never written to disk,
   never logged.

### Staying signed in (the offline grace period)

- **Current value: 14 days** (`OfflineAccessPolicy.current`, changed from 7 days in 2026-12,
  briefly 10 days on the same day, approved by Daniele).
- **What starts/resets the 14-day clock:** any successful **online** check — the original
  sign-in, or a silent background token refresh that succeeds. The app stores only the **UTC
  timestamp** of that moment, nothing else.
- **What the app checks, every app launch and every return to the foreground:**
  1. No session recorded on this device at all → show Sign In.
  2. Device appears online → try a silent, invisible token refresh in the background.
     - Succeeds → reset the 14-day clock to now; proceed (to biometric unlock or straight to the
       app — see §3).
     - Fails because the refresh token itself is expired/revoked (e.g. the user's password was
       changed elsewhere, an admin revoked sessions) → clear the local session and show Sign In.
     - Fails because there's no connectivity after all → fall through to the offline check below
       without claiming success.
  3. Device is offline → check the stored timestamp:
     - **Within 14 days** → proceed (to biometric unlock or straight to the app).
     - **More than 14 days ago, or never recorded** → show Sign In. (The user genuinely can't sign
       in again until they're back online — that's expected.)
- **Important: this "online" check never blocks app launch.** The offline/local decision above is
  made instantly, synchronously, from stored state. The background refresh runs *after* the app
  has already decided what to show, and can only ever **move the user to Sign In later** if it
  discovers the session is no longer valid — it never pretends to have confirmed anything while
  genuinely offline.
- **Clock-tampering guard:** if the stored "last verified" timestamp is somehow *after* the
  device's current clock (e.g. someone wound the clock back), that is treated as **not verified at
  all**, never as "still fresh". A manipulated clock must never be usable to extend offline access.
- **This check currently only runs at launch and on return to the foreground** — not continuously
  while the app is in active, continuous offline use for many days without ever backgrounding.
  (Flagged as a known gap on iOS too; not yet fixed.)

### What this depends on in the Entra tenant, and why it isn't configurable per-app

These are **Microsoft Entra platform defaults**, not settings this app controls:

| Token | Typical lifetime | Configurable? |
|---|---|---|
| Access token | ~60–90 minutes | Yes, via a Graph API policy (10 min – 1 day); no portal UI |
| ID token | ~1 hour | Same policy as access token |
| Refresh token | **90 days of inactivity**, extended every time it's used, no maximum age | **No** — not configurable since Jan 2021. Use Conditional Access "sign-in frequency" instead if a shorter forced re-auth is wanted |

**Two things worth confirming with the Entra tenant team so Android matches iOS exactly:**
1. The app's sign-in flow must be **"Email with password"**, not an email one-time-passcode flow
   — the OTP flow issues a **24-hour** refresh token instead of 90 days, which would make the app
   force a re-sign-in far more often than the advertised 14-day offline window suggests.
2. Any Conditional Access **sign-in frequency** set on this app registration should be **≥ 14
   days** — otherwise a user who reconnects on, say, day 11 could be bounced to Sign In by Entra
   even though the app's own offline policy would have let them straight in.

Both access and refresh tokens are **never read into application code** beyond what the auth SDK
needs internally — this app never stores, logs, or inspects a token value itself. Only the
"last verified" timestamp is app-owned state.

### What a 14-day offline session can and can't do

- **Can:** open the app, see previously-downloaded reference data (ports/species/gears/vessels),
  create and edit draft catch records, see already-queued submissions.
- **Can't:** submit a catch record to the backend (needs a live token — see §4), re-sync reference
  data, perform any other network call. These simply queue/fail gracefully, never crash or lose
  data (see §4).

---

## 3. Local app-lock (biometric re-entry) — separate from the Entra session

This is a convenience layer **on top of** an already-valid local/offline session (§2) — it is not
itself a form of authentication with the backend.

- Opt-in: a Settings toggle turns on Face ID (or platform equivalent — e.g. BiometricPrompt with
  `BIOMETRIC_STRONG` on Android) for returning to the app instead of retyping the password.
- When a local session exists **and** is still within the 14-day window **and** the user opted in
  **and** biometrics are currently enrolled and available, the app shows a biometric unlock screen
  instead of the sign-in form on relaunch/foreground.
- Any of those conditions failing (biometrics not enrolled, toggle off, no session, past the
  14-day window) falls through to the normal Sign In form instead — never silently stuck.
- A locally-generated, opaque secret (not a real credential, not derived from any token) is stored
  behind the platform's **"re-provision if biometric enrolment changes"** protection
  (`.biometryCurrentSet` on iOS; Android's equivalent is invalidating keys on
  `BiometricManager`/`KeyGenParameterSpec.setInvalidatedByBiometricEnrollment(true)`). If someone
  adds a new fingerprint/face to the device, the stored secret becomes unusable and the user falls
  back to the sign-in form.
- **Known gap on iOS (not yet fixed):** this biometric secret is not yet cryptographically tied to
  the real Entra refresh token — it only gates *whether the UI shows the unlock screen*, not the
  token itself. Build Android the same way for parity (do not try to "do it properly" on Android
  only), and track parity when the iOS fix lands.
- A cancelled/failed biometric attempt lets the user retry or fall back to the sign-in form
  manually; biometric lockout or unavailability drops straight to the sign-in form (retrying
  wouldn't help).

---

## 4. Day-to-day offline use: reference data + the submission queue

### Reference data (ports, species, gears, vessels)

- Downloaded and cached on-device; every picker/search reads from the local cache, never live from
  the network.
- Synced opportunistically: on reaching the signed-in home screen, on returning to the foreground,
  and when connectivity comes back — each attempt is throttled to **no more than once every 15
  minutes** except the "just signed in" and manual-retry cases, which always run regardless of the
  throttle.
- If a sync fails (offline, or a real backend error), the app keeps working with whatever is
  already on-device and shows a dismissible, non-blocking status banner — it never blocks the UI
  or clears existing data because of a failed sync.
- The app will not show its Home screen at all until the required datasets have been synced **at
  least once** since install (ports/species/gears must additionally be non-empty).

### Submitting a catch record

- A catch record is always **saved to the local device first**, before any network attempt is
  made — so a record is never lost even if the app is closed or crashes immediately after.
- Submission is attempted immediately if the device is online; otherwise it queues.
- Automatic retry triggers: connectivity restored, app returns to the foreground, reaching the
  Home screen.
- The UI is always truthful about state: a record only shows as "submitted" once the backend has
  actually confirmed it — never shown as submitted speculatively.
- Retryable failures (offline, a transient server error, **and** an expired/not-yet-refreshed
  sign-in token) leave the record queued and keep retrying automatically — an auth problem is
  never treated as something the user must fix by hand; it resolves itself once the normal
  background session refresh restores a valid token.
- Non-retryable failures (the record's own data is invalid/incomplete) revert the record to an
  editable "Draft" state with an inline error, rather than leaving it silently stuck.
- Each submission attempt cycle reuses the same idempotency key across retries, so a retried
  request can never create a duplicate record if an earlier response was simply lost in transit.
- Conflicts (another device/session changed the same record) are retried once against the
  record's latest version before being surfaced as a real conflict.

---

## 5. Numbers to match, at a glance

| Setting | Value | Where it's enforced |
|---|---|---|
| Offline sign-in grace period | **14 days** | App-side, from a stored "last verified" timestamp |
| Reference-data sync throttle | 15 minutes between non-forced attempts | App-side |
| Password-reset code "give up" backstop | 6 minutes (deliberately longer than Entra's advertised 5-minute code lifetime, acts only as a backstop) | App-side |
| New password length | 8–256 characters, ≥3 of 4 character classes | Entra's combined password policy — mirror in any client-side validation, but Entra is authoritative |
| Access/ID token lifetime | ~60–90 min / ~1 hour (Entra default, not app-controlled) | Entra tenant |
| Refresh token lifetime | 90 days of inactivity, no max age (Entra default) | Entra tenant — **must stay ≥ 14 days**, and the sign-in flow must not be the 24-hour OTP variant |
| Submission retry timeout per attempt | 20 seconds before falling back to "queued" | App-side |

---

## 6. What's explicitly *not* required to match

- The exact Keychain/Keystore API shape — only the **security properties** matter: secrets never
  leave secure, on-device, non-iCloud/non-cloud-backed storage; the biometric-gated item is
  invalidated when enrolment changes.
- MSAL's internal cache format — Android's MSAL library manages its own cache; this app never
  reads a token value out of it on either platform.
- Exact retry/backoff timing for individual HTTP calls, as long as the **outcomes** (queued vs.
  failed-permanently vs. submitted) and the **never-lose-data** guarantee match.

---

## Open items / things to confirm before Android sign-off

1. Confirm with the Entra tenant team: sign-in flow is "Email with password" (not OTP), and any
   Conditional Access sign-in frequency on this app registration is ≥ 14 days.
2. The 14-day check only runs at launch/foreground on iOS, not continuously — decide whether
   Android should match this exactly or close the gap (and if closed on Android first, also raise
   it for iOS parity).
3. The biometric secret ↔ refresh-token binding gap (§3) is a known, tracked iOS limitation —
   match it on Android for now rather than building something stronger, to avoid a security-model
   mismatch between platforms.
