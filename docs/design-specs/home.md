# Design Spec — Home / "Your trips" (UI only)

**Last read:** 2 October 2026. **Source:** a user-supplied screenshot of the updated Figma design —
the Figma API token had expired, so the design was not fetched via the `fetch-figma-design` skill
for this update. Diffed against the previously-recorded spec below; changes are a copy-only pass
(titles, phone hours, a status-help footnote) — no layout, data, routing or navigation changes. See
the **Deviation register** near the end of this document for open items raised against this read.

Feature: bilingual Home / trips-overview screen for the DEFRA / MMO Catch Recording iOS app.
Scope: no real auth or Keychain-backed auth yet. Server records (Submitted/Amended/Late) are
sourced from a **stub** (`StubServerRecordsProvider` — see ADR-0015) which returns **no
fixtures** pending the real backend, so Home only ever shows genuine data; pagination is driven
by whatever real rows exist. The bottom tab bar is out of scope. **Local Unsent drafts are real,
persisted, offline-first data** (SwiftData-backed, see ADR-0014), merged with the (currently
empty) stubbed server rows by `HomeViewModel`/`MergingRecordsRepository` (ADR-0015) — newest
first, loading/empty/error states explicit. `HomeView` is the production screen and
**supersedes** `TripsOverviewDemoView` (kept only as a component showcase).

## Layout (inside `ViewTemplate`)

Rendered via `ViewTemplate(title:warning:) { content }`, inheriting the shared `ViewHeader`
(Back / GOV.UK / language toggle), a scrollable content area and `ViewFooter`. The **warning box and
the page title are rendered by `ViewTemplate` itself** (the warning above the title); `HomeView`
supplies them as parameters. Content, top to bottom:

1. **`WarningBox`** (`Home.warningBox`) — injected via `ViewTemplate(warning:)` so it appears at the
   very top of the content, **above** the title. Blue-bordered box with a solid **gov-blue banner
   containing white "Important" text**, and the message on the white body below.
   `.accessibilityElement(children: .combine)` announces "Important, &lt;message&gt;".
2. **Page title** — "Your trips" rendered by `ViewTemplate` via `TitleText` (`pageTitle`, bold,
   `textPrimary`/black) with the `.isHeader` trait. (Shared change: `ViewTemplate` now renders every
   screen's title as a bold black heading rather than the previous gov-blue caption.)
3. **One intro paragraph** — `home.intro.webOnly` ("To edit trips or manage your account
   settings, use the web service."). The two "View trips you've already submitted."/"Select an end
   date…" paragraphs (`home.intro.viewSubmitted`/`home.intro.selectDate`) were removed: they are
   absent from the current design and had zero Swift usages.
3. **Trips table** — `SubmissionsTable` with a header row (Trip end date | Vessel | Status |
   Created by) and a first-class Created-by column. Column headers carry
   `.accessibilityAddTraits(.isHeader)`. Existing divider / border / status-tag styling and the
   date-cell link button are retained; status tags render on a single line (`.lineLimit(1)` +
   `.fixedSize`). Rows are now **data-driven** (see ADR-0015): every persisted, not-yet-submitted
   local draft (Unsent — resumable/deletable, see the Draft-action screen) merged with whatever
   real server records exist (currently none — `StubServerRecordsProvider` returns an empty list
   pending the real backend, so Home never shows placeholder/example rows), newest first. A
   draft field not yet captured (vessel/trip end date) renders as a placeholder ("—") rather than
   being omitted. With no local drafts and no server records, Home shows its Empty state (see
   below) rather than any rows.
4. **`PaginationControls`** + pure `PaginationState` — renders "← Previous · Showing 1 to 4 of 4 ·
   [1] · Next →". Stubbed single page (so Previous/Next are hidden per the GDS pattern).
5. **`ExpandableHelpSection`** (generic `content:` form) — "Help with catch recording"
   (`home.howToRecord.title`, `Home.howToRecord`), collapsed by default. Four sub-sections, each a
   bold sub-heading (`.isHeader` trait) plus paragraph(s), copy routed through `home.howToRecord.*`:
   - *What you need to do* — 2 paragraphs.
   - *When to create your record* — intro paragraph, a 3-item bullet list (quota species /
     non-quota species / crossed an ICES boundary), then a 24-hour deadline paragraph.
   - *Special cases: ICES areas* — 2 paragraphs (ICES 4c/7d/7e boundary-crossing rule; the "use the
     mobile app" offline note — see content flag below).
   - *Get help with your record* — phone number + opening hours, call-cost notice, out-of-hours
     automated-line notice.
6. **`ExpandableHelpSection`** (generic `content:` form) — "Catch record statuses"
   (`Home.statusHelp`) (Draft/Unsent / Submitted / Complete-Pending / Amended / Late — see the
   2026-12 amendment below), copy routed through `home.help.*`,
   followed by a plain-text footnote (`home.help.footnote.body`/`home.help.footnote.link`,
   `Home.statusHelp.footnote`) — see the deviation register below for why it is plain text rather
   than a link.
7. **`PrimaryButton`** "Create a new catch record" (`Home.createRecordButton`), inert.

### `ExpandableHelpSection` generalised (direct edit, backward-compatible)

`ExpandableHelpSection` is now generic over its content (`ExpandableHelpSection<Content: View>`),
taking either:
- the original `items: [HelpItem]` heading+paragraph pairs (unchanged behaviour; used by
  `TripFormDemoView`, `TripsOverviewDemoView` and the component demo/#Preview), or
- an arbitrary `@ViewBuilder content:` closure, used by both of Home's disclosure sections: "Help
  with catch recording" (multiple sub-headings, paragraphs and a bullet list — doesn't fit the flat
  heading+paragraph shape) and "Catch record statuses" (a `HelpItemsList` plus the trailing
  footnote, so the footnote renders inside the same disclosure below the four status items).

Both forms share the same disclosure arrow (bold, filled triangle)/title button, expand/collapse state, and left-hand
rule styling. An optional `accessibilityIdentifier:` parameter was added so each disclosure's
button carries a stable identifier (`Home.howToRecord` / `Home.statusHelp`) for UI tests, without
changing the existing `#Preview` or other call sites' behaviour.

### Content flag — "use the mobile app" copy

The supplied design mock's *Special cases: ICES areas* block includes: "If you need to record
catches without an internet connection, use the mobile app." Since this screen **is** the mobile
app, that sentence reads oddly in place — it appears to be copy reused verbatim from the
equivalent GOV.UK web-service page. Per the design authority rule, the copy was shipped **as
designed**; this is flagged here (and in the delivery change summary) for content/product review
rather than silently reworded.

### Table is a direct edit (not backward-compatible)

Per the approved decision, `SubmissionsTable` and `SubmissionRow` were edited **directly**:
`SubmissionRow` gains a **required** `createdBy: String`; `SubmissionsTable` gains a header row and a
Created-by column as first-class parts. All call sites (`SubmissionsTable` `#Preview`,
`TripsOverviewDemoView`, `TripFormDemoView`) were updated to the new signature.

### Records list is data-driven (ADR-0014/0015)

`HomeViewModel` loads via an injected `RecordsProviding` (`.task` on first appearance, and again
whenever the Create-a-catch-record journey stack collapses back to Home, so a resumed/submitted/
deleted draft is reflected without an app relaunch). Local Unsent drafts are always available
offline-first regardless of the stubbed server call's outcome. Three explicit states, never an
indefinite spinner:

| State | Trigger | Presentation |
|---|---|---|
| Loading | First load | `ProgressView` + "Loading your trips…" (`Home.records.loading`), combined into one accessibility element |
| Empty | Load succeeds with zero rows | "You have no trips yet." (`Home.records.empty`) |
| Error | Local/stub load fails | Icon + red text (never colour alone) + a "Try again" retry button (`Home.records.retry`), announced as an error |
| Loaded | Rows available | The table + pagination controls, as before |

`SubmissionRow` also carries `localID: UUID?` (set for a local Unsent row, so Draft-action/resume
can look up the persisted draft; `nil` for a server row) and `sortDate: Date` (ordering only —
newest first). Both are excluded from `SubmissionRow`'s existing content-based `Equatable`/
`Hashable`, so no previously-shipped row-equality expectation changed.

**No placeholder data is shown to real users.** `StubServerRecordsProvider.serverRecords()`
returns `[]` — there is no real backend yet, and the previous 3 fixed "ACHILLES" fixture rows
(20 Nov 2020 / Submitted, Amended, Late / "J.Smith") were removed so Home never mixes fake example
rows with genuine local drafts. A fresh install with no drafts now shows the Empty state by
default. The `-uiTestHomePaged` launch argument (`UITestRootView.seedPagedRows`) still injects an
explicit, separate `StubRecordsProvider` with synthetic rows — that is test-only scaffolding for
exercising pagination, not the default records source.

## States

| State | Trigger | Presentation |
|---|---|---|
| Default (no records yet) | Initial, no local drafts | Warning box, intro copy, Empty state ("You have no trips yet."), collapsed help, button |
| Default (with records) | Local drafts and/or server records exist | Warning box, intro copy, trips table, pagination, collapsed help, button |
| Help expanded | Tap disclosure | Status definitions revealed |
| Accessibility text sizes | Dynamic Type ≥ AX1 | Table wrapped in a horizontal `ScrollView` (reflow — see below) |

## Colours (mapped to `AppColors`)

| Element | Token |
|---|---|
| Header background | `govBlue` |
| Page title | `textPrimary` (black, bold — rendered via `TitleText`) |
| Warning box border + "Important" banner background | `govBlue` |
| Warning "Important" banner text | whiteed via `TitleText`) |
| Warning box border + "Important" banner background | `govBlue` |
| Warning "Important" banner text | white |
| Table header background | `surfaceMuted` |
| Table divider / border | `divider` |
| Date-cell link / pagination links | `linkText` (= `govBlue`) |
| Status tag backgrounds / text | `status*Background` / `status*Text` pairs |
| Primary button | `govGreen` (white text) |
| Body text | `textPrimary` |
| Showing-range / muted text | `textSecondary` |
| Screen background | `background` |

## Typography (`AppTypography`)

- Page title: `pageTitle` (bold, black, via `TitleText`)
- Warning "Important" banner
- Page title: `pageTitle` (bold, black, via `TitleText`)
- Warning "Important" banner
- Page caption title: `pageCaption`
- Warning tag / table headers: `bodySmall` (bold)
- Body & intro paragraphs: `body`
- Table cells / status tags / pagination: `bodySmall`
- Button: `button`

## Spacing (`AppSpacing`)

`large` between major blocks, `medium`/`small` within blocks, matching `ViewTemplate` padding.

## Accessibility annotations

- **Dynamic Type** to ≥200% — content scrolls (via `ViewTemplate`). See reflow strategy below.
- **VoiceOver** — warning box combined into "Important, &lt;message&gt;"; column headers marked
  `.isHeader`; date links labelled "View submission for &lt;date&gt;"; pagination container labelled
  "Pagination", controls labelled "Previous page"/"Next page"/"Page N", current page carries
  `.isSelected`; decorative disclosure arrows `.accessibilityHidden(true)`.
- **Targets** ≥44×44pt — pagination controls and date links use a 44pt minimum frame.
- **Colour never the sole signal** — status is always conveyed by the status **text** (not colour
  alone).
- **Language of parts** (WCAG 3.1.2) — copy routed through `LocalizedText` / `languageStore.localized`
  so Welsh is pronounced under the Welsh locale.
- **Reduce Motion** respected — no non-essential animation added.

### Reflow strategy (chosen)

At **accessibility** Dynamic Type sizes (`dynamicTypeSize.isAccessibilitySize`) the 4-column table
would clip, so it is wrapped in a **horizontal `ScrollView`** with a sensible minimum width
(560pt), keeping the date link + status visible while the user scrolls across columns. At normal
sizes the table fills the available width as usual. This favours preserving all four columns over
dropping data.

### Contrast notes

- `govBlue` warning border/tag and `linkText` links on white background exceed AA for their sizes.
- `govGreen` white-on-green button exceeds 4.5:1.
- Status-tag foreground/background pairs (`status*Text` on `status*Background`) reuse the existing,
  previously-shipped tokens and were **not** modified. Computed WCAG 2.2 contrast ratios (sRGB
  relative luminance), all **PASS** AA for normal text (≥4.5:1):

  | Status tag | Text token | Background token | Ratio | Result |
  |---|---|---|---|---|
  | Submitted | `statusSubmittedText` | `statusSubmittedBackground` | 7.48:1 | PASS |
  | Amended | `statusAmendedText` | `statusAmendedBackground` | 8.44:1 | PASS |
  | Unsent | `statusUnsentText` | `statusUnsentBackground` | 8.41:1 | PASS |
  | Late | `statusLateText` | `statusLateBackground` | 8.59:1 | PASS |

  No token was required to change and none is knowingly broken. Any pair found below AA in a future
  audit should be flagged rather than silently shipped — none flagged in this delivery.

## Copy table (en / cy)

| Key | English | Welsh |
|---|---|---|
| `home.title` | Your trips | Eich teithiau _(needs_review)_ |
| `home.warning.tag` | Important | Pwysig |
| `home.warning.message` | The Catch Records service will be available from 1 October 2026. | Bydd y gwasanaeth Cofnodion Dalfa ar gael o 1 Hydref 2026. _(needs_review)_ |
| `home.intro.webOnly` | To edit trips or manage your account settings, use the web service. | I olygu teithiau neu reoli gosodiadau eich cyfrif, defnyddiwch y gwasanaeth gwe. _(needs_review — resync; previous Welsh translated a superseded English string)_ |
| `home.table.header.endDate` | Trip end date | Dyddiad gorffen y daith _(needs_review)_ |
| `home.table.header.vessel` | Vessel | Llong _(needs_review)_ |
| `home.table.header.status` | Status | Statws _(needs_review)_ |
| `home.table.header.createdBy` | Created by | Crëwyd gan _(needs_review)_ |
| `home.pagination.previous` | Previous | Blaenorol _(needs_review)_ |
| `home.pagination.next` | Next | Nesaf _(needs_review)_ |
| `home.pagination.showing` | Showing %1$@ to %2$@ of %3$@ | Yn dangos %1$@ i %2$@ o %3$@ _(needs_review)_ |
| `home.pagination.page` | Page %@ | Tudalen %@ _(needs_review)_ |
| `home.pagination.a11y.container` | Pagination | Tudalennu _(needs_review)_ |
| `home.pagination.a11y.previous` | Previous page | Tudalen flaenorol _(needs_review)_ |
| `home.pagination.a11y.next` | Next page | Tudalen nesaf _(needs_review)_ |
| `home.table.viewSubmission` | View submission for %@ | Gweld y cyflwyniad ar gyfer %@ _(needs_review)_ |
| `home.help.title` | Catch record statuses | Statysau cofnodion dalfa _(needs_review)_ |
| `home.help.unsent.heading` | Unsent: | Heb ei anfon: _(needs_review)_ |
| `home.help.unsent.description` | Saved on your device and not yet submitted. | Wedi'i gadw ar eich dyfais ac heb ei gyflwyno eto. _(needs_review)_ |
| `home.help.submitted.heading` | Submitted: | Cyflwynwyd: _(needs_review)_ |
| `home.help.submitted.description` | Received by the MMO. | Derbyniwyd gan yr MMO. _(needs_review)_ |
| `home.help.amended.heading` | Amended: | Diwygiwyd: _(needs_review)_ |
| `home.help.amended.description` | This record was changed after it was submitted. | Newidiwyd y cofnod hwn ar ôl iddo gael ei gyflwyno. _(needs_review)_ |
| `home.help.late.heading` | Late: | Hwyr: _(needs_review)_ |
| `home.help.late.description` | This record was received by the MMO after the required deadline. | Derbyniwyd y cofnod hwn gan y Sefydliad Rheoli Morol ar ôl y dyddiad cau gofynnol. _(needs_review)_ |
| `home.help.footnote.link` | Check the How to record a catch tab | Gwiriwch y tab Sut i gofnodi dalfa _(needs_review)_ |
| `home.help.footnote.body` | %@ to make sure you are recording your catches at the correct time. | %@ i wneud yn siŵr eich bod yn cofnodi eich dalfeydd ar yr adeg gywir. _(needs_review)_ |
| `home.createRecord.button` | Create a new catch record | Creu cofnod dalfa newydd _(needs_review)_ |
| `home.howToRecord.title` | Help with catch recording | Help gyda chofnodi dalfa _(needs_review)_ |
| `home.howToRecord.whatYouNeedToDo.heading` | What you need to do | Beth sydd angen i chi ei wneud _(needs_review)_ |
| `home.howToRecord.whatYouNeedToDo.body1` | You must record all catches unless an exemption applies. | Rhaid i chi gofnodi pob dalfa oni bai bod eithriad yn berthnasol. _(needs_review)_ |
| `home.howToRecord.whatYouNeedToDo.body2` | We'll ask whether you caught any species subject to catch limits (quota). | Byddwn yn gofyn a wnaethoch ddal unrhyw rywogaethau sy'n ddarostyngedig i derfynau dalfa (cwota). _(needs_review)_ |
| `home.howToRecord.whenToCreate.heading` | When to create your record | Pryd i greu eich cofnod _(needs_review)_ |
| `home.howToRecord.whenToCreate.intro` | Create your catch record before moving your catch off the vessel if you: | Crëwch eich cofnod dalfa cyn symud eich dalfa oddi ar y llong os ydych chi: _(needs_review)_ |
| `home.howToRecord.whenToCreate.bullet.quota` | caught any species subject to catch limits (quota) | wedi dal unrhyw rywogaethau sy'n ddarostyngedig i derfynau dalfa (cwota) _(needs_review)_ |
| `home.howToRecord.whenToCreate.bullet.nonQuota` | caught only non-quota species | wedi dal rhywogaethau di-gwota yn unig _(needs_review)_ |
| `home.howToRecord.whenToCreate.bullet.icesBoundary` | crossed an ICES area boundary while fishing | wedi croesi ffin ardal ICES wrth bysgota _(needs_review)_ |
| `home.howToRecord.whenToCreate.deadline` | You need to create your catch record within 24 hours of landing your catch. | Mae angen i chi greu eich cofnod dalfa o fewn 24 awr i lanio eich dalfa. _(needs_review)_ |
| `home.howToRecord.icesAreas.heading` | Special cases: ICES areas | Achosion arbennig: ardaloedd ICES _(needs_review)_ |
| `home.howToRecord.icesAreas.body1` | If you fish in or cross ICES areas 4c, 7d or 7e, you must create a separate catch record each time you cross a boundary. | Os ydych chi'n pysgota yn ardaloedd ICES 4c, 7d neu 7e neu'n eu croesi, rhaid i chi greu cofnod dalfa ar wahân bob tro y byddwch yn croesi ffin. _(needs_review)_ |
| `home.howToRecord.icesAreas.body2` | If you need to record catches without an internet connection, use the mobile app. | Os oes angen i chi gofnodi dalfeydd heb gysylltiad rhyngrwyd, defnyddiwch yr ap symudol. _(needs_review)_ — **content flag**: reads oddly on a screen that *is* the mobile app; see note above. |
| `home.howToRecord.getHelp.heading` | Get help with your record | Cael help gyda'ch cofnod _(needs_review)_ |
| `home.howToRecord.getHelp.phone` | Call 0300 020 3788, Monday to Friday, 8am to 6pm. | Ffoniwch 0300 020 3788, dydd Llun i ddydd Gwener, 8am i 6pm. _(needs_review)_ |
| `home.howToRecord.getHelp.callCost` | Calls to 03 numbers cost the same as calls to 01 or 02 numbers. | Mae galwadau i rifau 03 yn costio'r un fath â galwadau i rifau 01 neu 02. _(needs_review)_ |
| `home.howToRecord.getHelp.outOfHours` | Outside these hours, leave a catch record on our automated line. | Y tu allan i'r oriau hyn, gadewch gofnod dalfa ar ein llinell awtomataidd. _(needs_review)_ |

Welsh strings needing confirmation by a Welsh speaker are tracked via the String Catalog
`state: needs_review` plus a translator `comment` — never via a user-visible `[CY-TODO]` prefix.

## Accessibility identifier notes

| Identifier | Element |
|---|---|
| `Home.warningBox` | Warning box (combined element) |
| `Home.pagination.previous` | Previous control (hidden on first/only page) |
| `Home.pagination.next` | Next control (hidden on last/only page) |
| `Home.pagination.page.<n>` | Page number control |
| `Home.pagination.showing` | Showing-range text |
| `Home.createRecordButton` | Primary "Create a new catch record" button |
| `Home.table.row.<n>.date` | Table date-cell link for row `n` |
| `Home.howToRecord` | "Help with catch recording" disclosure button |
| `Home.statusHelp` | "Catch record statuses" disclosure button |
| `Home.statusHelp.footnote` | Status-help footnote text (plain text, not a link — see deviation register) |

Table date-cell links are addressed in tests via their stable accessibility **identifier**
(`Home.table.row.<n>.date`); the user-facing accessibility **label** ("View submission for &lt;date&gt;")
is localised via `home.table.viewSubmission` so it is pronounced correctly under the Welsh locale.

## Deviation register

Recorded per the design authority rule in `copilot-instructions.md` — the design is the visual/
content authority, but every deviation is logged here for governance
(`delivery.architecture@defra.gov.uk`) rather than silently reconciled.

1. **Status-help footnote rendered as plain text, not a link.** The design's "Catch record
   statuses" section links the footnote text ("Check the How to record a catch tab") to somewhere
   in the app. The destination is unresolved (see item 2), so the footnote is shipped as plain
   `ParagraphText` rather than a tappable link — a link styled control that does nothing on tap
   would announce itself as a link to VoiceOver and fail WCAG 2.2 AA. This is a deliberate,
   approved placeholder pending product/design clarifying the destination.
2. **"How to record a catch tab" does not exist, and contradicts the section's own rename.** The
   design's footnote link text refers to a "How to record a catch tab" — but the app's tab bar is
   Home / Notifications / Settings; there is no such tab. Separately, this same design simultaneously
   renames Home's own "How to record a catch" disclosure section to **"Help with catch recording"**
   (`home.howToRecord.title`). So the footnote points at the *old* name of a section that isn't a
   tab anyway — a content contradiction that should be raised with the designer rather than
   guessed at.
3. **Welsh copy is an unreviewed draft.** All Welsh values added or changed in this pass (titles,
   phone hours, the Late description, the resynced `home.intro.webOnly`, and the two new footnote
   keys) are marked `needs_review` in the String Catalog pending sign-off by a Welsh language
   reviewer — never shipped as `translated` without that review.

## Hosting note

The default app root stays `SignInView`. A `-uiTestHome` launch argument in
`App/record_catchApp.swift` shows `HomeView` instead (injecting `AppLanguageStore` + locale exactly
as the current root does) for lightweight UI-test hosting. `ContentView` / the SwiftData template is
untouched.

## Amendment (2026-12) — real server records, Complete/Pending now explained

Two functional changes, not a visual/Figma change (no deviation-register entry needed):

1. **Server records are now real, not stubbed.** Section 3 above ("Server records... are sourced
   from a stub") is superseded: `RemoteServerRecordsProvider` now fetches the signed-in user's own
   backend-held records via `CatchRecordServicing.listCatchRecords` (ADR-0015 amendment). A record
   held only on the backend (e.g. from another device, or surviving a reinstall) now appears
   correctly as Submitted/Amended, de-duplicated against any local copy by server id.
2. **"Catch record statuses" now explains five statuses, not four.** The help section previously
   omitted **Complete/Pending** (`home.help.completePending.*`) even though it is a live, real
   status shown in the table (ADR-0028) — a content gap against the user story's own goal of
   "clearly understand the current state of each catch record". It is now listed between Submitted
   and Amended, matching the order the statuses occur in a record's lifecycle.
