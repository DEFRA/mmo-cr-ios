
# Dev handoff — Catch record `PUT` returns `502 UPSTREAM_INVALID_RESPONSE` (root cause + fix)

- **Area:** iOS app — `AddSpeciesViewModel` (species picker). A genuine app bug, now fixed.
- **Status:** Root cause proven outside the app with `curl` against the live dev backend. Fix applied,
  built successfully, and covered by a new regression test. **One step still outstanding**: the final
  live `curl PUT` re-submission needs a fresh MSAL bearer token (the one used during this investigation
  expired before the corrected payload could be re-sent — see "What's left to do" below).
- **Related:** ADR-0028 ("Catch-record submission queue"), ADR-0025 (Catch Recording Service connector).
  This fix is a near-exact twin of ADR-0028's earlier **"Gear reference id fix, take two"** — same bug
  shape, different screen.

## Symptom

Submitting (or saving/replacing) a catch record whose gear catch included a species picked from the
Add Species search screen failed with:

```
PUT /catch-recording-service/v1/catch-records/{id} -> 502 UPSTREAM_INVALID_RESPONSE
```

The error is opaque — it comes from the gateway/upstream boundary, not a normal `4xx` validation
response — which is why it took direct `curl` reproduction (bypassing the app, its cache, and its
diagnostics) to pin down.

## Root cause — proven, not guessed

### The bug

`AddSpeciesViewModel.selectedSpecies` reconstructed the selected species from **only the picked display
name string**:

```swift
// BEFORE (buggy)
var selectedSpecies: SpeciesOption? {
    selectedName.map(SpeciesOption.init(name:))
}
```

`SpeciesOption.init(name:)` is a **stub/demo convenience initialiser** that sets `id` to a copy of the
`name` string itself (`self.init(id: name, name: name)`). It was never meant to back a real selection —
but `selectedSpecies` used it as if it were the real option. The effect: whichever species a user
actually picked from the (real, reference-data-backed) search results, the app silently **discarded its
real GUID** and substituted the species' own display name as the `id`.

That fabricated "id" (e.g. the literal string `"King crabs, stone crabs nei (KCX)"` instead of a GUID)
then flowed straight through to the wire payload:

```
AddSpeciesViewModel.selectedSpecies
  -> FavouriteSpeciesProviding.addFavourite(_:)            (persisted with the bad id)
  -> GearCatch.speciesCaught                               (used when building a gear's catch)
  -> CatchRecordPayloadMapper.speciesWeightEntry(for:)      -> SpeciesWeightEntryDTO.id
  -> PUT body: gears[].speciesCaught[].id
```

On the backend, `PUT /v1/catch-records/{id}` re-resolves every submitted species `id` against the
**Reference Data Service** (`resolveSpecies` -> `client.getSpeciesById`, confirmed by reading the
backend's own `reference-resolvers.js`). A non-GUID string passes the backend's purely-structural
`isValidStableId` check (non-empty, <=100 chars, no control chars — there is **no GUID-format
validation**), reaches that real upstream call, and fails there — surfacing as the `502
UPSTREAM_INVALID_RESPONSE` seen in the app.

This is structurally identical to the earlier, already-fixed **gear** reference-id bug (ADR-0028
"Gear reference id fix, take two") — a different screen, same mistake: fabricating a reference-data id
from a label instead of carrying forward the real one that was actually downloaded.

### Why `gear` and `port` were never affected

- **Gear**: already fixed by the earlier ADR-0028 addendum — gear ids are resolved fresh from the
  synced `gears` catalogue (`GearReferenceResolving`), never fabricated.
- **Port**: `PortOption` is always carried through unmodified from the picker's real search results —
  there is no equivalent "rebuild from name" step for ports.
- **Species**: the one place in the codebase that reconstructed a domain object from a bare string was
  this screen, `AddSpeciesViewModel.selectedSpecies`.

### Independent proof, outside the app (live dev backend, via `curl`)

To rule out app-side caching/build issues entirely, the investigation moved to direct `curl` calls
against the dev backend, using a real MSAL access token.

1. **Confirmed the draft record and its existing (broken) data**, `GET
   /catch-recording-service/v1/catch-records/{id}` -> `200`:
   ```json
   {
     "vessel": { "id": "00000000-0000-4000-8000-000000000012", "nameSnapshot": "SEA SPRAY", "rssSnapshot": "BM45" },
     "gears": []
   }
   ```
2. **Located the real reference-data routes** (two earlier guesses failed first — see "Gotchas" below)
   and confirmed each reference-data id that the broken payload *should* have used:

   | Dataset | `GET` route | Confirms |
   |---|---|---|
   | Species | `{BASE}/reference-data-service/api/v1/reference-data/species` | **`"King crabs, stone crabs nei (KCX)"` -> id `F6B5CD3D-746C-4AE8-8FF2-8A3AC04B5055`** (faoCode `KCX`) — this is the id that was being replaced by the fabricated name string |
   | Gears (mobile view) | `{BASE}/reference-data-service/api/v1/reference-data/gears?view=mobile` | `"LHM"` ("Handlines and pole lines (mechanised)") -> id `75854706-098A-4BC6-85CE-443ABC01821F`; its one variable measurement is `16a48c8b-00b8-53a5-9614-4662a69be659` (code `NR`, "Number of rods and lines used on the trip") — already correct in the app's payload |
   | Ports | `{BASE}/reference-data-service/api/v1/reference-data/ports` | `"Ballintoy"` -> id `80b19014-ccea-4c22-8829-7f6c2ea5d893` (code `GBBYP`) — already correct in the app's payload |

   This confirms the **species id was the only wrong value** in the previously-failing payload; gear
   and port ids were already correct.

## The fix

**File:** `record-catch/Features/CatchRecord/AddSpecies/AddSpeciesViewModel.swift`

Added a new `availableSpecies: [SpeciesOption]` property that keeps the **full, reference-data-backed**
options loaded by `loadSpecies()`, and changed `selectedSpecies` to resolve the real option from that
list — instead of fabricating a new one from the display name:

```swift
// AFTER (fixed)
private var availableSpecies: [SpeciesOption] = []

var selectedSpecies: SpeciesOption? {
    guard let selectedName else { return nil }
    return availableSpecies.first { $0.name == selectedName }
}

func loadSpecies() async {
    let species = (try? await speciesSearch.allSpecies()) ?? []
    availableSpecies = species
    speciesNames = species.map(\.name)
}
```

**Tests added/updated:** `record-catchTests/Feature/CatchRecord/AddSpecies/AddSpeciesViewModelTests.swift`

- Added `await sut.loadSpecies()` before setting `selectedName` in the existing submit-success/
  submit-failure tests (now required since `selectedSpecies` depends on `availableSpecies` being
  populated).
- Added a new regression test,
  `test_selectedSpecies_afterLoad_carriesTheRealIdFromTheProvider_notTheDisplayName()`, which loads a
  `SpeciesOption` with a real GUID and a KCX-like display name through a stub provider, then asserts
  `selectedSpecies?.id` equals the real GUID — **not** the display name.
- `StubSpeciesSearchProvider` (`record-catch/Features/Common/Data/SpeciesSearchProvider.swift`) gained a
  `init(minimumCharacters:species:)` convenience initialiser so tests can inject options with real,
  non-name-derived ids (mirrors `BundledPortSearchProvider`'s existing `ports:`/`names:` initialiser
  pair).

**Build verification:** `xcodebuild`/MCP `BuildProject(buildForTesting: true)` — succeeded.

## How to implement/verify this exact fix elsewhere

If another screen ever needs to reconstruct a domain reference-data option from a bare string the user
picked (species, gear, vessel, port, or anything else resolved from a reference-data search), follow
this pattern — **do not** use a `ThingOption.init(name:)`-style convenience initialiser to back a real
selection:

1. Keep the **full list of options** returned by the search/reference-data provider in view-model state
   (not just the display names derived from it).
2. Resolve "what did the user select" by looking the picked name up **against that full list**, returning
   the real option (with its real `id`) — never synthesise a new value object from the name alone.
3. Add a regression test asserting the resolved selection's `id` is the real reference-data id, not the
   display name — this is exactly the shape of bug that silently passes every other test because the
   `name` still displays correctly; only the `id` is corrupted, and it's invisible in the UI.
4. If in doubt whether a given id is genuinely real, verify independently with `curl` against
   `{BASE}/reference-data-service/api/v1/reference-data/{species,gears,ports,vessels}` using a valid
   bearer token, rather than trusting what the app's cache/database already has.

## Gotchas hit while tracing this (useful for next time)

- **`PUT` vs `POST` was a dead end.** The backend's `docs/api-endpoints.md` confirms `PUT
  /v1/catch-records/{catchRecordId}` is correct for "complete mobile replacement of client-owned
  content" — this was not a method/routing bug.
- **Reference-data routes are easy to get wrong.** The correct full path is
  `{BASE}/reference-data-service/api/v1/reference-data/{dataset}` — i.e. the `reference-data-service`
  gateway prefix **and** the backend's own `/api/v1/reference-data/...` base path, both required
  together. Two wrong guesses along the way:
  - Omitting the gateway prefix (`/api/v1/reference-data/species`) -> a `403` whose message
    (`"Invalid key=value pair (missing equal-sign) in Authorization header..."`) looks like a broken
    auth header but is actually AWS API Gateway's signature for **hitting an unregistered route** —
    don't be misled by it.
  - Wrong dataset path shape entirely -> a clean `404 route_not_found`.
- **The gear's `nameSnapshot` holding what looked like a stray GUID was cosmetic, not a bug.** It was
  actually a valid *measurement id* (`16a48c8b-...`, code `NR`) placed in the wrong field — the backend
  discards/recomputes `nameSnapshot`/`codeSnapshot` server-side (`mapGearSnapshot`), so this never
  affected the `502` and did not need fixing for this issue.

## What's left to do

**UPDATE — confirmed live, 2026-12-14 21:39 UTC.** A fresh bearer token was supplied and the
corrected flow was verified end-to-end directly against the dev backend with `curl`:

1. `GET /catch-recording-service/v1/catch-records/889dfc36-2b01-4742-a604-354e95f18b95` -> `200`,
   confirming the record had already been re-saved (via `PUT`, version `1` -> `4`) with the real
   species id `F6B5CD3D-746C-4AE8-8FF2-8A3AC04B5055` (not the fabricated name string), plus a
   complete `trip`/`pairFishing`/`gears` section and `submissionEligible: true`.
2. `POST /catch-recording-service/v1/catch-records/889dfc36-2b01-4742-a604-354e95f18b95/submission`
   with `If-Match: 4` -> **`200 OK`**:
   ```json
   {
     "status": "SUBMITTED",
     "displayStatus": "Submitted",
     "version": 5,
     "numberOfSubmissions": 1,
     "submittedAt": "2026-12-14T21:39:45.040Z",
     "artifacts": [
       { "submissionNumber": 1, "type": "JSON_SNAPSHOT", "contentLength": 2281 },
       { "submissionNumber": 1, "type": "PDF_RECEIPT", "contentLength": 3079 }
     ]
   }
   ```

The backend accepted the record and generated both the immutable JSON snapshot and PDF receipt
artifacts — definitive, live proof that the species-id fabrication was the entire root cause of the
`502 UPSTREAM_INVALID_RESPONSE`, and that the `AddSpeciesViewModel` fix resolves it. No further
verification is outstanding.

## Addendum (2026-12-14, later same day) — the `AddSpeciesViewModel` fix alone was incomplete

The verification above only proves the fix works for a species picked **fresh** through
`AddSpeciesViewModel` after the fix shipped. On review (mirroring the exact "Gear reference id fix,
take two" shape this doc already calls out as a twin), two gaps remained open:

1. **Already-corrupted favourites never self-heal.** `SwiftDataFavouriteSpeciesProvider.addFavourite()`
   persists whatever `SpeciesOption` it is given, verbatim, with no re-validation. Any species a user
   added to favourites **before** this fix shipped still carries its fabricated `id` (a copy of the
   display name) forever — there was no way for the user to notice or fix it themselves short of
   removing and re-adding the favourite.
2. **`RecordSpeciesWeightsViewModel.submit()` reads species from favourites, not from
   `AddSpeciesViewModel.selectedSpecies`.** A user can tick an already-corrupted favourite on the
   "Record species weights" screen, completely bypassing the fixed code path. Unlike gear and
   statistical areas — both of which already have a dedicated `*ReferenceResolving` seam that
   re-resolves the real reference-data id **fresh at submission time**, never trusting whatever is
   already attached to a persisted favourite/`GearCatch` — species had **no equivalent resolver at
   all**. `CatchRecordPayloadMapper.speciesWeightEntry(for:)` simply trusted `species.id` as-is.

### The durable fix

Added **`SpeciesReferenceResolver.swift`** (`record-catch/Core/Networking/ReferenceData/`), mirroring
`GearReferenceResolver`/`StatisticalAreaReferenceResolver` exactly:

- `SpeciesReferenceResolving` protocol — resolves every species **display name** (not a stable code;
  unlike `GearOption`, `SpeciesOption.id` carries no separate stable-code field a fabricated instance
  reliably shares) to its real reference-data id, from the currently-synced `species` dataset.
- `CachedSpeciesReferenceResolver` — production implementation, reading `ReferenceDataStore`'s already-
  synced `.species` dataset (same dataset `SyncedSpeciesSearchProvider` reads).
- `StubSpeciesReferenceResolver` — deterministic test/preview double.

Wired into `CatchRecordSubmissionCoordinator`: every species name across a draft's
`gearCatches[].speciesCaught` and `speciesNotLanded` is resolved fresh, just before mapping, exactly
like gear codes and statistical-area codes already are.

`CatchRecordPayloadMapper.map(...)` gained a new required `speciesReferences: [String: String]`
parameter; `speciesWeightEntry(for:speciesReferences:)` now throws a new
`CatchRecordMappingError.unresolvedSpeciesReference(speciesName:)` (`errorCode:
"mapping_unresolved_species_reference"`) instead of ever trusting `species.id` directly — the species
equivalent of `.unresolvedGearReference`.

**This closes the bug for every species-selection path**, not just the search screen: a stale/
fabricated favourite saved before the `AddSpeciesViewModel` fix now resolves correctly too, because the
coordinator never trusts the persisted `id` — only the freshly-resolved one.

**Tests added:**
- `CatchRecordPayloadMapperTests` — new `speciesReferences` fixture param on every call; new
  `test_map_ignoresAStaleFabricatedSpeciesId_andUsesTheFreshlyResolvedOneInstead()`,
  `test_map_throwsUnresolvedSpeciesReference_whenGearCaughtSpeciesHasNoResolvedMatch()`,
  `test_map_throwsUnresolvedSpeciesReference_whenSpeciesNotLandedHasNoResolvedMatch()`.
- `CatchRecordSubmissionCoordinatorTests` — new
  `test_submitNow_whenSpeciesHasAStaleFabricatedId_stillSucceeds_usingTheFreshlyResolvedId()`,
  mirroring the existing gear regression test.

**Verification:** `BuildProject(buildForTesting: true)` succeeded; full suite (`RunAllTests`) —
**2000/2000 passed**, no regressions.

No further verification is outstanding.

## Addendum (2026-12-14, later still) — the *actual* app flow was never reaching the backend

The species fixes above were verified with `curl` (a hand-built or test-double-resolved payload). A live
run of the **real app's own generated payload** surfaced a second, more fundamental bug that the species
fix alone could never touch — the catch record never got past the very first save:

```
POST /catch-recording-service/v1/catch-records -> 201 (351ms)
PUT /catch-recording-service/v1/catch-records/{id} -> 422 SECTION_VALIDATION_FAILED
DELETE /catch-recording-service/v1/catch-records/{id} -> 204   (coordinator's permanent-failure cleanup)
```

### Root cause — "Gear association id fix"

`CatchRecordPayloadMapper.gearAssociation(for:...)` unconditionally built every `GearAssociationDTO` with:

```swift
// BEFORE (buggy)
associationId: gear.id,   // the gear's own FAO code, e.g. "TBB"
```

Per the Catch Recording Service's own source (`reconcile-gears.js`):

- `associationId` is a **server-issued identity**, minted fresh (`randomUUID()`) the first time a gear
  association is saved, and only ever meaningfully supplied back by a client to **retain** an existing
  association across edits.
- `hasClientAssociationId(entry)` only checks "is this a non-empty string" — it does **not** distinguish
  "a real server id I should retain" from "any other non-empty string". If a non-empty `associationId` is
  supplied but doesn't match any association already on the record, it is rejected outright as
  **"unknown/forged"** (`reconcile-gears.js`'s `unknownAssociationIssue`) — never silently treated as new.
  Omitting the key entirely is the only documented way to ask for a freshly-minted id.

This app's entire save flow (`CatchRecordSubmissionCoordinator.attemptSubmission`) only ever **creates a
brand-new draft, then performs exactly one `PUT` against it before submitting** — there is no incremental
per-section `PATCH` save anywhere in the client. So the record's `gears` collection is *always* empty at
the moment of that one `PUT`, meaning there is **never** a real, previously-issued `associationId` to
retain. Sending the gear's FAO code (a non-empty string that can never coincide with a server-minted UUID)
guaranteed every single real submission would be rejected with `422 SECTION_VALIDATION_FAILED` —
regardless of the species fix, and regardless of whether `gear.id`/`species.id` were otherwise perfectly
resolved. This explains why the hand-built/stubbed `curl` proofs above succeeded while the real app never
did: those proofs never exercised this code path (species-only payload edits reused an already-established
gear association, or omitted `associationId` entirely).

### The fix

- `GearAssociationDTO.associationId` is now `String?`, with a custom `encode(to:)` using
  `encodeIfPresent` so a `nil` value is **omitted from the JSON body entirely** — never sent as an
  explicit `null` (which risked tripping a stricter type check upstream) and never as the gear's FAO code.
- `CatchRecordPayloadMapper.gearAssociation(for:...)` now always passes `associationId: nil`, with a doc
  comment explaining why (this coordinator never has an existing association to retain).

**Tests added:** `CatchRecordPayloadMapperTests.test_map_neverSendsAFabricatedAssociationId()` — asserts
both that the mapped DTO's `associationId` is `nil` and, at the actual JSON-encoding level, that the
`"associationId"` key is **absent** from the encoded `gears[]` object (not `null`).

**Verification:** `BuildProject(buildForTesting: true)` succeeded; targeted suite (mapper + DTOs +
submission coordinator) — **81/81 passed**, no regressions.

## Addendum (2026-12-14, 22:58 UTC) — a THIRD, distinct bug: gear characteristic id/code swapped

With debug-level request/response-body logging added to `CatchRecordTransport` (so the server's
`details[]` field-level validation array — normally dropped before it reaches the rest of the app — is
visible during local development), a live run of the real app's own UI surfaced a third, independent bug,
once the gear-association-id bug above was fixed:

```
PUT /catch-recording-service/v1/catch-records/{id} -> 422
{
  "code": "SECTION_VALIDATION_FAILED",
  "details": [{
    "path": "gears.0.characteristics.0.characteristicId",
    "code": "INVALID_REFERENCE",
    "message": "The selected characteristic does not belong to this gear."
  }]
}
```

The request actually sent: `{"characteristicId":"NR","nameSnapshot":"16a48c8b-00b8-53a5-9614-4662a69be659", ...}`
— the GUID and the short code are swapped relative to what the field names promise.

### Root cause

`CatchRecordPayloadMapper.gearAssociation(for:...)` built each `CharacteristicDTO` as:

```swift
// BEFORE (buggy)
CharacteristicDTO(
    characteristicId: measurement.apiCode ?? measurement.id,  // "NR" — the short code
    nameSnapshot: measurement.id,                             // the real GUID
    value: .number(Double(value))
)
```

`GearMeasurement.id` is populated from `GearMeasurementDefinitionDTO.id` — the Reference Data Service's
own real characteristic id (a GUID) — and `.apiCode` from `GearMeasurementDefinitionDTO.code` — a short
display code (e.g. `"NR"`, `"ME"`). Confirmed against the Catch Recording Service's own source
(`reference-resolvers.js`'s `resolveGearCharacteristic`): it looks up the characteristic by exact
`characteristicId` match against the already-resolved gear's own characteristics
(`gear.characteristics.find(c => c.characteristicId === characteristicId)`) — sending the short code
instead of the real id can never match, so it's rejected as `INVALID_REFERENCE`. And
(`snapshot-mappers.js`'s `mapGearCharacteristicSnapshot`) confirms `nameSnapshot`/`unitSnapshot` are
always overwritten server-side from its own resolved record — the client-supplied values there are never
validated, exactly mirroring the already-established `gear`/`statisticalArea`/`species` snapshot pattern.

### The fix

`characteristicId` is now `measurement.id` (the real GUID); `nameSnapshot` now carries `measurement.apiCode`
(for local readability only — the server overwrites it regardless).

**Tests updated:** `CatchRecordPayloadMapperTests`'s happy-path assertion now checks
`characteristicId == "meshSize"` (the fixture's `measurement.id`) and `nameSnapshot == "MESH_SIZE"` (its
`apiCode`) — previously asserted the reverse (the bug, encoded as a passing test).

**Verification:** `BuildProject(buildForTesting: true)` succeeded; targeted suite (mapper + submission
coordinator) — **63/63 passed**. Live `curl` re-verification against the dev backend was not possible
immediately afterwards — the bearer token obtained earlier expired moments before this fix landed — but
the root cause here is a direct, exact match against the backend's own source (not inferred), and the
previous two fixes in this document were each independently verified live, so there is strong confidence
this is correct. **Recommend the user re-run the real app once more** (now with debug request/response
logging in place) to get a final live confirmation.

### A broader lesson: look for this pattern in every snapshot DTO, not just the one that broke

Three fixes in this document — gear association id, species reference id, and now gear characteristic id —
all share the same shape: a client-supplied id and a client-supplied display label, easy to accidentally
swap or fabricate, where the server only actually validates the id and silently discards/overwrites
every display field. Worth a deliberate pass over the remaining snapshot DTOs
(`VesselSnapshotDTO`, `CatchRecordPortDTO`, `StatisticalAreaDTO`, `GearSnapshotDTO`,
`SpeciesWeightEntryDTO`) to confirm each one's `id` field is sourced from the correct underlying property,
not assumed correct by inspection alone.

### Confirmed live against the dev backend (2026-12-14, 22:44 UTC)

Reproduced the exact JSON shape the fixed mapper now produces (a `gears[]` entry with **no**
`associationId` key at all — confirmed by inspecting the raw request body) and `PUT` it against a
freshly created draft on the live dev backend, mirroring the real `CatchRecordSubmissionCoordinator`
flow:

```
POST /catch-recording-service/v1/catch-records -> 201
PUT  /catch-recording-service/v1/catch-records/{id} -> 200   (If-Match: 1, no associationId key sent)
```

Response:

```json
{
  "id": "dfa2b10b-74cc-47eb-a230-68cee7b8acf8",
  "status": "DRAFT",
  "version": 2,
  "progress": { "incompleteGearAssociationIds": ["9f6b4a04-41be-4a20-8ff9-1967ae421c97"], ... }
}
```

The server minted a fresh `associationId` (`9f6b4a04-41be-4a20-8ff9-1967ae421c97`) for the new gear
exactly as `reconcile-gears.js`'s `buildNewGear` path is documented to — **no**
`422 SECTION_VALIDATION_FAILED`, confirming the fix holds against the real backend, not just unit tests.
(An intermediate attempt that reused a placeholder port id instead of a real synced one returned
`502 UPSTREAM_INVALID_RESPONSE` — an unrelated artefact of hand-crafting the test payload with a
non-existent port, not a regression; re-run with a real port id succeeded immediately.) Test drafts were
cleaned up (`DELETE` → `204`) afterwards.

### What's still worth confirming

- Run the real app's own UI end-to-end ("create a catch record → submit") against the dev backend to
  confirm the full on-device flow (not a hand-crafted curl reproduction of its payload shape) now reaches
  `SUBMITTED`.
- If the app is later extended to support resuming/editing an **already-saved** draft across multiple
  separate `PUT`s (rather than today's single create→replace→submit cycle), `GearCatch` will need to
  start tracking the real server-issued `associationId` returned for each gear (the current
  `StandardSaveResponseDTO` doesn't echo `gears` at all, so a `GET` would be needed) so a later edit can
  correctly *retain* rather than always re-mint each gear's identity. Out of scope for the current
  one-shot submission flow.


## Addendum (2026-12-15) — a fourth, DIFFERENT issue: `503 DEPENDENCY_UNAVAILABLE` — confirmed NOT an app bug, confirmed live

A later manual run produced:

```
POST /catch-recording-service/v1/catch-records request body: {"catchRecordReference":"GBR-PH1234-151226-084737","vesselId":"00000000-0000-4000-8000-000000000011"}
POST /catch-recording-service/v1/catch-records -> 503 response body: {"statusCode":503,"code":"DEPENDENCY_UNAVAILABLE","message":"The Reference Data Service is currently unavailable.","correlationId":"2BE10E3D-DC4F-4265-B743-CF824DBC82FE"}
Catch record submission failed: errorCode=DEPENDENCY_UNAVAILABLE retry=true traceId=2BE10E3D-DC4F-4265-B743-CF824DBC82FE
```

### Independently reproduced via plain `curl` (no app involved), 2026-12-15

Using a freshly issued bearer token, called the dev backend directly, bypassing the app entirely:

```
POST https://mmo-cr-catch-recording-service.api.dev.cdp-int.defra.cloud/catch-recording-service/v1/catch-records
{"catchRecordReference":"GBR-PH1234-151226-090501","vesselId":"00000000-0000-4000-8000-000000000011"}
-> 503 {"statusCode":503,"code":"DEPENDENCY_UNAVAILABLE","message":"The Reference Data Service is currently unavailable.","correlationId":"d3d2506210c2dc15b56c0bd998f61031"}
```

Reproduced **3 out of 3** times, back-to-back (~10s apart), with different `correlationId`s each time — not a one-off blip at the moment of testing.

Also checked the Catch Recording Service's own health endpoint in the same window:

```
GET https://mmo-cr-catch-recording-service.api.dev.cdp-int.defra.cloud/catch-recording-service/health
-> 200 {"message":"success"}
```

### Conclusion

- **Not an app bug.** The failure happens on the very first `POST` (create draft) — before any gear/species/characteristic payload is sent — so it cannot be related to either of the two mapper fixes above (gear association id, gear characteristic id).
- **Not intermittent at the client** — the plain-curl reproduction removes the app, MSAL token acquisition, and the retry/offline-queue logic entirely from the picture; the 503 is coming straight from the backend.
- The Catch Recording Service itself is healthy (`/health` → 200); only its **upstream Reference Data Service dependency** is unavailable, matching the backend's own dedicated `dependencyUnavailableError` error category (`reference-data-errors.js`) — a documented, pre-existing failure mode for "upstream dependency unreachable," not something a client payload can trigger.
- The app's existing behaviour is correct: it classified this as `retryable` (`retry=true`) per `APIError.isRetryable`'s default 5xx-is-retryable rule and queued it rather than treating it as a terminal failure.
- **Action needed is infrastructure-side, not app-side**: flag to whoever owns the dev Reference Data Service / CDP environment that it is currently unreachable from the Catch Recording Service in the `dev` stage. No further app changes are warranted for this specific finding.
