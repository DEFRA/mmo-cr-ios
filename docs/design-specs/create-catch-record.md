# Design Spec — Create a catch record, Part 1 (UI only)

Feature: bilingual "Create a catch record" journey, Part 1 — three screens: Draft action,
Select vessel, Did your trip start and finish today?
Scope: **UI only**. No persistence, networking, or offline sync. Vessels are a static list behind
a swappable provider; the reference number is a display-only placeholder. See
[ADR-0003](../adr/0003-create-catch-record-navigation.md) for the navigation architecture.

## Entry points

- **Home → "Create a new catch record"** (`Home.createRecordButton`) calls
  `router.startNew()` → pushes straight to **Select vessel** (no existing draft).
- **Home → submissions table date link** for an **Unsent** row calls
  `CatchRecordRouting.entryRoute(for:)`, which resolves to `.draftAction(row)` and pushes
  **Draft action**. Any other status resolves to `nil` and stays inert (unchanged from today).

## Screen 1 — Draft action (`CatchRecord.draftAction.*`)

Rendered via `ViewTemplate(title: "")` (empty title — the screen renders its own caption + H1).

1. Caption "New catch record" (`AppTypography.pageCaption`, `govBlue`).
2. H1 — "What do you want to do with your draft record?" (`TitleText`).
3. `RadioGroup` — Complete (`.option.complete`) / Delete (`.option.delete`).
4. `PrimaryButton` "Save and continue" (`.saveContinue`).
5. **Delete** + continue → destructive `confirmationDialog` ("Delete this draft record?" /
   confirm `.deleteConfirm` / cancel `.deleteCancel`). Confirm → `router.popToRoot()` (back to
   Home). Cancel → dialog dismisses, selection unchanged.
6. **Complete** + continue → `router.push(.selectVessel)`.

## Screen 2 — Select vessel (`CatchRecord.selectVessel.*`)

1. Caption "New catch record", H1 "Select the vessel for this trip".
2. `RadioGroup` sourced from `VesselProviding` (`StaticVesselProvider`: ACHILLES, HERCULES) —
   `.option.achilles` / `.option.hercules`.
3. `PrimaryButton` "Save and continue" (`.saveContinue`).
4. Continue → `router.push(.tripStartedToday(referenceNumber: <placeholder>))`.

## Screen 3 — Did your trip start and finish today? (`CatchRecord.tripToday.*`)

1. Caption "New catch record", display-only reference number header
   (`.referenceNumber`, placeholder e.g. `A1234520260727150815`, `bodySmall`/`textSecondary`).
2. H1 "Did your trip start and finish today?".
3. Two hint paragraphs: "Select yes if you're recording today's trip now." / "Select no if you're
   recording a trip from another day — you'll then enter the dates."
4. `RadioGroup` Yes (`.option.yes`) / No (`.option.no`).
5. `PrimaryButton` "Save and continue" (`.saveContinue`).
6. Continue → `router.push(.placeholderNextStep)` — a minimal placeholder screen ("Next step —
   coming soon") that ends Part 1 of the journey.

## Screen — Late-submission nudge (`CatchRecord.submissionNudge.*`)

Interposed after a valid **trip end (return) date** when the trip ended **more than 24 hours** before
"now" (records must be submitted within 24 hours of a trip ending). The decision is pure
(`SubmissionNudge.isNeeded` / `daysLate`) with an injectable clock, so it is deterministic in tests.

1. Caption "New catch record", display-only reference number header (`.referenceNumber`).
2. H1 "This catch record is being submitted **x days** after the trip end date"
   (`.heading`, `x` = whole calendar days late via `%lld`).
3. Guidance paragraph: "Catch records must be submitted within 24 hours of a trip ending."
   (`.body`).
4. Link "Check the trip end date is correct before you continue" (`.checkDateLink`) — a real
   `Button` (44×44pt target, `.isLink` trait) that pops back to the trip end date screen to correct
   the date.
5. `PrimaryButton` "Save and continue" (`.saveContinue`) → acknowledges and continues into the port
   sub-journey (the same next step the return date screen would have taken).

When the trip ended **within** 24 hours (or the entered date is in the future), the nudge is skipped
and the journey continues straight into the port sub-journey.

## Screen — Check your answers (`CatchRecord.checkYourAnswers.*`)

Ends the journey. Reached from the landing-storage sub-journey; a read-only summary of every value
captured in `CatchRecordDraft`, each row pairing a label with a "Change" control that returns the
user into the journey at the screen where that value was captured. See ADR-0011 for the per-gear
model (`GearCatch`) this section renders.

1. Caption "New catch record", display-only reference number header (`.referenceNumber`).
2. H1 "Check your answers" (`.heading`).
3. Ordered sections (`.section.<id>`), each an H2-level heading:
   - **Trip** (`.section.trip`) — vessel, departure date, return date, departure port, return
     port. Always rendered, even with zero rows if nothing has been captured yet.
   - **One section per selected gear** (`.section.gear.<gearId>`, titled by the gear's own name,
     e.g. "Seine nets", since it is untranslated reference data rather than app copy) — that
     gear's name, its captured required measurements (e.g. mesh size, Change → gear-measurements)
     and variable measurements (e.g. times shot, Change → select-gear), **its own** statistical
     area and the species caught **using that gear** (name + weight above minimum size, plus
     below-minimum/discarded weights where captured). The subrectangle and species caught are
     captured **per gear**, not once for the whole trip (ADR-0011) — a trip using two gears shows
     two of these sections, one per gear.
   - **Species not landed** (`.section.speciesNotLanded`) — one row set per species kept
     onboard/in keep pots (name + weight). This remains a single, trip-level section (unlike
     species caught) since it is asked once, after every gear's catch has been recorded. Omitted
     entirely when empty.
4. Each row (`.change.<rowId>`) shows a label + formatted value and a "Change" link
   (`AppColors.linkText`, underlined) that pushes the route for the screen where that value was
   captured (e.g. dates → trip-date screen, ports → select-port screen, area → catch-location map,
   vessel → select-vessel, gear → gear-measurements, species → the relevant weights screen).
   - For **trip-level** rows, tapping Change **pushes forward** into the journey (not a pop) so the
     existing "Save and continue" flow naturally returns here once the user re-confirms the changed
     value.
   - For a **gear's statistical area or species-caught** row, tapping Change instead returns
     **straight back** to Check your answers once that one gear's mini re-entry (catch-location map
     → species screen) is saved, rather than continuing through any other selected gears' screens
     (ADR-0011) — since walking through every other gear again would be a disproportionate
     detour for what is usually a single-field correction.
5. **Declaration and submission** (added after this spec was first written — see the Figma
   screenshot provided when this was built, and the deviation register below): beneath the last
   section, a bold declaration notice (`.declaration.notice`) explains what submitting the record
   means, followed by a three-point bullet list (`.declaration.bulletList`). There is **no separate
   confirmation checkbox** — "Accept and submit trip details" (`.accept`) is itself the acceptance
   action (GOV.UK Design System "Check answers" pattern:
   https://design-system.service.gov.uk/patterns/check-answers/). Tapping it submits the record:
   online, via the (stubbed) submission API, routing to the "submitted" screen on success or
   showing a recoverable inline error (`.submitError`) on failure; offline, the draft is saved and
   the journey routes to the "saved on this device" screen instead (BR-SUB-008/AC10/AC11). This
   replaced an earlier, separate "Confirmation" screen reached from a "Save and continue" button
   here — the design now puts the declaration and the accept action directly on this screen.

### Deviation register — Check your answers vs the supplied Figma screenshot

Recorded per the [figma-design instructions](../../.github/instructions/figma-design.instructions.md)
deviation-register requirement; followed (not silently overridden), for governance to log:

- The screenshot formats dates as `DD/MM/YYYY` (e.g. "03/07/2026"); this app uses the existing
  long-style format (e.g. "27 July 2026") already used across the journey (`DateFormatter`,
  `.dateStyle = .long`) rather than switching to match the screenshot.
- The screenshot shows a single "Gear used" section with a flat "Gear type" row; this app
  keeps **one section per selected gear** (ADR-0011), which is a deliberate, already-decided data
  model and is not changed by this merge.
- The screenshot's rows stack the label above the value; this app keeps the existing label/value
  side-by-side row layout (`HStack`) used throughout the rest of the journey, for visual
  consistency with every other screen.
- The screenshot has no caption or reference number above the heading; this app keeps the existing
  caption + reference number header used on every other screen in the journey.
- The screenshot's copy ("Statistical sub area", "Weight legally discard") differs slightly from
  this app's existing field labels; existing app copy was kept rather than matched verbatim.
- The screenshot shows a "Not landed: Yes" row; this app's "Species not landed" section omits a
  redundant yes/no row (it is only shown at all once there is something not landed).

## Screen — Select the statistical sub area (`CatchRecord.catchLocationNearestAreas.*`)

Added after this spec was first written, from a supplied Figma screenshot (see the deviation
register below). Interposed between the catch-location map's "Other" button and the existing
manual type-to-search screen (`CatchLocationManualEntry/`): tapping "Other" on the map now opens
this radio-button screen first, offering a faster pick than typing a code, with its own "Other"
option reaching the manual screen for when the correct area still isn't listed.

1. Caption/reference number header (`.referenceNumber`), as on every other screen.
2. H1 — "Select the statistical sub area where the majority of your catch was caught using
   `<gear>`?" (`.heading`, `%@` = the gear's description with measurements, matching
   `catchLocation.heading`'s placeholder).
3. The map screen's existing three hint paragraphs, reused verbatim (`catchLocation.hint.nearest`,
   `.hint.select`, `.hint.other`).
4. `RadioGroup` (`.radioGroup`) — one option per statistical sub area nearest the trip's departure
   port (`.option.<code>`, up to 9, nearest first — `BundledNearestSubrectangleProvider`), followed
   by "Other" as the final option in the **same** list (`.option.other`, reusing
   `catchLocation.otherButton`'s "Other"/"Arall" copy).
5. `PrimaryButton` "Save and continue" (`.saveContinue`).
6. Continue with a listed area selected → writes it into this gear's `GearCatch.statisticalArea`
   and enters the species sub-journey, identical to tapping that area on the map. Continue with
   **"Other"** selected → `router.push(.catchLocationManualEntry(...))`. Continue with **nothing**
   selected → inline error (`.error`, `catchRecord.nearestAreas.validation.none`) and no navigation.
7. The trip's departure port is always known by the time this screen is reachable — there is no
   journey path into the catch-location sub-journey without first selecting a departure port — so
   the nearest-areas lookup always has a coordinate to rank against in practice. It still degrades
   to offering only "Other" (rather than crashing) if that invariant is ever broken, or if the
   bundled lookup itself fails.

### Deviation register — nearest-areas screen vs the supplied Figma screenshot

Recorded per the [figma-design instructions](../../.github/instructions/figma-design.instructions.md)
deviation-register requirement; followed (not silently overridden), for governance to log:

- The heading ends in "?", written as an instruction rather than a question ("Select the
  statistical sub area where…caught using `<gear>`?"). GOV.UK Design System style would either drop
  the trailing "?" or rephrase as a genuine question ("Where was…?"); the screenshot's exact wording
  was kept as-is rather than corrected.
- The screenshot lists "Other" as the final row in the same radio list with no separating line. The
  GOV.UK Design System Radios pattern normally shows an "or" divider before a conceptually distinct
  option like "Other" (https://design-system.service.gov.uk/components/radios/); the screenshot's
  layout (no divider) was followed instead.

## States (per screen)


| State | Trigger | Presentation |
|---|---|---|
| Default | Initial | No option selected, no error |
| Selected | User taps an option | `RadioOption.isSelected`, VoiceOver `.isSelected` trait |
| Error on submit | "Save and continue" tapped with no selection | Inline red error (icon + text) below the group, red border around the group, VoiceOver "Error:" / "Gwall:" prefix; does **not** navigate |

Load/empty/networking states are **future-API placeholders** — out of scope while vessels and the
reference number are static/stubbed. When Select vessel is backed by a real API, add
loading/empty/error states there without changing this journey's navigation or validation pattern.

## Colours / typography / spacing

Reuses the Sign In / Home tokens unchanged: `govBlue` (caption/header), `govGreen` (primary
button), `errorRed` (validation), `textPrimary`/`textSecondary`, `AppTypography.pageCaption` /
`pageTitle` / `body` / `hint` / `error` / `button`, `AppSpacing.small/medium/large`.

## Copy table (en / cy)

Welsh values below are **placeholders pending translation**; each is marked `needs_review` in the
String Catalog (never a `[CY-TODO]` prefix in rendered copy).

| Key | English | Welsh (placeholder) |
|---|---|---|
| `catchRecord.caption` | New catch record | Cofnod dalfa newydd |
| `catchRecord.draftAction.heading` | What do you want to do with your draft record? | Beth hoffech chi ei wneud gyda'ch cofnod drafft? |
| `catchRecord.draftAction.option.complete` | Complete this record | Cwblhau'r cofnod hwn |
| `catchRecord.draftAction.option.delete` | Delete this record | Dileu'r cofnod hwn |
| `catchRecord.draftAction.validation.none` | Select what you want to do with your draft record | Dewiswch beth hoffech chi ei wneud gyda'ch cofnod drafft |
| `catchRecord.draftAction.delete.title` | Delete this draft record? | Dileu'r cofnod drafft hwn? |
| `catchRecord.draftAction.delete.message` | This cannot be undone. | Ni ellir dadwneud hyn. |
| `catchRecord.draftAction.delete.confirm` | Delete record | Dileu'r cofnod |
| `catchRecord.draftAction.delete.cancel` | Cancel | Canslo |
| `catchRecord.selectVessel.heading` | Select the vessel for this trip | Dewiswch y llong ar gyfer y daith hon |
| `catchRecord.selectVessel.option.achilles` | ACHILLES | ACHILLES |
| `catchRecord.selectVessel.option.hercules` | HERCULES | HERCULES |
| `catchRecord.selectVessel.validation.none` | Select a vessel | Dewiswch long |
| `catchRecord.tripToday.heading` | Did your trip start and finish today? | Wnaeth eich taith ddechrau a gorffen heddiw? |
| `catchRecord.tripToday.hint.yes` | Select yes if you're recording today's trip now. | Dewiswch ie os ydych chi'n cofnodi taith heddiw nawr. |
| `catchRecord.tripToday.hint.no` | Select no if you're recording a trip from another day — you'll then enter the dates. | Dewiswch na os ydych chi'n cofnodi taith o ddiwrnod arall — byddwch wedyn yn nodi'r dyddiadau. |
| `catchRecord.tripToday.option.yes` | Yes | Ie |
| `catchRecord.tripToday.option.no` | No | Na |
| `catchRecord.tripToday.validation.none` | Select whether your trip started and finished today | Dewiswch a wnaeth eich taith ddechrau a gorffen heddiw |
| `catchRecord.saveContinue` | Save and continue | Cadw a pharhau |
| `catchRecord.submissionNudge.heading` | This catch record is being submitted %lld days after the trip end date | Mae'r cofnod dalfa hwn yn cael ei gyflwyno %lld diwrnod ar ôl dyddiad diwedd y daith |
| `catchRecord.submissionNudge.body` | Catch records must be submitted within 24 hours of a trip ending. | Rhaid cyflwyno cofnodion dalfa o fewn 24 awr i daith yn dod i ben. |
| `catchRecord.submissionNudge.checkDateLink` | Check the trip end date is correct before you continue | Gwiriwch fod dyddiad diwedd y daith yn gywir cyn i chi barhau |
| `catchRecord.placeholder.nextStep.heading` | Next step | Cam nesaf |
| `catchRecord.placeholder.nextStep.message` | This part of the journey is coming soon. | Bydd y rhan hon o'r daith ar gael yn fuan. |
| `catchRecord.checkYourAnswers.heading` | Check your answers | Gwiriwch eich atebion |
| `catchRecord.checkYourAnswers.change` | Change | Newid |
| `catchRecord.checkYourAnswers.section.trip` | Trip | Taith |
| `catchRecord.checkYourAnswers.section.gear` | Gear used | Offer a ddefnyddiwyd |
| `catchRecord.checkYourAnswers.section.speciesCaught` | Species caught | Rhywogaethau a ddaliwyd |
| `catchRecord.checkYourAnswers.section.speciesNotLanded` | Species not landed | Rhywogaethau na chafodd eu glanio |
| `catchRecord.checkYourAnswers.label.vessel` | Vessel | Llong |
| `catchRecord.checkYourAnswers.label.departureDate` | Departure date | Dyddiad ymadael |
| `catchRecord.checkYourAnswers.label.returnDate` | Return date | Dyddiad dychwelyd |
| `catchRecord.checkYourAnswers.label.departurePort` | Departure port | Porthladd ymadael |
| `catchRecord.checkYourAnswers.label.returnPort` | Return port | Porthladd dychwelyd |
| `catchRecord.checkYourAnswers.label.statisticalArea` | Statistical area | Ardal ystadegol |
| `catchRecord.checkYourAnswers.label.gear` | Gear | Offer |
| `catchRecord.checkYourAnswers.label.speciesName` | Species | Rhywogaeth |
| `catchRecord.checkYourAnswers.label.weightAbove` | Weight landed | Pwysau a laniwyd |
| `catchRecord.checkYourAnswers.label.weightBelow` | Weight below minimum size | Pwysau o dan y maint lleiaf |
| `catchRecord.checkYourAnswers.label.weightDiscarded` | Weight legally discarded | Pwysau a waredwyd yn gyfreithiol |
| `catchRecord.checkYourAnswers.label.weightNotLanded` | Weight kept onboard | Pwysau a gadwyd ar y llong |
| `catchRecord.checkYourAnswers.declaration.notice` | By submitting this record, you agree that the information you've given is complete and correct. | Drwy gyflwyno'r cofnod hwn, rydych yn cytuno bod y wybodaeth a roddwyd gennych yn gyflawn ac yn gywir. |
| `catchRecord.checkYourAnswers.declaration.body` | By submitting your catch record, you're confirming | Drwy gyflwyno'ch cofnod dalfa, rydych yn cadarnhau |
| `catchRecord.checkYourAnswers.declaration.bullet.weight` | The weight of fish you have landed is accurate | Bod pwysau'r pysgod rydych wedi'u glanio yn gywir |
| `catchRecord.checkYourAnswers.declaration.bullet.tolerance` | This is within permitted tolerance levels | Bod hyn o fewn y lefelau goddefiant a ganiateir |
| `catchRecord.checkYourAnswers.declaration.bullet.action` | Fishing authorities may take action in respect of inaccurate catch recording | Gall awdurdodau pysgota gymryd camau mewn perthynas â chofnodi dalfa anghywir |
| `catchRecord.checkYourAnswers.accept` | Accept and submit trip details | Derbyn a chyflwyno manylion y daith |
| `catchRecord.checkYourAnswers.submitFailed` | Could not submit your catch record. Check your connection and try again. | Methwyd â chyflwyno'ch cofnod dalfa. Gwiriwch eich cysylltiad a rhowch gynnig arall arni. |
| `a11y.errorPrefix` | (existing) Error: | Gwall: |

## Accessibility annotations

- **Radio groups**: each `RadioGroup` is a single accessibility container labelled by the
  screen's H1; each `RadioOption` carries `.isSelected` when chosen so VoiceOver announces state
  changes (WCAG 4.1.3 Status Messages via the `.isSelected` trait, not colour alone).
- **Errors**: icon + `errorRed` text + red border, combined into one accessibility element with a
  hidden "Error:" / "Gwall:" prefix (WCAG 3.3.1 Error Identification); submitting with no
  selection does not navigate, keeping errors recoverable in place (WCAG 3.3.4).
- **Destructive delete**: uses `confirmationDialog` with a `.destructive` role button, so
  VoiceOver announces it distinctly and it requires an explicit second tap (WCAG 3.3.4 — Error
  Prevention for a data-loss action).
- **Reference number**: presented as a plain static label (`.referenceNumber`), read by VoiceOver
  as ordinary text; not interactive.
- **Dynamic Type**: all copy renders via `TitleText`/`ParagraphText`/`LocalizedText` (no fixed
  frames that would clip at 200%/accessibility sizes).
- **Targets**: `RadioOption` rows and `PrimaryButton` meet the 44×44pt minimum already established
  by those shared components.
- **Reduce Motion**: the push/pop transition honours `UIAccessibility.isReduceMotionEnabled`
  through the standard `NavigationStack` transition (no custom animation added).
- **Language of parts**: all rendered copy goes through `LocalizedText`, carrying the active
  language identifier for correct VoiceOver pronunciation (WCAG 3.1.2).
- **Check your answers**: section headings carry `.isHeader` (H2-level, under the screen's H1) so
  VoiceOver rotor navigation can jump between sections; each row is a single accessibility element
  (`.accessibilityElement(children: .contain)`) so the label and value are announced together, and
  each "Change" control is a real `Button` with the `.isLink` trait, a 44×44pt minimum target
  (`AppControlSize.buttonHeight`), and a composed accessibility label ("Change <field label>", e.g.
  "Change Departure port") rather than a bare "Change" — so VoiceOver users can distinguish the many
  Change links on the screen without extra exploration. Dynamic Type is honoured throughout (no
  fixed frames on label/value text); colour contrast for the link text meets 4.5:1 (WCAG 1.4.3);
  Welsh copy for this screen is `needs_review` pending translation, per the copy table above.

## Reference number placeholder note

The Select vessel → Trip-started-today reference number is a **static placeholder** (matching the
existing internal demo value `A1234520260727150815`) generated client-side with no format
guarantee. It is not derived from any backend and must be replaced once a real submission/reference
API exists — tracked as a future-phase dependency, not part of this UI-only slice.

## Screen — Select port / Add port (`CatchRecord.selectPort.*` / `CatchRecord.addPort.*`)

Updated 2026-11-27 to match three supplied screenshots ("Port departure.png", "Port selection.png",
"Port selection 16.png"): no hint paragraph under the question, and the secondary button reads
"Add port" rather than "Add another port".

1. **No favourite ports saved, or "Add port" from a Select-port screen** (`AddPortView`): caption
   "New catch record", display-only reference number header (`.referenceNumber`), H1 that reflects
   which port is being added — "Enter the port or closest port you set off from"
   (`.heading`, `returnPhase == nil`/`.departure`) or "Enter the port or closest port you returned
   to" (`.return.heading`, `returnPhase == .return`) — type-to-search field (`SearchDropdownField`,
   "Type to search (minimum 2 characters)"), `PrimaryButton` "Save and continue" (`.saveContinue`).
   The blank-field inline validation message matches the same phase
   (`.validation.enter`/`.return.validation.enter`). First-time entry (`returnPhase == nil`, no
   favourites yet) saves the port to favourites and continues straight to "Select the port you set
   off from" (see below) — there is **no** "Was `<port>` your departure and return port?"
   confirmation step (see "Removed screen" below). Reached via "Add port" from an existing
   Select-port screen (`returnPhase` set), it returns to that same screen on save, now correctly
   worded for the leg it was reached from rather than always showing the departure wording.
2. **Favourite ports saved** (`SelectPortView`, reused for both legs via `SelectPortPhase`):
   caption, reference number header, H1 "Select the port you set off from"
   (`.selectPort.departure.heading`) or "Select the port you returned to"
   (`.selectPort.return.heading`) — no hint paragraph — `RadioGroup` of the user's favourite ports
   (`.option.<name>`), and `SecondaryButton` "Add port" (`.addPort`, identifier stays `.addAnother`)
   that pushes the Add-port search screen above. Picking a port submits and routes on immediately
   (no separate "Save and continue" step): departure → return, return → gear sub-journey.

### Removed screen — Was `<port>` your departure and return port?

The "Was `<port>` your departure and return port?" confirmation screen (previously
`CatchRecord.confirmSamePort.*`, documented below) is **not part of the supplied designs** and has
been removed: `AddPortViewModel.completionRoute` now always continues straight to "Select the port
you set off from" after a first-time save. A user whose trip left from and returned to the same
port now picks it again on the return select screen, rather than being asked once up front. The
historical spec for the removed screen is kept below for reference; its route case, view, view
model and `catchRecord.confirmSamePort.*` copy have all been deleted from the app.

### Deviation register

- Select-port screens no longer show a hint paragraph under the H1 question. This matches GOV.UK
  guidance for a single, self-explanatory question and has no accessibility impact (the heading
  alone is sufficient context for the radio group it labels).

## Screen — Was `<port>` your departure and return port? (`CatchRecord.confirmSamePort.*`) — REMOVED, historical record only

Reached only from **`AddPortView`'s first-time entry** (`returnPhase == nil` — no favourite ports
saved yet), immediately after the searched port is saved to favourites. Lets a user whose trip left
from and returned to the same port skip answering the departure/return port questions separately.

1. Caption "New catch record", display-only reference number header (`.referenceNumber`).
2. H1 "Was `<port>` your departure and return port?" (`.heading`, `%@` = the port just saved).
3. Hint paragraph (`.hint`): "Select yes if you left from and returned to the same port. Select no
   if you used a different port for departure and return."
4. `RadioGroup` Yes (`.option.yes`) / No (`.option.no`).
5. `PrimaryButton` "Save and continue" (`.saveContinue`) and `SecondaryButton` "Add another port"
   (`.addAnother`, reuses `catchRecord.addAnotherPort`) if the saved port was wrong.
6. **Yes** → writes the same `PortOption` into both `CatchRecordDraft.departurePort` and
   `.returnPort`, then enters the gear sub-journey directly (`CatchRecordRouting.gearEntryRoute`),
   **bypassing** both "Which port did you leave from?"/"Which port did you return to?" screens.
7. **No** → continues to `.selectPort(phase: .departure, …)` as before, so the user can pick (or
   add) different ports for each leg.
8. **Add another port** → returns to `AddPortView` (`returnPhase: nil`) to search again.

Reaching this screen from an existing select screen's "Add another port" button
(`returnPhase != nil`) is **unaffected** — that flow still routes straight back to the originating
select screen, since one port may already be fixed by the time that button is used.

### Copy additions (en / cy)

| Key | English | Welsh (placeholder, `needs_review`) |
|---|---|---|
| `catchRecord.confirmSamePort.heading` | Was %@ your departure and return port? | Ai %@ oedd eich porthladd ymadael a dychwelyd? |
| `catchRecord.confirmSamePort.hint` | Select yes if you left from and returned to the same port. Select no if you used a different port for departure and return. | Dewiswch ie os wnaethoch chi adael a dychwelyd i'r un porthladd. Dewiswch na os defnyddiwyd porthladd gwahanol ar gyfer ymadael a dychwelyd. |
| `catchRecord.confirmSamePort.option.yes` | Yes | Ie |
| `catchRecord.confirmSamePort.option.no` | No | Na |
| `catchRecord.confirmSamePort.validation.none` | Select whether this was your departure and return port | Dewiswch ai dyma oedd eich porthladd ymadael a dychwelyd |

### Accessibility annotations

Identical pattern to `LandingStorageView`/`SelectPortView`: single accessibility container for the
`RadioGroup` labelled by the H1; `.isSelected` trait conveys the chosen option (never colour alone);
inline error is icon + `errorRed` text + red border with the "Error:"/"Gwall:" prefix and does not
navigate on submit (WCAG 3.3.1/3.3.4); `PrimaryButton`/`SecondaryButton` meet the 44×44pt minimum;
all copy renders via `LocalizedText`/`TitleText`/`ParagraphText` so Dynamic Type scales to 200%/
accessibility sizes without clipping.

## Screen — What gear did you use? — variable (per-trip) measurements (`CatchRecord.selectGear.*`)

Reached in the gear sub-journey when the user already has favourite gears. The user ticks each gear
used on the trip (multi-select checkboxes). See ADR-0010 for the required-vs-variable measurement
model.

Gears carry two kinds of measurement, both from gear reference data:

- **Required** (e.g. mesh size) — fixed to the gear, captured once on the gear-measurements screen
  when the gear is added to favourites, and shown here as the checkbox subtitle (e.g. "100mm mesh").
- **Variable** (e.g. number of times shot) — change per trip, captured **here**.

### Conditional reveal

Ticking a gear reveals its variable-measurement field(s) directly beneath the checkbox, indented
with a grey left rule — the GOV.UK "conditionally revealing a related question" pattern. Seine nets
reveals a single whole-number field, "Number of times gear was shot on trip"
(`.variable.<gearId>.timesShot`). Unticking hides the field again.

### Validation

"Save and continue" (`.saveContinue`):

1. At least one gear must be ticked, else the group-level inline error
   `catchRecord.selectGear.validation.none` (`.error`).
2. Every **ticked** gear's variable measurements must be valid whole numbers, else an inline field
   error `catchRecord.gear.measurement.validation.wholeNumber` under the offending field. Unticked
   gears are never validated.

On success **every** ticked gear (with its own captured variable values attached) is written to
`CatchRecordDraft.gearCatches` — one entry per gear, in favourites order — and the journey routes
to the catch-location screen for the **first** confirmed gear. "Add another gear" (`.addAnother`)
opens the Add-gear search screen.

### Multi-gear loop (see ADR-0011)

The statistical area and species caught are captured **per gear**, not once for the whole trip:
after "Which species did you catch with `<gear>`?" is saved, the journey checks whether more
selected gears remain —

- If so, it loops back to the catch-location map for the **next** gear (so the user repeats
  "Where was most of your catch caught using `<gear>`?" → "Which species did you catch with
  `<gear>`?" once per selected gear).
- Otherwise (a single selected gear, or the last of several), it continues to the trip-level
  "Will any of the catch not be landed straight away?" question, exactly as for a single gear.

No numeric "gear 2 of 3" progress indicator is shown between loops — the gear-named heading on
each screen is enough to orient the user.

## Screen — Remove gear from vessel (`CatchRecord.removeGear.*`)

Adapted for mobile from a supplied web design (no Figma — see §1/§7 of the
[figma-design instructions](../instructions/figma-design.instructions.md) for the no-Figma fallback).
Reached from a new "Remove gear" link (`CatchRecord.selectGear.removeGear`) beneath the
Save-and-continue/Add-another-gear buttons on `SelectGearView`, shown whenever at least one
favourite gear exists.

1. Caption/reference-number header, H1 "Remove gear from vessel `<VESSEL>`" (`.heading`, `%@` = the
   selected vessel name — see the deviation register below for how the web design's separate bold
   vessel-name display was adapted).
2. Hint paragraph "Select all that apply" (`.hint`), matching the web design exactly.
3. `CheckboxGroup` listing every favourite gear (`.option.<gearCode>`), each with the same
   already-localised measurement-summary subtitle as `SelectGearView` (e.g. "100mm mesh" — see
   `GearOption.checklistSubtitle(localize:)`, shared between both screens).
4. `PrimaryButton` "Continue" (`.continue` — not "Save and continue": nothing is saved here, only
   removed).
5. **Validation:** at least one gear must be ticked, else the group-level inline error
   `catchRecord.gear.remove.validation.none` (`.error`) — mirrors `RemoveSpeciesView`.
6. **Confirmation:** a valid "Continue" opens a destructive confirmation dialog ("Remove the
   selected gear?" / "This cannot be undone." — `catchRecord.gear.remove.confirm.*`) before anything
   is actually removed — see the deviation register below for why this step was added.
7. **On confirm:** every ticked gear is deleted from the on-device favourites store
   (`FavouriteGearProviding.removeFavourite(id:)`, ADR-0023) and taken out of the current trip's
   `CatchRecordDraft.gearCatches` if it was already selected, so the in-progress record never
   references a favourite that no longer exists. A removal failure (e.g. offline) surfaces a
   recoverable error banner (`catchRecord.gear.remove.removeFailed`) and leaves the screen as-is.
8. **Routing after a successful removal:** back to `SelectGearView` if any favourite gear remains,
   or to `AddGearView` if the last one was just removed — reusing
   `CatchRecordRouting.gearEntryRoute`, the same rule used when first entering the gear sub-journey.

Removal here is **on-device only** for now: `VesselFavouritesServicing.removeFavouriteGear` exists
on the Catch Recording Service connector (ADR-0025) but, like the rest of the favourites surface, is
not yet wired to a live backend.

### Copy additions (en / cy)

| Key | English | Welsh (placeholder, `needs_review`) |
|---|---|---|
| `catchRecord.removeGear.heading` | Remove gear from vessel %@ | Tynnu offer o'r llong %@ |
| `catchRecord.removeGear.hint` | Select all that apply | Dewiswch bopeth sy'n berthnasol |
| `catchRecord.removeGear.continue` | Continue | Parhau |
| `catchRecord.selectGear.removeGear` | Remove gear | Tynnu offer |
| `catchRecord.gear.remove.validation.none` | Select at least one gear to remove | Dewiswch o leiaf un darn o offer i'w dynnu |
| `catchRecord.gear.remove.confirm.title` | Remove the selected gear? | Tynnu'r offer a ddewiswyd? |
| `catchRecord.gear.remove.confirm.message` | This cannot be undone. | Ni ellir dadwneud hyn. |
| `catchRecord.gear.remove.confirm.confirm` | Remove | Tynnu |
| `catchRecord.gear.remove.confirm.cancel` | Cancel | Canslo |
| `catchRecord.gear.remove.removeFailed` | Could not remove this gear. Check your connection and try again. | Methwyd â thynnu'r offer hwn. Gwiriwch eich cysylltiad a rhowch gynnig arall arni. |
| `catchRecord.gear.measurementSubtitle.meshSize` | %dmm mesh | rhwyll %dmm |

### Accessibility annotations

Identical pattern to `RemoveSpeciesView`: single accessibility container for the `CheckboxGroup`;
the group-level inline error is icon + `errorRed` text + red border with the "Error:"/"Gwall:"
prefix and does not navigate on submit (WCAG 3.3.1/3.3.4); the destructive confirmation step uses
the system `confirmationDialog`, announced by VoiceOver with its title and both actions; the
removal-failure banner is icon + `errorRed` text, never colour alone; `PrimaryButton` meets the
44×44pt minimum; all copy renders via `LocalizedText`/`TitleText`/`ParagraphText` so Dynamic Type
scales to 200%/accessibility sizes without clipping.

### Deviation register

- **Vessel name folded into a single H1**, rather than the web design's separate bold vessel-name
  display beneath the heading — matches how this app's other screens already embed a dynamic value
  directly into their H1 (e.g. `GearMeasurementsView`'s "Enter the measurements for `<gear>`").
  Logged for governance (Delivery Architecture).
- **Added a destructive confirmation dialog** ("Remove the selected gear?") not present in the
  supplied web design, which removes immediately on "Continue". This app's established pattern for
  every other destructive action (`DraftActionView`, `RemoveSpeciesView`) confirms before an
  irreversible delete; WCAG 2.2 AA favours a recoverable/confirmed action over an immediate
  irreversible one, so the design is followed in layout/copy but overridden on this one safety
  behaviour. Logged for governance.
- **Generic measurement-subtitle checklist form reinstated**, reversing the mesh-size-specific-to-
  generic-"`<label>`: `<value>`" change recorded in
  [ADR-0012](../adr/0012-gear-reference-data-catalogue.md) §4. The checkbox subtitle on both
  `SelectGearView` and this screen now reads e.g. "100mm mesh" / "2 dredges" via
  `GearMeasurement.checklistSubtitleKey`/`GearOption.checklistSubtitle(localize:)` — still fully
  generic across the whole gear catalogue (every required-measurement id maps to its own short
  form), not reverted to a mesh-only hard-code. Matches the supplied Figma ("Gear selection") and
  web ("Remove gear") designs exactly. Logged for governance.
- **Add-gear screen heading and placeholder copy updated** to match the supplied design exactly
  ("Enter the gear you want to add to your list" / "Type to search (minimum 2 characters)",
  replacing "What gear did you use?" / "Type to search") — the field's own visible label is now
  hidden (mirrors `AddPortView`) since the heading already states the question.

### Check your answers

One section per selected gear (titled by the gear's own name) shows that gear's name, then
required-measurement rows (Change → gear-measurements), then variable-measurement rows with their
captured values (Change → this select-gear screen), then that gear's own statistical area and
species caught. Change on the area/species rows returns straight back to Check your answers once
resaved, rather than looping through any other gears again (ADR-0011).

### Copy additions (en / cy)

| Key | English | Welsh (placeholder, `needs_review`) |
|---|---|---|
| `catchRecord.gear.variableMeasurement.timesShot` | Number of times gear was shot on trip | Nifer y gweithiau y taflwyd yr offer ar y daith |

### Accessibility annotations

- The revealed field is a **single simple question** placed immediately after its checkbox in the
  accessibility tree, per GOV.UK guidance. GOV.UK documents a known WCAG 2.2 SC 4.1.2 (Name, Role,
  Value) limitation that screen-reader users are not always notified when a reveal appears/hides;
  simple reveals (one field) tested acceptably, so this is followed rather than blocked.
- The field has a visible label (`Number of times gear was shot on trip`), a stable identifier, and a
  number-pad keyboard. Errors are text + icon and announced with the "Error:" / "Gwall:" prefix
  (WCAG 3.3.1); submitting invalid does not navigate (WCAG 3.3.4).
- Checkbox state is conveyed by the tick glyph and `.isSelected` trait, never colour alone. Tap
  targets meet 44×44pt; Dynamic Type is honoured (a "seine nets selected" preview covers the revealed
  field at accessibility sizes).

### Deviation register

- The shared `CheckboxGroup` component was extended with an optional per-option conditional reveal
  (generic + backwards-compatible convenience init) — no existing DesignSystem component rendered a
  conditional reveal. Logged for governance (Delivery Architecture).

See [ADR-0011](../adr/0011-per-gear-catch-grouping.md) for the per-gear `GearCatch` model and multi-gear journey loop this section relies on.

## Trip date screens (`CatchRecord.tripDate.departure.*` / `.return.*`)

Reused single screen (`TripDateView`/`TripDateViewModel`, driven by `TripDatePhase`) collecting
the trip departure and return dates, reached from the "No" answer on "Did your trip start and
finish today?".

1. Caption "New catch record", display-only reference number header, H1 from `TripDatePhase`
   ("When did you leave for your trip?" / "When did you return from your trip?").
2. **Native `DatePicker`** (`TripDatePicker`, `.compact` style) — see the deviation register entry
   below and [ADR-0017](../adr/0017-native-date-picker-for-trip-dates.md). Defaults to today (or
   the resumed draft's already-captured date). Range-constrained rather than validated: departure
   allows any day up to and including today; return allows the departure date up to today.
3. `PrimaryButton` "Save and continue" (`.saveContinue`).
4. Departure continue → pushes the return variant, carrying the parsed departure date. Return
   continue → the late-submission nudge (if the trip ended more than 24 hours ago — see
   `SubmissionNudge`) or straight into the port sub-journey.
5. Reached via "Change" from Check your answers → returns straight back there instead of
   continuing the rest of the journey (ADR-0013).

### Copy (en / cy)

| Key | English | Welsh |
|---|---|---|
| `catchRecord.tripDate.departure.hint` | Select the date you left for your trip. | Dewiswch y dyddiad y gwnaethoch adael am eich taith. *(needs_review — awaiting linguist sign-off)* |
| `catchRecord.tripDate.return.hint` | Select the date you returned from your trip. | Dewiswch y dyddiad y gwnaethoch ddychwelyd o'ch taith. *(needs_review — awaiting linguist sign-off)* |

### Accessibility annotations

- The picker exposes an `accessibilityLabel` equal to the screen's H1 question and a stable
  `<prefix>.picker` accessibility identifier for VoiceOver/XCUITest.
- No inline error state exists for this screen (see deviation register) — every selectable date is
  valid by construction, so there is nothing to announce as an error.
- Verified at `.accessibility5` Dynamic Type and in the Welsh locale via the existing screen
  previews; the picker's own popover calendar is Apple-maintained UI.

### Deviation register

- **Replaced the GOV.UK *Date input* day/month/year component (`DateEntryField`) with a native
  SwiftUI `DatePicker`** for both trip-date screens, and replaced explicit inline validation with a
  range-constrained selection (no invalid date is selectable). This is a deliberate deviation from
  the GOV.UK Design System's default date-input pattern — see
  [ADR-0017](../adr/0017-native-date-picker-for-trip-dates.md) for the full rationale, and the
  accepted data-quality trade-off (the picker always shows a concrete date, defaulted to today,
  rather than forcing an explicit entry). Logged for governance (Delivery Architecture).
- The Welsh hint copy above is a same-session draft translation, not yet linguist-reviewed.
