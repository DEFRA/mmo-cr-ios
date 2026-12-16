//
//  ValidationStringCatalogIntegrityTests.swift
//  record-catchTests
//
//  Guards against a missed or malformed translation for the validation-copy work: every key
//  introduced or re-worded for the catch-record validation messages must resolve to a real
//  value in both English and Welsh, not fall back to the raw key. `LocalizedBundle.string(_:)`
//  returns the key itself when a translation is missing (see `LocalizedBundle.swift`), so
//  asserting the resolved value != the key is a reliable, cheap completeness check that doesn't
//  need to parse the source `.xcstrings` file directly.
//
//  This does not assert translation *quality* (that's a human review concern, tracked via the
//  `needs_review` state in the catalog) — only that a value exists for both locales.

import XCTest
@testable import record_catch

@MainActor
final class ValidationStringCatalogIntegrityTests: XCTestCase {

    /// Every key added or re-worded as part of the catch-record validation-copy change.
    private static let keysUnderTest: [String] = [
        // Copy-only screens (Task 4A–4F)
        "catchRecord.draftAction.validation.none",
        "catchRecord.addGear.validation.none",
        "catchRecord.selectGear.validation.none",
        "catchRecord.catchLocation.validation.none",
        "catchRecord.landingStorage.validation.none",
        "catchRecord.addPort.validation.none",

        // Trip date (Task 5–6). Per-field "missing"/"not a real date"/"future"/"before
        // departure" validation keys were removed as part of ADR-0017 (native `DatePicker`
        // replacing the day/month/year `DateEntryField`): `TripDateViewModel.selectableRange`
        // clamps out every invalid value, so those states can no longer occur and their copy
        // keys were retired along with `TripDateValidation`. The screen's hint paragraph was
        // later removed too (duplicated the H1 heading above it), so no keys remain to test here.

        // Species (Task 7a)
        "catchRecord.species.add.validation.enter",
        "catchRecord.species.add.validation.select",
        "catchRecord.species.trip.validation.enter",
        "catchRecord.species.trip.validation.select",
        "catchRecord.species.record.validation.none",

        // Weights (Task 7b–7d)
        "catchRecord.species.weight.validation.enter",
        "catchRecord.species.weight.validation.decimalPlace",
        "catchRecord.species.weight.validation.wholeNumber",
        "catchRecord.species.weight.validation.greaterThanZero",
        "catchRecord.landingStorageSpecies.weight.validation.enter",

        // Weight-validation defect fix: maximum catch weight (Scenario 10) and discarded vs
        // retained comparison (AC7/TC-12)
        "catchRecord.species.weight.validation.max",
        "catchRecord.species.weight.validation.discardedExceedsRetained",

        // Error summary (Task 9)
        "catchRecord.errorSummary.title",

        // Type-ahead search fields: blank vs typed-but-unselected (GOV.UK "Be specific")
        "catchRecord.addPort.validation.enter",
        "catchRecord.addPort.return.validation.enter",
        "catchRecord.addGear.validation.enter",
        "catchRecord.manualEntry.validation.enter",
        "catchRecord.manualEntry.validation.select",

        // Phase 1 business-rule remediation (BR-CAT-006/AC02, BR-SUB-008/AC10/AC11)
        "catchRecord.tripDate.adjustedForAgeLimit.tag",
        "catchRecord.tripDate.adjustedForAgeLimit.message",
        "catchRecord.submissionSaved.heading",
        "catchRecord.submissionSaved.referenceLabel",
        "catchRecord.submissionSaved.sendHeading",
        "catchRecord.submissionSaved.body",
        "catchRecord.submissionSaved.checkRecordsLink",
        "catchRecord.submissionSaved.checkRecordsBody",
        "catchRecord.submissionSaved.warning",
        "catchRecord.submissionSaved.viewRecords",

        // Remove gear (adapted for mobile from a supplied web design — see
        // docs/design-specs/create-catch-record.md)
        "catchRecord.gear.remove.validation.none",
        "catchRecord.gear.remove.confirm.title",
        "catchRecord.gear.remove.confirm.confirm",
        "catchRecord.gear.remove.confirm.cancel",
        "catchRecord.gear.remove.confirm.message",
        "catchRecord.gear.remove.removeFailed",
        "catchRecord.removeGear.heading",
        "catchRecord.removeGear.hint",
        "catchRecord.removeGear.continue",
        "catchRecord.selectGear.removeGear",
        "catchRecord.gear.measurementSubtitle.meshSize"
    ]

    func test_everyValidationKey_resolvesInEnglish() {
        let sut = AppLanguageStore(defaults: makeDefaults())
        for key in Self.keysUnderTest {
            let value = sut.localized(key)
            XCTAssertNotEqual(value, key, "Missing English translation for key '\(key)'")
        }
    }

    func test_everyValidationKey_resolvesInWelsh() {
        let sut = AppLanguageStore(defaults: makeDefaults())
        sut.toggle() // Welsh
        for key in Self.keysUnderTest {
            let value = sut.localized(key)
            XCTAssertNotEqual(value, key, "Missing Welsh translation for key '\(key)'")
        }
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }
}
