# ADR-0028: Catch-record submission queue

## Status

Accepted

## Context

ADR-0025 built the Catch Recording Service connector (`CatchRecordServicing`/`CatchRecordService`) and
ADR-0026 gave every draft a client-generated reference the moment a vessel is confirmed — but neither
wired "Accept and submit trip details" on Check your answers to a real network call. DEFRA's
offline-first mandate (copilot-instructions.md §3) means a fisher mid-voyage with no signal must still
be able to complete and "submit" a catch record: the action must always succeed locally and
immediately, with the actual backend submission happening transparently, in the background, whenever
connectivity allows.

This ADR records the on-device submission queue that closes that gap: how a record moves from
"completed by the user" to "confirmed submitted by the backend", what triggers a send attempt, and how
version/idempotency/conflict handling keeps repeated attempts safe.

## Decision

### 1. Always succeeds locally, first

`CheckYourAnswersViewModel`'s "Accept and submit trip details" action always calls
`CatchRecordSubmissionQueuing.enqueue(_:)` first, which persists the draft and marks it queued
(`CatchRecordDraftStoring.enqueueForSubmission(_:)`) **before** any network attempt — a record is never
lost even if the app is killed immediately afterwards. The screen then calls `submitNow(localID:
timeout:)`, which tries to send immediately (bounded by a timeout) but — whatever the outcome — the
user is only ever shown a screen consistent with reality: the real "submitted" confirmation only for
`.submitted`, and the truthful "saved on this device" screen for `.queued`/`.failedPermanently`
(BR-SUB-008/AC10/AC11). The action is never blocked on connectivity.

### 2. `CatchRecordQueueState`: three states, UI-derived status

`CatchRecordEntity.queueStateRaw` (`CatchRecordQueueState`: `.none` / `.pending` / `.sending`) is the
only new backend-agnostic state this ADR introduces. `CatchRecordStatusResolver.status(queueState:
backendStatus:submissionCount:)` derives the **UI-managed** `SubmissionStatus` purely from this local
state plus the last-known backend status:

| Status            | Backend persisted? | Rule |
|--------------------|---------------------|------|
| Draft              | ✅ (`DRAFT`)        | Started but not yet successfully submitted. |
| Submitted          | ✅ (`SUBMITTED`)    | Successfully submitted and received. |
| Complete/Pending   | ❌ (UI only)        | Completed on-device, queued or sending — mobile only; always wins over a stale backend status (AC3/AC4). |
| Amended            | ❌ (UI only)        | Previously submitted (`submissionCount > 1`), since re-submitted (AC5). |

**Known backend status gap:** the Catch Recording Service's schema also allows a `COMPLETE` status
outside the two values AC7 permits (`DRAFT`/`SUBMITTED`); this resolver treats it identically to
`SUBMITTED` rather than failing to resolve a status at all.

### 3. `CatchRecordSubmissionCoordinator`: single in-flight run, never piles up

`CatchRecordSubmissionCoordinator` (`@MainActor @Observable`, conforming to the narrow
`CatchRecordSubmissionQueuing` seam so view models never talk to `CatchRecordServicing` directly)
deliberately mirrors `ReferenceDataSyncCoordinator`'s shape: a single in-flight `flushPending()` run plus
a trailing "run again" flag, rather than a queue of overlapping attempts — both solve the same "attempt
best-effort background work, never pile up concurrent attempts" problem. `lastFlushCompletedAt` is
observed by `HomeView` to reload its list once a Complete/Pending record resolves to Submitted (AC4).

Two deterministic test doubles exist alongside the real coordinator: `StubCatchRecordSubmissionQueue`
(always queues, never sends — the safe default for an unconfigured preview, mirroring
`StubConnectivityMonitor`) and `AlwaysSucceedingCatchRecordSubmissionQueue` (used only by UI tests that
need to reach the real `submissionSuccess` screen without a reachable backend).

### 4. Triggers

`flushPending()` is attempted, from `RecordCatchApp`, on:

- **App foreground.**
- **Connectivity restored** (`ConnectivityMonitoring.isOnline` transitioning `false` → `true`).
- **`submitNow(localID:timeout:)`'s own best-effort immediate attempt**, racing a timeout so the caller
  never blocks indefinitely — if the timeout wins, the attempt is left running in the background and
  completes via the normal queue/flush path (never silently abandoned, never double-counted).

`flushPending()` is a no-op while offline or while already flushing (the trailing-flag re-run covers
anything enqueued mid-flush).

### 5. Create → replace → submit, reusing one idempotency key per cycle

Each attempt (`attemptSubmission(localID:)`) follows the Catch Recording Service's documented lifecycle
(ADR-0025):

1. **Create** the server-side draft record (`createDraft`) if no server id is yet known for this
   `localID` — carrying the client-generated `catchRecordReference` (ADR-0026) and `vesselId`.
2. **Replace** its full content (`replaceCatchRecord`, `If-Match` against the last known version).
3. **Submit** (`submit`), reusing the version `replaceCatchRecord` itself just returned — never the
   stale version `createDraft`/a previous attempt returned, since the service bumps the version on
   every successful write and submitting against a pre-replace version would always conflict.

A single `idempotencyKey` (`CatchRecordEntity.idempotencyKey`, generated once in
`enqueueForSubmission(_:)`) is reused across every retry of one submission cycle, so a retried request
is provably the same logical submission if the backend already applied a response that was lost in
transit — cleared only once the backend confirms success (`markSubmissionSucceeded`) or the attempt is
abandoned as a permanent failure.

### 6. Conflict handling (`409`)

`submitWithConflictRetry` retries **once**, against a freshly retrieved version, if `submit` reports a
`409` conflict (another session/device moved the record's version between this attempt's replace and
submit) — bounded so a persistent conflict still resolves definitively rather than looping forever. If
the backend's current state already shows the record as `submitted` (`resolveConflict`), that means a
previous attempt's response was simply lost in transit, not a genuine conflict: the record is marked
submitted locally to match and nothing further is sent. A replace-side conflict is not separately
retried — `replace` already received the latest version this attempt knew about, so a conflict there
reflects a genuinely concurrent edit and is left to the outer `APIError` handling (queued/failed like
any other error).

### 7. Error handling: retryable vs permanent

- **Retryable** (left `.pending`, retried automatically by the next trigger): `APIError.isRetryable`
  (network/offline/5xx), `APIError.invalidConfiguration` (the Catch Recording Service not yet
  configured for this stage/build — an environment/deployment problem, never something the user caused
  or can fix on this screen), and **`401 Unauthorized`** (an expired/not-yet-ready sign-in session —
  nothing the user can fix from this screen either; the queue retries once the app's normal silent
  session-refresh/re-sign-in flow restores a valid token). None of these ever revert the record to
  Draft.
- **Permanent** (reverted to **Draft**, `markSubmissionFailed(permanent: true)`): a mapping/validation
  failure (`CatchRecordMappingError`, missing local draft/queue progress) — bad or incomplete local
  data the user can act on by resuming and fixing the draft. The user sees a recoverable inline error,
  never a silent dead end.
- A non-sensitive, machine-readable `errorCode` (from the decoded API error envelope, or a fallback
  constant otherwise) is recorded for diagnostics — never the raw response body, which could carry
  sensitive detail.

### 8. Vessel snapshot (backward-compatible)

`CatchRecordDraft.vesselSnapshot: VesselOption?` captures the full, API-sourced vessel record at
selection time (`SelectVesselViewModel.submit()`), alongside the pre-existing `vessel: String?`
display-name field. `CatchRecordSubmissionCoordinator.resolveVessel(for:)` and
`CatchRecordReferenceGeneration` prefer the snapshot when present, falling back to a `vesselProvider`
name lookup only for a draft persisted before this field existed (`vesselSnapshot == nil`) — so a
record submitted long after being drafted does not depend on the vessel still being resolvable by name
from whatever reference-data snapshot happens to be on-device at submission time. Both
`CatchRecordDraft`/`CatchRecordDraftPayload` decode `vesselSnapshot` as `nil` by default (mirrors the
existing `catchRecordReference`/`checkpoint` precedent), so every already-persisted draft continues to
decode and resume unchanged.

## Known simplifications (flagged, not hidden)

- **Statistical-area id/name synthesis.** `CatchRecordPayloadMapper` does not yet have a real
  statistical-area reference dataset to map a trip's fishing location against; it currently
  synthesises a plausible id/name pair from the location data already captured in the draft. This is a
  known, deliberate simplification pending a real statistical-areas reference dataset — track as a
  follow-up.
- **No separate replace-side conflict retry.** As above, a `409` from `replaceCatchRecord` itself is
  not retried inline — it is treated like any other `APIError` (queued/failed), on the basis that the
  replace attempt already used the most recent version this cycle knew about.
- **Native-app exception.** As with every feature in this app, built against the already-recorded
  native-iOS exception to DEFRA's mobile app standards (see copilot-instructions.md §2).

## Addendum (2026-12) — safe retries against a real backend (dev)

Connecting to the Catch Recording Service's real **dev** environment (ADR-0025 addendum) for the first
time surfaced four bugs/gaps in the queue as originally built, all fixed in this addendum:

1. **`submitNow`'s timeout did not actually bound the wait.** The original race used a
   `withTaskGroup` whose "timeout wins" branch returned `nil`, which the `for await` loop
   ignored — and a task group cannot finish until *every* child task completes, so the group implicitly
   blocked until the send itself finished regardless. Fixed by tracking each record's in-flight attempt as
   an **independent, unstructured** `Task` (keyed by `localID`, outside any task group) and racing
   it against a timeout via a single-resume continuation (`raceAgainstTimeout(sendTask:timeout:)`) —
   when the timeout wins, `submitNow` returns `.queued` immediately and the tracked task keeps
   running to completion in the background, exactly as the original design intended.
2. **No protection against sending the same record twice at once.** A reconnect-triggered
   `flushPending()` and a user-triggered `submitNow` for the same record could previously race,
   risking a duplicate `createDraft`. The per-`localID` tracked task above is now reused by both
   entry points (`inFlightTask(for:)`) — a second caller joins the existing attempt instead of
   starting a new one.
3. **A server-side DRAFT could be left behind after a permanent failure.** Drafts are local-only by
   design, so a Catch Recording Service DRAFT must exist only while a submission attempt is actually in
   progress. `revertToDraftAfterPermanentFailure(localID:errorCode:)` now best-effort `abandonDraft`s
   the server record (if one was created) and clears `serverID`/`serverVersion` locally
   (`CatchRecordDraftStoring.clearServerProgress(localID:)`) whenever a submission attempt is reverted
   to Draft — a failed abandon call is itself ignored (logged by the normal transport logging), since it
   never changes the outcome the user sees. (Deleting a local, never-submitted draft outright —
   `DraftActionViewModel.confirmDelete()` — is **not** covered by this addendum: that view model only
   holds a `CatchRecordDraftStoring`, not the submission queue/service, so wiring an abandon call there
   is deferred to a follow-up rather than threading the queue through view-model construction here.)
4. **A retry of an already-known server record trusted a stale cached version.** If a submit's response
   was lost in transit (but the backend actually applied it), or another process/device moved the
   record's version between attempt cycles, the queue previously went straight to `replaceCatchRecord`
   with whatever version it last recorded — risking a `409` that wrongly reverted an
   **already-submitted** record back to Draft. Every retry of an existing server record (i.e. every
   attempt where `ensureServerRecord` did **not** just create it) now first resolves the backend's
   **live** state (`resolveLiveServerState`, the same retrieve-and-reconcile logic the `9`
   conflict-retry path already used) before replacing: if the backend already shows `submitted`, the
   record is marked submitted locally and nothing further is sent; otherwise the live version is used for
   `replaceCatchRecord`, never a cached one.
   - **Submit's idempotency key is now version-suffixed** (`"<storedKey>:v<version>"`): the backend
     scopes idempotency per operation and rejects a key reused with a different `expectedVersion`
     (`IDEMPOTENCY_CONFLICT`/`409`), so a legitimate retry against a newly-resolved live version needs
     its own key. `createDraft` is unaffected — it still reuses the stored key as-is, since the backend
     scopes draft creation as its own, separate operation.
   - A `409` whose decoded error code is `IDEMPOTENCY_REQUEST_IN_PROGRESS` (the backend's "an
     identical request is already being processed" response) is treated as **retryable** — left queued
     for the next trigger — rather than consumed by the immediate conflict-retry-with-a-fresh-version
     path or misclassified as a permanent failure.

None of this changes the queue's public `CatchRecordSubmissionQueuing` contract or its documented
retryable/permanent classification (g7` above) — it only fixes how faithfully the implementation lives
up to that contract once a real network and backend are involved.

## Addendum (2026-12) — real statistical-area reference resolution

Confirmed against the Catch Recording Service's own source
(`mmo-cr-catch-recording-service` — `reference-data/statistical-areas-client.js`/
`reference-resolvers.js`), not guessed: its submission-time reference-data revalidation re-fetches a
submitted gear's `statisticalArea.id` from `GET /api/v1/reference-data/map/statistical-areas/{id}` —
the dataset's raw ArcGIS `OBJECTID`, never the ICES `sub_code` the device actually captures
(`GearCatch.statisticalArea`). The synthesised id/name this ADR's "Known simplifications" section
originally flagged (sending the code as all three of `id`/`codeSnapshot`/`nameSnapshot`) passes the
service's own loose string-shape validation on `PUT .../catch-records/{id}` (`201`/`200`), but then
fails that re-fetch and surfaces, later in the same request, as a `502 UPSTREAM_INVALID_RESPONSE` —
exactly the failure observed against the real dev backend.

Fixed by resolving the real `(id, name)` pair before mapping, rather than synthesising it:

- **`StatisticalAreaReferenceResolver.swift`** (`StatisticalAreaReferenceResolving`,
  `CachedStatisticalAreaReferenceResolver`) parses the already-synced `map-statistical-areas` blob
  dataset (ADR-0024 "Map data" — the same raw ArcGIS GeoJSON export the Map feature's own
  `SubrectangleLoader` renders) and resolves a set of on-device codes to their real
  `OBJECTID`/`ICESNAME` pair in one pass.
- **`CatchRecordSubmissionCoordinator`** resolves every gear's statistical-area code via this
  resolver before calling `CatchRecordPayloadMapper.map(payload:vessel:statisticalAreas:)`, which now
  requires the resolved map and throws a new, permanent `CatchRecordMappingError
  .unresolvedStatisticalArea(gearID:code:)` for any code with no match (e.g. the dataset has never
  synced on this device, or the code is no longer present) — never a silently synthesised fallback.
- This directly supersedes the "Statistical-area id/name synthesis" bullet in "Known simplifications"
  below, which is now resolved rather than merely flagged.

## Addendum (2026-12) — gear reference id fix

After the statistical-area fix above shipped, the exact same `502 UPSTREAM_INVALID_RESPONSE` on
`PUT .../catch-records/{id}` recurred for a different reason: a field mix-up in
`CatchRecordPayloadMapper.gearAssociation(for:statisticalAreas:)`, not a dataset/synthesis gap.

`GearOption.id` holds the stable FAO gear **code** (e.g. `"TBB"`); the reference-data API's own GUID
is held separately as `GearOption.referenceId` (see `GearOption.make(canonical:mobile:
measurementsById:vesselLengthBand:)`, ADR-0024 "Gears from two requests"). The mapper previously sent
`gear.id` (the FAO code) as `GearAssociationDTO.gear.id` and `gear.referenceId ?? gear.id` as
`codeSnapshot` — the two were swapped. Confirmed against the Catch Recording Service's own source
(`reference-resolvers.js`'s `resolveGear`, and `snapshot-mappers.js`'s `mapGearSnapshot`, which
overwrites the submitted `codeSnapshot`/`nameSnapshot` from its own resolved record regardless of what
was sent) that submission-time revalidation re-fetches a submitted gear by `gear.id` alone — so sending
the FAO code there is guaranteed to fail the lookup, exactly like the statistical-area synthesis did.

Fixed in `CatchRecordPayloadMapper.gearAssociation(for:statisticalAreas:)`:

- `GearAssociationDTO.gear.id` is now `gear.referenceId` (the real GUID); `codeSnapshot` is now
  `gear.id` (the FAO code) — the two fields are no longer swapped.
- A gear with no `referenceId` (e.g. a favourite saved from the bundled ADR-0012 catalogue, or
  persisted before `GearOption.make` started populating it) cannot be resolved against the real
  backend at all — this is now a new, permanent `CatchRecordMappingError
  .unresolvedGearReference(gearID:)`, never a silently-wrong id.

## Addendum (2026-12) — tolerate an unsaved trip section on read

After both fixes above, a retry against a server record created by an **earlier, incomplete**
attempt (the trip section never successfully saved) started throwing `DecodingError.keyNotFound`
for `trip.startedAndFinishedToday`, surfacing as the same generic, permanent `unknown_api_error`.

Confirmed against the Catch Recording Service's own source (`create-draft-catch-record.js`'s
`buildNewDraft`) that a freshly-created draft is persisted with a genuinely empty `trip: {}` until
the trip section has been saved at least once — not a malformed response. `CatchRecordSubmissionCoordinator.resolveConflict(localID:serverID:)` retrieves exactly this shape on a
retry: `GET /catch-records/{id}` succeeds (`200`), but the app's `TripDTO` modelled every field as
required, so decoding the response body itself then threw.

Fixed by making every `TripDTO` field optional (`CatchRecordDTOs.swift`) — mirroring
`GearAssociationDTO.statisticalArea`'s own optionality for the identical "exactly one once
complete" reason. The service's `Trip` schema still marks all five fields `required` for what a
client **sends**; `CatchRecordPayloadMapper` already supplies every field on every `PUT`, so
outbound requests are unaffected. Nothing in the app currently reads `TripDTO` fields from a
retrieved record for display (`retrieveCatchRecord` is only ever used by `resolveConflict`, which
only reads `status`/`version`/`id`/`artifacts`/`numberOfSubmissions`), so this is a safe, targeted
widening of the read-side contract only.

## Addendum (2026-12) — gear reference id fix, take two

The `502 UPSTREAM_INVALID_RESPONSE` on `PUT` recurred a third time, for a different reason again:
`GearOption.make(canonical:mobile:measurementsById:vesselLengthBand:)` fixed the FAO-code/GUID
mix-up (first gear addendum above) but still set `referenceId: canonical.id` — the **canonical**
view's own id, not the mobile view's.

`RemoteReferenceDataClient.fetchGears()` joins the canonical and mobile gear responses **by
`code`**, never by `id` — they are two independent requests, each free to assign its own id
namespace. Confirmed against the Catch Recording Service's own source (`gears-client.js`'s
`getGearById`) that submission-time gear revalidation always queries with `view=mobile` — so only
`mobile.id` can ever resolve correctly. Sending `canonical.id` either matches nothing (if the two
namespaces never overlap) or — more insidiously — matches an unrelated mobile item whose
measurement catalogue doesn't line up with the submitted characteristics, which the gears client
treats as an inconsistent/malformed upstream shape and surfaces as exactly this `502`.

Fixed by changing `GearOption.make` to set `referenceId: mobile.id` instead of `canonical.id`.

## Addendum (2026-12) — vessels must never gate Home

**Symptom:** a user reported being stuck after a successful sign-in — never reaching Home — with a
log showing `GET vessels -> error (0ms) errorCode=sync_dataset_failed:ReferenceDataValidationError
.itemCountMismatch(dataset: "vessels", expected: 3, actual: 2)` alongside ports/species/gears/map
datasets all succeeding.

**Root cause:** `ReferenceDataSyncCoordinator.requiredKinds` (gating `RootSessionCoordinator`'s
`.preparingData → .home` transition — ADR-0024 "Data before Home") included `.vessels` with a
"synced at least once" exception: `isReady(.vessels)` was satisfied once a
`ReferenceDatasetStateEntity` row existed for it, even from an empty-array sync. That exception only
covered a *successful* empty-array sync, never a sync that *fails validation* —
`ReferenceDataSyncService.fetchValidateAndStore` never calls `store.replace(...)` on a thrown
validation error, so a vessels fetch that returns a different item count than the manifest advertised
(`ReferenceDataValidator.validateVesselItemCount`) never persists a state row at all. With no state
row ever created, `hasRequiredData()` stayed permanently `false` for that device/account — trapping an
otherwise fully signed-in user on the "Downloading data" screen's failed-retry state forever, with no
way to reach Home, since the underlying manifest/actual count mismatch for that user's vessel list may
never resolve.

**Fix:** `.vessels` is removed from `ReferenceDataSyncCoordinator.requiredKinds` entirely —
`[.ports, .species, .gears]`, not `[.ports, .species, .gears, .vessels]`. Home itself never reads
vessels data; only the vessel picker deep inside the catch-recording journey does, and that picker
already has its own synced/empty/stale states independent of this gate. Vessels still syncs on every
other trigger (reaching Home, foreground, connectivity restored, throttle elapsing, user retry) exactly
as before — it is simply no longer a *precondition* for reaching Home. `ReferenceDataSyncService
.hasData(for:)`'s now-dead `.vessels`-specific "synced at least once" branch (`isReady(_:)`) was
removed alongside it, since every remaining `requiredKinds` member uses the same "at least one item"
rule; a future consumer of `hasData(for:)` with `.vessels` is free to reintroduce a tailored rule if
one is ever genuinely needed outside this Home gate.

## Addendum (2026-12) — server-origin status source (cross-reference)

ADR-0015's "real server records" amendment wires a real `ServerRecordsProviding` for Home,
alongside this ADR's local-queue-driven `CatchRecordStatusResolver.status(queueState:
backendStatus:submissionCount:)`. A record fetched only via `CatchRecordServicing.listCatchRecords`
(never created/queued from this device) has no on-device queue state to resolve against, so its
status is instead resolved by a new, equally pure overload,
`CatchRecordStatusResolver.status(backendDisplayStatus:)`, which trusts the backend's own
pre-computed `DisplayCatchRecordStatus` directly (`.draft`/`.submitted`/`.complete` →
`.unsent`/`.submitted`/`.submitted`, `.amended` → `.amended` — the same "known backend status gap"
folding `.complete` into `.submitted` as the queue-state overload above). See ADR-0015's own
amendment for the full rationale, the de-duplication rule, and the `listCatchRecords` fetch scope.

## Consequences

- A catch record is **never lost**: "Accept and submit trip details" always persists and queues the
  record locally first, and the user is only ever shown a status consistent with what has actually
  happened (submitted vs saved-on-device-and-queued).
- Home's record list gains a **Complete/Pending** and **Amended** status, both UI-derived and never
  persisted to the backend, alongside the backend's own `Draft`/`Submitted`.
- Every submission attempt is **idempotent and resumable**: killing the app, losing connectivity
  mid-attempt, or a backend that bumps the version from another client are all handled without
  duplicating or corrupting the server-side record.
- `VesselOption` snapshots now travel with the draft, so submission/reference generation for a record
  drafted long ago no longer depends on that vessel still being resolvable from the current
  reference-data snapshot (see ADR-0024's vessel consumer note).
