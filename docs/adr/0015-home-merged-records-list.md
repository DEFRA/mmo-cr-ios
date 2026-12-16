# ADR 0015 — Home shows a merged list of local Unsent drafts and server records

- Status: Accepted
- Date: 2026-09
- Deciders: iOS engineering
- Context tags: offline-first, ux, navigation, native-iOS

## Context

Home's trips table (`docs/design-specs/home.md`) previously rendered four hard-coded
`SubmissionRow`s (one of each status) — pure UI-only scaffolding, with no real data source. The
product requirement is that Home's list must contain **both**:

- **Local Unsent records** — persisted, possibly-incomplete drafts (see ADR-0014), which must be
  resumable (or deletable) by tapping the row, even after the app was quit and relaunched.
- **Server records** — Submitted / Amended / Late records. There is no real backend yet (this
  remains a UI-only phase for that side), so these stay a fixed stub, mirroring the ADR-0004
  pattern used throughout the app. What happens after tapping a **Submitted** row is explicitly
  **out of scope** for this ADR — a future ADR will define that journey.

Per the agreed decisions: Unsent means **any local record not yet submitted** (matching Home's
existing status-help copy); the merged list orders **newest first**; and any draft field not yet
captured renders as a placeholder ("—") rather than being omitted or crashing.

## Decision

### 1. `RecordsProviding` — a single seam merging two sources

```swift
protocol RecordsProviding {
    func records() async throws -> [SubmissionRow]
}
```

`MergingRecordsRepository` is the production implementation: it reads local drafts from
`CatchRecordDraftStoring.allRecords()` (ADR-0014, amended 2026-11 — every local draft, Unsent **and**
locally-submitted, since a submitted draft is retained rather than deleted) and stub server records
from `ServerRecordsProviding.serverRecords()` (`StubServerRecordsProvider`, a fixed, always-succeeding
fixture set — submitted/amended/late), then merges and orders them. `ServerRecordsProviding` is
kept as its **own** protocol (rather than folded into `RecordsProviding`) so a real backend can
replace only the server half later without touching the local-drafts path — the same seam-per-data-
source shape ADR-0004 established for ports.

### 2. Pure merge/order logic, kept out of the actor-isolated repository

`RecordsMerging` is a free-standing, non-actor-isolated `enum` (mirroring `CatchRecordRouting`)
holding:

- `row(for: UnsentDraftSummary) -> SubmissionRow` — builds a Home row for a persisted draft,
  substituting the shared placeholder (`"—"`) for `vessel`/`tripEndDate` when not yet captured, and
  a fixed `"You"` for `createdBy` (there is no real user identity yet).
- `merge(draftRows:serverRows:) -> [SubmissionRow]` — every row, **newest first** by `sortDate`.

Keeping these as plain static functions (no `@MainActor`, no dependency on
`MergingRecordsRepository`) makes them trivially unit-testable from any context, independent of the
repository's own actor isolation.

### 3. `SubmissionRow` gains ordering/identity metadata, not new displayed content

`SubmissionRow` (`Common/Components/Table/SubmissionsTable.swift`) gains:

- `localID: UUID?` — set for a local Unsent row (so `DraftAction`/resume can look up the persisted
  draft), `nil` for a server row.
- `sortDate: Date` — used only by `RecordsMerging.merge`, defaulted to `.distantPast` for existing
  call sites that don't care about ordering.

Both are **excluded** from `SubmissionRow`'s existing content-based `Equatable`/`Hashable`
conformance, so no existing test/call site needed to change its expectation that two rows with the
same displayed content are equal.

### 4. `HomeViewModel` — explicit loading/empty/error states, never an indefinite spinner

```swift
@Observable @MainActor final class HomeViewModel {
    enum LoadState { case loading, loaded, empty, failed }
    private(set) var rows: [SubmissionRow] = []
    private(set) var loadState: LoadState = .loading
    func load() async { ... }
}
```

`HomeView` calls `load()` in `.task` and again whenever the Create-a-catch-record journey stack
collapses back to Home (`.onChange(of: router.path)`, guarded to `newPath.isEmpty`), so a resumed
draft that was saved further, submitted, or deleted is reflected without requiring an app
relaunch. Per the accessibility instructions, every state has an explicit, non-spinner-forever
presentation: a labelled loading row, a plain "no records yet" empty state, or an accessible error
banner (icon + text + colour, never colour alone) with a retry button that calls `load()` again.
Local Unsent drafts are always available offline-first regardless of the stub server call's
outcome — `RecordsLoadError.unavailable` is only raised if the local draft store itself fails,
which should not normally happen.

### 5. Scope: still stubbed server side, no real submitted-record journey

`StubServerRecordsProvider`'s fixtures are unchanged in shape from the original UI-only mock (3
fixed rows, "20 Nov 2020" / ACHILLES / J.Smith). Tapping a Submitted/Amended/Late row remains inert
(`CatchRecordRouting.entryRoute(for:)` only resolves an entry route for `.unsent`) — the future
journey for reviewing/amending an already-submitted record is explicitly deferred to a later ADR,
as agreed.

### 6. Amendment (2026-11) — a locally-submitted draft stays in the merged list

Bugfix, detailed fully in ADR-0014's 2026-11 amendment: a completed catch record was vanishing from
Home because the local draft was deleted on successful submission (ADR-0014 decision #6) and the
stub server (decision above) never returns it either. `allRecords()` now replaces
`allUnsentDrafts()` as this repository's local-side read, so a draft flagged submitted
(`UnsentDraftSummary.isSubmitted`) still contributes a row — rendered via `RecordsMerging.row(for:)`
as `.submitted`, with `localID: nil` (not resumable/deletable) and its already-captured trip end
date, rather than disappearing or reverting to the "—" placeholder.

## Consequences

- Home's list is now genuinely data-driven and offline-first: local drafts are always shown even
  with no connectivity or if the (stubbed) server call fails, and a draft persists and reappears
  across app restarts (ADR-0014).
- `DraftActionViewModel.resumeDraft()` looks up the persisted payload by `row.localID` (when
  present) before resuming the journey at its last completed section (see ADR-0014 §5, amended), so
  "Complete" on a real Unsent row actually loads what was previously captured; a row with no
  `localID` (e.g. a hand-built preview/test row) still routes forward, just with a blank draft. A
  draft only ever exists once its vessel has been captured, so resuming skips straight past vessel
  selection — it is never shown again once answered (see ADR-0013 amendment).
- Coverage: `RecordsRepositoryTests` (pure `RecordsMerging` functions + end-to-end
  `MergingRecordsRepository`) and `HomeViewModelTests` (all four load states, recovery after
  failure) meet the ≥95% core-logic coverage target.

## References

- ADR-0004 (API-shaped stub seam pattern, reused for `ServerRecordsProviding`/`RecordsProviding`).
- ADR-0014 (on-device draft persistence — the local half of this merge).
- `docs/design-specs/home.md` (visual states, accessibility annotations, copy table).
- GOV.UK Design System, *Notification banner* (error/status presentation pattern) —
  https://design-system.service.gov.uk/components/notification-banner/

## Amendment (2026-12) — real server records close the "still stubbed" gap

Closes the gap flagged in decision #5/"Scope" above. `RemoteServerRecordsProvider`
(`Features/Common/Data/RecordsRepository.swift`) is now the production `ServerRecordsProviding`,
backed by `CatchRecordServicing.listCatchRecords` (ADR-0025). `CatchRecordHostView` wires it using
the app-wide Catch Recording Service connector shared via the new `\.catchRecordListingService`
environment key (seeded from `CatchRecordServicesFactory.make` in `RecordCatchApp`, the same
connector instance `CatchRecordSubmissionCoordinator` uses) — never a second, independently
configured connector. `StubServerRecordsProvider` remains the default for previews and `-uiTest*`
launches, which must never depend on live network access.

**Why this mattered (AC2/AC5 correctness gap).** Before this amendment, Home only ever showed a
backend-held Submitted/Amended record if it also happened to exist as a local SwiftData row on
*this* device. A record submitted from another device, or surviving a reinstall of the app, was
invisible — silently failing AC2 ("the record is displayed... as Submitted") and AC5 ("...as
Amended") for anything other than "this exact device's own local database".

**Fetch scope.** `listCatchRecords(limit: 100, status: nil)` — no `status` filter ("fetch all" per
the agreed approach), since Submitted *and* Amended records must both be visible, and a `DRAFT`
the backend holds but this device never created locally should still surface rather than vanish.
`100` is the Catch Recording Service's own documented maximum `limit` (`docs/api/catch-recording-
service-openapi.yaml`'s `ListLimit` parameter) — there is no cursor/offset parameter in the current
API contract, so a user with more than 100 records would not see the remainder on Home. This is a
known, flagged limitation (not silently truncated without record), tracked as a follow-up pending
either a higher negotiated limit or real server-side pagination.

**Status source of truth per row origin.** A local row (`RecordsMerging.row(for: UnsentDraftSummary)`)
keeps resolving via `CatchRecordStatusResolver.status(queueState:backendStatus:submissionCount:)` —
it alone has live on-device queue state (Complete/Pending, AC3/AC4). A server-origin row
(`RecordsMerging.row(for: CatchRecordListingItemDTO)`) has no such state, so it instead trusts the
backend's own pre-computed `displayStatus` field directly via the new
`CatchRecordStatusResolver.status(backendDisplayStatus:)` overload — AC8's "the UI must determine
the appropriate status using the backend status together with the applicable UI business rules" is
satisfied by applying the correct rule for each row's origin, not by re-deriving Amended from a
`submissionCount` a server-only row doesn't have on-device.

**De-duplication ("no duplicate IDs shown").** A record submitted from this device is, once
accepted, present in **both** sources: the local SwiftData row (retained — see decision #6 above)
and now also `listCatchRecords`'s own response. `RecordsMerging.merge(draftRows:serverRows:)` drops
any server row whose `id` matches a local row's `serverID` (`CatchRecordEntity.serverID`,
newly exposed on `UnsentDraftSummary`/`SubmissionRow`) — the local row always wins, since only it
carries live queue state.

**Scope still deferred.** Tapping a Submitted/Amended row — whether local or server-origin —
remains inert, exactly as decision #5 above already deferred to a future ADR.

**Coverage:** `RecordsRepositoryTests` (row-building from `CatchRecordListingItemDTO`, dedup rules,
`RemoteServerRecordsProvider` success/failure/filter-scope, and an end-to-end merged-list test with
a server-only Amended record) and `CatchRecordStatusResolverTests` (the new
`backendDisplayStatus:` overload, exhaustive over `DisplayCatchRecordStatus`).
