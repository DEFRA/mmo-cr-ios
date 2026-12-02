# ADR 0025 — Catch Recording Service connector (catch-record lifecycle + vessel favourites)

- Status: Accepted
- Date: 2026-11
- Deciders: iOS engineering
- Context tags: networking, architecture, security, native-iOS

## Context

The Catch Recording Service (its own OpenAPI 3.1 spec — see
`docs/api/catch-recording-service-openapi.yaml`) is a **separate backend** from the reference-data
API already connected in [ADR-0018](0018-reference-data-api-connector-and-build-time-configuration.md).
It owns the catch-record lifecycle (create a draft, retrieve, complete-replace, per-section
save/patch, abandon, history, submit, list submissions, resume editing a submitted record) and a
vessel's favourite gears/species/ports.

This ADR adds a **connector-only** `URLSession`-backed client for this service, following the same
architecture ADR-0018 established for the reference-data connector: `HTTPPerforming` +
`APIConfiguration` + `AuthTokenProviding`, mapped into the shared `APIError` type. **Nothing in this
change wires the connector to any screen, view model, or the local draft store** —
`CatchRecordServicesFactory` builds the three services at app launch purely so a future feature has
a ready construction path; see §7.

Explicitly out of scope for this change (see the spec's own exclusions and the agreed scope):

- The single hard-coded example-record route under `/example-data/{id}`.
- ~~Downloading a submission artifact's binary content~~ — now in scope, see the "Update (2026-12)"
  section below. Only the metadata-only listing route was connected by this change.
- `GET /v1/catch-records/{id}/completion` (a derived read-model not required yet).
- The skippers routes (no screen exists that needs them yet).
- Moving the existing on-device favourites providers (`FavouriteGearProviding`/
  `FavouriteSpeciesProviding`/`FavouritePortsProviding`, ADR-0004) to be server-backed by this
  connector — that is a distinct, future piece of work.
- Offline queuing/retry of mutations through this connector (the app's general offline-first queue
  pattern, per `swift-swiftui.instructions.md`, is adopted when a real screen starts calling it).

## Decision

### 1. Same architecture as the reference-data connector, in its own `CatchRecord/` folder

`record-catch/Core/Networking/CatchRecord/` holds:

- `CatchRecordDTOs.swift` / `VesselFavouritesDTOs.swift` — wire-shaped `Codable` request/response
  types, mirrored 1:1 from the OpenAPI spec's component schemas. Kept as this connector's **own**
  types (never reusing `CatchRecordDraft`/`VesselOption`/etc.), per ADR-0018's precedent.
- `CatchRecordAPIRoute` (`CatchRecordEndpoint.swift`) — a pure enum of the (originally 18, now 19 —
  see the "Update (2026-12)" section) in-scope `(method, path)` pairs plus header/query assembly,
  with no I/O — fully unit-testable.
- `CatchRecordTransport.swift` — the shared send/decode/error-mapping logic (and the client-side
  precondition validators, see §4), composed into each service rather than duplicated three times.
- `CatchRecordErrorEnvelope.swift` — maps the service's own **flat** error body
  (`{statusCode, code, message, correlationId, details[]}` — distinct from the reference-data API's
  nested `{error: {...}}` envelope) into the shared `APIErrorDetails` type. `message`/`details` are
  **deliberately dropped**, never logged or surfaced — server-authored text must never become
  user-facing copy or leak into diagnostics (figma-design.instructions.md §6; security.instructions.md).
- `CatchRecordService.swift` / `VesselFavouritesService.swift` / `CatchRecordPlatformService.swift`
  — the three protocols (`CatchRecordServicing`, `VesselFavouritesServicing`,
  `CatchRecordPlatformServicing`) and their real/`Stub*`/`Failing*` triples, following the exact
  "real + stub + failing" pattern `ReferenceDataClient.swift` established.

### 2. `CatchRecordAPIRoute`/`CatchRecordWeightPrecision` naming — avoiding collisions

The app's own in-journey navigation route enum is already named `CatchRecordRoute`
(`Features/CatchRecord/Routing/CatchRecordRoute.swift`), and `SpeciesOption.swift` already declares
a `WeightPrecision` enum for the UI's own above/below/discarded weight fields. The connector's
equivalents are named `CatchRecordAPIRoute` and `CatchRecordWeightPrecision` to avoid ambiguous
type-lookup errors — these are wire-shape types, not the app's domain types, and are not meant to be
interchangeable with them.

### 3. `catchRecordReference` — client-generated, not server-assigned

See [ADR-0026](0026-client-generated-catch-record-reference.md) for the generator itself.
`CreateDraftCatchRecordPayload.catchRecordReference` carries this app-generated value. **Known
dependency on the backend team:** the service's documented validation pattern for this field
(`^GBR-[A-Z0-9]+-\d{6}-\d{6}$`) does not match the app's `{RSS}-{DDMMYYYY}-{HHMMSS}` format — see
ADR-0026 §"Known dependency". This connector does not re-validate against that pattern client-side,
so a backend fix needs no client change.

### 4. Client-side precondition checks — never send an invalid request

`CatchRecordRequestValidation` (in `CatchRecordTransport.swift`) checks, **before** any request is
built: `version ≥ 1` (If-Match/section-save/abandon/submit/edit-start), `limit` in `1...100`
(listing/history), `submissionNumber` in `1...1000`, `Idempotency-Key` length `1...256`, and the
complete-replacement payload ≤ 1 MiB. Any failure throws `APIError.invalidRequest(reason:)` — a new
case added to the shared `APIError` enum (`isRetryable` is always `false` for it, since nothing was
ever sent) — and the HTTP client is never invoked. This mirrors the DEFRA/OWASP MASVS "validate
input at boundaries" requirement (security.instructions.md) at the client's own boundary, not just
the server's.

### 5. `If-Match` sent as a plain version digit

The spec's examples show `If-Match` carrying a bare integer (e.g. `"3"`), not a quoted HTTP entity
tag as RFC 9110 §13.1.1 would normally expect for that header. This connector follows the spec's
documented shape; the one-line call site (`applyCommonHeaders` in `CatchRecordEndpoint.swift`) is
isolated so it is trivial to change if the backend's real expectation turns out to differ.

### 6. Explicit-null encoding for `PairFishingDTO`

`pairVessel`/`pairSkipperName` are **required and nullable** in the spec. Swift's synthesised
`Encodable` conformance omits a `nil` `Optional` key entirely rather than emitting `null` — which
would violate "required". `PairFishingDTO` has a hand-written `encode(to:)` that always writes both
keys, `null` or not. No other DTO in this connector needs the same treatment (every other optional
field is genuinely optional, not required-and-nullable).

### 7. `CatchRecordServicesFactory` — wiring without a consumer yet

`App/CatchRecordServicesFactory.swift` builds `CatchRecordServices` (bundling the three service
protocols) from:

- `APIConfiguration(key: "CATCH_RECORD_API_BASE_URL")` — a **new**, separate `MMOCRAppConfig` key
  from the reference-data connector's `API_BASE_URL` (see `Config/app-config.schema.json`), since the
  two services are not necessarily hosted at the same address. **Placeholder only**: no real
  per-stage value exists yet from the backend team, so every stage's `Local.xcconfig`/CI Environment
  leaves it unset, and the factory falls back to `Failing*` services (`APIError.invalidConfiguration`)
  — a safe, visible degradation, never a crash or a guessed-wrong address.
- `MSALAccessTokenProvider` (`Core/Networking/MSALAccessTokenProvider.swift`) — adapts the app's
  single `Authenticating` instance (via `RootSessionCoordinator.sharedAuthenticator`, a new
  read-only accessor) into the `nonisolated`/`Sendable` `AuthTokenProviding` seam this connector
  depends on, so bearer tokens come from the *same* signed-in MSAL session every other authenticated
  call in the app uses — never a second, independent sign-in state. See ADR-0022 addendum "API
  scope" for the new `Authenticating.accessToken()` requirement and `EntraConfiguration.catchRecordAPIScope`
  (from the new, also-placeholder `ENTRA_API_SCOPE` config key).
- `-uiTest*` launches always get `Stub*` services (never real network), matching
  `ReferenceDataSyncCoordinator.make`'s own UI-testing fallback.

`RecordCatchApp` constructs `catchRecordServices` once at launch and holds it in `@State` — **not
read by any view yet**. Wiring a real feature (e.g. submitting a catch record from the existing
journey, or showing submission history) is a separate, future change.

## Consequences

- A real, typed, tested connector exists for all 10 catch-record-lifecycle + 6 favourites + 2
  platform routes (plus the submission-artifact download added by the "Update (2026-12)" section
  below), ready for a future feature to call — without that feature needing to design its own
  networking layer from scratch.
- Two configuration keys the backend team has not yet supplied real values for
  (`CATCH_RECORD_API_BASE_URL`, `ENTRA_API_SCOPE`) are tracked in `Config/app-config.schema.json` as
  `required: false`, with the same "revisit once real values exist" convention ADR-0022 established
  for its own placeholder keys.
- The `catchRecordReference` format mismatch (ADR-0026) is a known, tracked dependency on the
  backend team updating their validation — not a silent landmine.
- No behavioural or visual change ships to users in this change; it is purely additive, internal
  infrastructure.

## Update (2026-11) — Remove-gear screen stays on-device only

The new "Remove gear from vessel" screen (`RemoveGearView`/`RemoveGearViewModel`, see
`docs/design-specs/create-catch-record.md` §"Screen — Remove gear from vessel") deletes a favourite
gear via the existing on-device `FavouriteGearProviding.removeFavourite(id:)` seam (ADR-0004/ADR-0023),
**not** via `VesselFavouritesServicing.removeFavouriteGear(vesselId:gearId:)` on this connector. This is
consistent with §"Decision" item 1 and the explicit scope exclusion above (moving the favourites
providers to be server-backed is distinct, future work): the connector exists and is fully typed/tested,
but nothing — including this new screen — calls it yet. When the favourites surface is eventually wired
to this connector, `removeFavouriteGear` is the route to adopt, with the offline queue/retry strategy
noted in the open questions below.
## Addendum (2026-12) — dev base URL confirmed

The Catch Recording Service's **dev**-stage base URL is now confirmed as
`https://mmo-cr-catch-recording-service.api.dev.cdp-int.defra.cloud/catch-record-service` — the same CDP
gateway host as the reference-data connector (ADR-0018), under the `/catch-record-service` path prefix
instead of `/reference-data-service`. Set via `CR_APP_CFG_CATCH_RECORD_API_BASE_URL` in
`Config/Local.xcconfig` (local) and the `dev` GitHub Environment variable of the same name (release
pipeline, ci-cd.instructions.md). Test/Prod stage addresses remain unconfirmed; `Config/app-config.schema.json`
keeps this key `required: false` until they are.

Also addressed alongside the first real submissions against this dev environment (see ADR-0028 addendum
"Safe retries against a real backend"): the connector's `Idempotency-Key` bound is now `1...200`
characters (not `256`), matching the service's own documented/enforced limit
(`MAX_IDEMPOTENCY_KEY_LENGTH` in its `idempotency-key.js`) rather than the app's earlier, looser guess.

## Open questions (for a future change)

- ~~Confirm the Catch Recording Service's real base URL per stage with the backend team~~ — confirmed for
  dev (see addendum above); Test/Prod still pending.
- ~~Confirm the Entra API scope string~~ — confirmed for dev: the Catch Recording Service has its own, separate Entra app registration exposing the `access_as_user` scope (`api://8bc065bf-046f-4d18-834a-753b325e5221/access_as_user`), distinct from the sign-in client ID. Still confirm the Test/Prod stages' app-id-uris with the Entra tenant team once those registrations exist.
- Confirm whether `If-Match` really expects a bare digit or a quoted entity tag (§5).
- Confirm `Trip.dateStarted`/`dateEnded`'s real wire shape (date-only vs date-time) — currently
  carried as opaque `String`, matching the spec's own untyped `{ type: string }` declaration.
- Decide which screen/view model becomes this connector's first real consumer, and design the
  offline queue/retry strategy for it at that point. — **Resolved** by ADR-0028 (the submission
  queue) and the "Update (2026-12)" section below (the submission-success screen's PDF download).

## Update (2026-12) — Submission artifact (PDF) download now in scope

The first real screen-level consumer of this connector is the "Download PDF" button on
`SubmissionSuccessView` (see ADR-0029, which records the full design). That required moving the
submission-artifact-download route back into scope:

- **Corrected route path.** The route actually implemented by the service (confirmed by reading
  `mmo-cr-catch-recording-service` directly — `src/openapi/openapi.yaml`, `src/routes/catch-records.js`
  and `src/catch-recording/controller/retrieve-submission-artifact.js` at commit `5f4217b`) is:

  ```
  GET /v1/catch-records/{catchRecordId}/submissions/{submissionNumber}/{artifactType}
  ```

  **Not** the `/artifacts/{type}` shape this ADR originally assumed at §"Context" — there is no
  `/artifacts/` path segment. `artifactType` is `json` or `pdf` (`PublicArtifactType` in the spec),
  matching this connector's existing `CatchRecordArtifactType` raw values exactly.
- A full, current copy of the service's OpenAPI contract is now committed at
  `docs/api/catch-recording-service-openapi.yaml` (sourced from the service repo's
  `src/openapi/openapi.yaml`, commit `5f4217b`, 12 Nov 2026) — the ADR-0025 "Context" reference to
  that path is now backed by a real file rather than an aspirational one.
- **The PDF is generated synchronously inside the submit call** (`POST .../submission` triggers
  `generateSubmissionReceiptPdf` before the record is marked `SUBMITTED`), so a `404` on the download
  route immediately after a successful submit is a genuine failure, never a "not ready yet" condition.
- The download requires the same Entra bearer token as every other route, plus the `catch-record.read`
  permission (the same one the listing route needs) — confirmed from
  `docs/entra-authentication.md` in the service repo.
- **No checksum verification is performed client-side.** The download response carries no checksum
  header (the `SubmissionArtifactSummary.checksum` field only appears on the metadata-listing route);
  the service itself already verifies the stored object's SHA-256 before serving it, and the
  connection is TLS. The app instead checks the downloaded bytes start with the `%PDF-` magic number
  and enforces a size cap — see ADR-0029.
- The route is still read-only and additive: no other in-scope/out-of-scope boundary from this ADR
  changes.
