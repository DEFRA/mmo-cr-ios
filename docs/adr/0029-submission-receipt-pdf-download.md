# ADR 0029 — Submission receipt PDF download on the submission success screen

- Status: Accepted
- Date: 2026-12
- Deciders: iOS engineering
- Context tags: networking, architecture, security, accessibility, native-iOS

## Context

`SubmissionSuccessView` ("Your catch record has been submitted") is the first real screen-level
consumer of the Catch Recording Service connector (ADR-0025). The design (no Figma available — see
`docs/design-specs/submission-receipt-download.md`) adds a secondary "Download PDF" button beneath
"View your catch records", which downloads that submission's immutable PDF receipt and opens the
system share sheet so the user can save or forward it.

Two things had to be resolved before this could be built:

1. The submission-artifact binary download was explicitly **out of scope** for ADR-0025 — connecting
   it, and confirming its real route shape, is addressed here (and backdated into ADR-0025's
   "Update (2026-12)" section).
2. `SubmissionSuccessView` only ever received a client-side display `referenceNumber`
   (`catchRecordReference`) — never the server `catchRecordId` or `submissionNumber` the download
   route needs. Getting those two values from `CatchRecordSubmissionCoordinator` (the only place that
   knows them at the moment of success) to this screen needed a concrete design decision.

## Decision

### 1. Identifiers reach the screen through the navigation route, not persisted storage

`CatchRecordSubmissionOutcome.submitted` becomes `.submitted(SubmissionReceiptLocator?)`, where
`SubmissionReceiptLocator` is a small `{ catchRecordId, submissionNumber }` value type.
`CatchRecordSubmissionCoordinator` builds it at the exact point `service.submit(...)` (or the
conflict-retry's `retrieveCatchRecord`) succeeds, from that response's own `id`/`artifacts` (preferring
the `PDF_RECEIPT` entry's `submissionNumber`, falling back to `numberOfSubmissions`). `CatchRecordRoute
.submissionSuccess(referenceNumber:receipt:)` carries it the rest of the way to the view model.

**Rejected alternative:** persisting `catchRecordId`/`submissionNumber` to `CatchRecordEntity` and
reading them back by `localID`. Rejected for now because `CatchRecordRouter.path` is in-memory only —
there is no way to reach `SubmissionSuccessView` again after the app relaunches — so persisting the
values would be speculative (YAGNI). This is the natural next step once a "download a past receipt"
entry point is added to Home, and is recorded here as a deliberate deferral, not an oversight.

If no locator is available (should not happen on the real path, but is possible for an
`AlwaysSucceedingCatchRecordSubmissionQueue`/preview misconfiguration), the button is **hidden**, never
shown disabled — GOV.UK Design System discourages disabled buttons, and a hidden control never leaves
the user stuck looking at something they can't use.

### 2. Corrected route, confirmed by reading the service's own source (not guessed)

See ADR-0025's "Update (2026-12)" section for the full route correction. In short:
`GET /v1/catch-records/{catchRecordId}/submissions/{submissionNumber}/{artifactType}` (no
`/artifacts/` segment), authenticated the same way as every other route, PDF generated synchronously
during submit (so a `404` afterwards is a real failure), no checksum verification needed client-side.

### 3. Binary download path through the existing transport, not a parallel HTTP stack

`CatchRecordTransport.send(_:decoder:decode:)` is refactored so its request-send/log/error-mapping
core becomes a private `perform(_:)`, reused by a new `sendExpectingBinary(_:accepting:maxBytes:)` that
returns a `CatchRecordBinaryResponse { data, contentType }` instead of a decoded JSON value. It enforces,
in order: a 2xx status (otherwise the existing `APIError.response` mapping applies — reusing the
service's flat error envelope for machine-readable `code`/`traceId`), the response `Content-Type` is on
an allow-list (`application/pdf`; case-insensitive, `;`-parameter-stripped), the body is non-empty and
no larger than 10 MiB (checked against both the actual byte count and any `Content-Length` header), and
— for a PDF — the body starts with the `%PDF-` magic number. Any failure is `APIError.decoding` with a
fixed, non-sensitive reason string; nothing from the response body or headers is ever logged (mirrors
`CatchRecordTransport`'s existing "never log the token or body" property — security.instructions.md).

`CatchRecordService.downloadSubmissionArtifact(catchRecordId:submissionNumber:type:)` is added to
`CatchRecordServicing`, with the same client-side precondition checks the rest of the connector uses
(`CatchRecordRequestValidation.validateSubmissionNumber`, plus a new
`validateResourceID` guarding against an empty/`.`/`..` catch-record id reaching a URL path segment),
and the same `Stub*`/`Failing*` double pattern as every other method.

### 4. Temporary file handling and the system share sheet

A new, narrow `SubmissionReceiptDownloading` protocol (real/stub/failing triple) composes the service
call with `ReceiptFileStore`, which writes the downloaded bytes to
`<tmp>/Receipts/<uuid>/catch-record-<sanitised reference>.pdf` using
`Data.WritingOptions.completeFileProtection` (readable only once the device has been unlocked — DEFRA
data-at-rest requirement, security.instructions.md), and removes that per-download folder once the
share sheet is dismissed. `RecordCatchApp` purges the whole `Receipts/` directory once at launch, as a
backstop against anything left behind by a killed app.

`UIActivityViewController` (wrapped as `ActivityShareSheet`, a `UIViewControllerRepresentable`) is used
rather than SwiftUI's `ShareLink`: `ShareLink(item: URL)` needs the file to already exist when the view
renders, so a lazy `Transferable` would surface the download's own errors inside the system sheet
with no accessible, app-owned retry — `ShareLink` is the right tool for a file that's already on disk,
not for one that still needs a network round trip first.

### 5. Three failure states, not four

`SubmissionSuccessViewModel.ReceiptDownloadState` is `idle`, `downloading`, `ready(URL)`, or
`failed(offline | session | generic)`. There is **no** separate "not ready yet" state: because the PDF
is generated synchronously during submit (see §2), a `404` straight after reaching this screen means a
genuine failure, so it is folded into `generic`. `offline` is checked before any network call (via the
app's existing `ConnectivityMonitoring` seam); `session` covers `401`/`403`; everything else (`5xx`,
decoding/content-type/size failures, `invalidConfiguration`) is `generic`. Every path ends in a definite
state — never an indefinite spinner (swift-swiftui.instructions.md "offline-first").

## Consequences

- `SubmissionSavedView` (the offline "saved on this device" screen) is deliberately **not** changed —
  there is nothing to download until a record has actually reached the backend and been accepted.
- The connector's in-scope route count rises from 18 to 19 (ADR-0025 "Update (2026-12)").
- `CatchRecordSubmissionOutcome.submitted` gaining an associated value is a source-breaking change to
  every conformer/call site; all were updated in the same change (see the file-impact list in the
  implementation PR) — there is no partially-migrated state.
- A future "download a past submission's receipt from Home" feature can reuse
  `SubmissionReceiptDownloading`/`ReceiptFileStore` directly; it only needs to resolve a
  `SubmissionReceiptLocator` from persisted storage rather than from the live route (see §1's
  rejected alternative).

## Open questions

- Whether Home ever needs a "download receipt" entry point for a past submission — if so, revisit the
  persistence approach rejected in §1.
- Welsh translations for the new String Catalog keys are marked `needs_review` (machine-assisted, not
  professionally reviewed) pending normal translation review.
