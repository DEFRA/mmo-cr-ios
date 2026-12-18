import Foundation

/// The screens in the "Create a catch record" journey (Part 1).
///
/// A typed, homogeneous route enum backing `CatchRecordRouter.path` — see ADR-0003 for why this
/// is preferred over `NavigationPath` here (testability, homogeneity, open-endedness).
///
enum CatchRecordRoute: Hashable {
    /// What to do with an existing unsent (draft) record, entered from the Home table.
    case draftAction(SubmissionRow)
    /// Choose the vessel for a new trip.
    case selectVessel
    /// Whether the trip started and finished today; carries the selected vessel name (shown on
    /// later port screens) and the display-only placeholder reference number.
    case tripStartedToday(vessel: String, referenceNumber: String)
    /// Collect a trip date (departure or return) — reached from the "No" answer on
    /// `tripStartedToday`. Carries the selected vessel name, the display-only reference number
    /// and, for the return variant, the parsed departure date (so a future phase can validate
    /// return ≥ departure without redesigning the route; unused for validation in this UI-only
    /// phase).
    case tripDate(phase: TripDatePhase, vessel: String, referenceNumber: String, departureDate: Date?)
    /// Warn that the record is being submitted more than 24 hours after the trip end date, so the
    /// user can double-check the date before continuing (see `SubmissionNudge`). Reached from a
    /// valid trip-return date that is more than 24 hours in the past. Carries the whole number of
    /// days late (for the heading), the vessel and the display-only reference number, all threaded
    /// onward into the port sub-journey when the user continues.
    case submissionNudge(daysLate: Int, vessel: String, referenceNumber: String)
    /// Add a port via type-to-search and save it to the user's favourites (see ADR-0004). Shown
    /// when the user has no favourite ports yet, and reached from a select screen's "Add port"
    /// button. `returnPhase` records which select screen to return to after saving (`nil` =
    /// first-time entry, which proceeds straight to the departure select screen).
    case addPort(vessel: String, referenceNumber: String, returnPhase: SelectPortPhase?)
    /// Pick a port (departure or return) from the user's favourite ports.
    case selectPort(phase: SelectPortPhase, vessel: String, referenceNumber: String)
    /// Choose the gear(s) used, from the user's favourite gears (multi-select checkboxes). Shown
    /// when the user already has favourite gears; "Add another gear" pushes `addGear`.
    case selectGear(vessel: String, referenceNumber: String)
    /// Add a gear via type-to-search. Shown when the user has no favourite gears yet, and reached
    /// from the select screen's "Add another gear" button.
    case addGear(vessel: String, referenceNumber: String)
    /// Remove one or more saved gears from the user's favourites (multi-select checkboxes, then
    /// "Continue" with a confirmation step). Reached from "Remove gear" on `selectGear`, adapted
    /// for mobile from a supplied web design (see `docs/design-specs/create-catch-record.md`).
    /// Removal is on-device only (ADR-0004/ADR-0025) and also drops the gear from this trip's
    /// `CatchRecordDraft.gearCatches` if it was already selected. Routes back to `selectGear`, or
    /// `addGear` if that empties favourites entirely.
    case removeGear(vessel: String, referenceNumber: String)
    /// Enter the measurements for a chosen gear (e.g. mesh size for seine nets), then save it to
    /// favourites and return to the select screen.
    case gearMeasurements(gear: GearOption, vessel: String, referenceNumber: String)
    /// Pick the statistical area where most of the catch was caught using a given gear, from a map.
    /// Carries the gear (for the "using <gear>" heading), the vessel and the display-only reference
    /// number, all threaded onward unchanged. The map's "Other" button pushes
    /// `catchLocationNearestAreas` rather than `catchLocationManualEntry` directly (see below).
    case catchLocation(gear: GearOption, vessel: String, referenceNumber: String)
    /// "Select the statistical sub area…" — a radio-button list of the (up to 9) statistical sub
    /// areas nearest the trip's departure port, plus "Other", reached from `catchLocation`'s
    /// "Other" button overlaid on the map (built from a supplied Figma design — see
    /// `docs/design-specs/create-catch-record.md`). Picking a listed area continues into the same
    /// species sub-journey as tapping the map directly; picking "Other" pushes
    /// `catchLocationManualEntry` to type the code in instead. Carries the same gear/vessel/
    /// reference number, threaded onward unchanged.
    case catchLocationNearestAreas(gear: GearOption, vessel: String, referenceNumber: String)
    /// Manually enter the statistical sub area by typing a code (search dropdown), rather than
    /// picking from the map or the nearest-areas list. Reached from `catchLocationNearestAreas`'s
    /// "Other" option, for when the correct area either isn't listed or the user prefers to type
    /// it. Carries the same gear/vessel/reference number and, on save, continues into the same
    /// species sub-journey as picking on the map.
    case catchLocationManualEntry(gear: GearOption, vessel: String, referenceNumber: String)
    /// Record the species caught and their live weights, from the user's favourite species
    /// (per-species checkboxes with reveal-able weight fields). Shown when the user already has
    /// favourite species; "Add a species" pushes `addSpecies`, "Save and continue" pushes
    /// `landingStorage`. Carries the gear (for the "with <gear>" heading), vessel and reference.
    case recordSpeciesWeights(gear: GearOption, vessel: String, referenceNumber: String)
    /// Add a species via type-to-search and save it to the user's favourites (see ADR-0004). Shown
    /// when the user has no favourite species yet, and reached from "Add a species"/"Add another
    /// species". `returnPhase` records which screen to return to after saving. `context` records
    /// which entry point this is, so `AddSpeciesValidation` shows context-specific copy (see plan
    /// Q3, ADR-0004 mirrors `SelectPortPhase`).
    case addSpecies(
        gear: GearOption, vessel: String, referenceNumber: String,
        returnPhase: SpeciesReturnPhase, context: AddSpeciesContext
    )
    /// Remove one or more of the user's favourite species (multi-select checkboxes, then "Save
    /// and continue" with a confirmation step) — mirrors `removeGear` exactly. Reached from
    /// "Remove species" on `recordSpeciesWeights`, which always shows the link (that screen only
    /// appears once the user has at least one favourite species). When removal empties favourites
    /// entirely, the journey routes to `addSpecies` (`returnPhase: .recordWeights`) rather than
    /// back to the now-empty weights screen; otherwise it routes back to `recordSpeciesWeights`.
    case removeSpecies(gear: GearOption, vessel: String, referenceNumber: String)
    /// Ask whether any catch from this trip will not be landed straight away (e.g. bait or keep
    /// pots). A Yes/No radio question reached after the species weights screen; carries the display-only
    /// reference number shown at the top of the screen.
    case landingStorage(referenceNumber: String)
    /// Ask which species from this trip are *not* being landed straight away, and the weight of
    /// each kept onboard or in keep pots. Reached from the "Yes" answer on `landingStorage`;
    /// carries the display-only reference number shown at the top of the screen.
    case landingStorageSpecies(referenceNumber: String)
    /// Review every answer captured so far before submission. Reached at the end of the
    /// landing-storage sub-journey; carries the display-only reference number shown at the top of
    /// the screen. Also the final submission step itself: beneath the summary, a declaration
    /// notice/bullets explain what submitting confirms, and "Accept and submit trip details" calls
    /// the (stubbed) `CatchRecordSubmissionServicing` and, on success, pushes `submissionSuccess`
    /// (the former standalone "Confirmation" screen was folded into this screen).
    case checkYourAnswers(referenceNumber: String)
    /// The final "Your catch record has been submitted" screen, reached once the (stubbed)
    /// submission API call succeeds. Carries the reference number so it can be shown in the
    /// green confirmation panel, and the submission's `SubmissionReceiptLocator` (ADR-0029) — `nil`
    /// only in the defensive case where the coordinator could not resolve one (see
    /// `CatchRecordSubmissionCoordinator.makeReceiptLocator`) — so `SubmissionSuccessView`'s
    /// "Download PDF" button knows what to download, or hides itself when there is nothing it can
    /// download; "View your catch records" returns to Home (`popToRoot()`).
    case submissionSuccess(referenceNumber: String, receipt: SubmissionReceiptLocator?)
    /// Shown instead of `submissionSuccess` when `checkYourAnswers`'s "Accept and submit trip
    /// details" is confirmed while the device has no connectivity (BR-SUB-008/AC10/AC11): the
    /// record stays saved on-device and is **not** submitted. Carries the reference number so it
    /// can be shown alongside the explanatory message; "View your catch records" returns to Home.
    case submissionSaved(referenceNumber: String)
}

/// Which species screen the Add-species screen should return to after a successful save.
///
/// Mirrors the port `returnPhase` pattern: first-time entry (no favourites yet) returns to the
/// weights screen; "Add another species" from the summary returns to the summary.
enum SpeciesReturnPhase: Hashable {
    /// Return to the "Record species weights" screen (first-time entry).
    case recordWeights
    /// Return to the "Species summary" screen ("Add another species").
    case summary
}
