//
//  CatchRecordPayloadMapperTests.swift
//  record-catchTests
//
//  Covers `CatchRecordPayloadMapper.map(payload:vessel:statisticalAreas:gearReferences:
//  speciesReferences:)` — the happy path and every typed `CatchRecordMappingError` case
//  (ADR-0025/ADR-0028, including its 2026-12 addenda "real statistical-area reference resolution",
//  "Gear reference id fix, take two" and "Species reference id fix"). Core business logic requires
//  >=95% coverage (testing.instructions.md).
//

import XCTest
@testable import record_catch

final class CatchRecordPayloadMapperTests: XCTestCase {

    private let achilles = VesselOption(
        id: "A12345", name: "ACHILLES", registrationNumber: "A12345"
    )

    /// The resolved statistical-area lookup every test passes to `map(payload:vessel:
    /// statisticalAreas:gearReferences:speciesReferences:)` — mirrors
    /// `StubStatisticalAreaReferenceResolver`'s own default fixture so the code used throughout
    /// `makeCompletePayload()` ("27.7.e") always resolves.
    private let statisticalAreas: [String: ResolvedStatisticalArea] = [
        "27.7.e": ResolvedStatisticalArea(id: "25719", code: "27.7.e", name: "VII e")
    ]

    /// The resolved gear-reference lookup every test passes to `map(payload:vessel:
    /// statisticalAreas:gearReferences:speciesReferences:)` — mirrors
    /// `StubGearReferenceResolver`'s own default fixture, keyed by the FAO gear **code**
    /// (`GearOption.id`) used throughout `makeCompletePayload()` ("seine-nets"), so
    /// `gear.referenceId` is never trusted — the real id always comes from this freshly-resolved
    /// lookup (ADR-0028 addendum "Gear reference id fix, take two").
    private let gearReferences: [String: String] = ["seine-nets": "gear-ref-seine-nets"]

    /// The resolved species-reference lookup every test passes to `map(payload:vessel:
    /// statisticalAreas:gearReferences:speciesReferences:)` — keyed by the species' display
    /// **name** (`SpeciesOption.name`) used throughout `makeCompletePayload()`
    /// ("Atlantic cod (COD)"), so `species.id` is never trusted directly — the real id always
    /// comes from this freshly-resolved lookup (ADR-0028 addendum "Species reference id fix", the
    /// species equivalent of "Gear reference id fix, take two").
    private let speciesReferences: [String: String] = ["Atlantic cod (COD)": "species-ref-atlantic-cod"]

    private func makeCompletePayload() -> CatchRecordDraftPayload {
        CatchRecordDraftPayload(
            vessel: "ACHILLES",
            catchRecordReference: "A12345-11112026-100000",
            departureDate: Date(timeIntervalSince1970: 1_700_000_000),
            returnDate: Date(timeIntervalSince1970: 1_700_086_400),
            departurePort: PortOption(id: "p-ply", name: "Plymouth", coordinate: nil, code: "GBPLY", countryCode: "GBR", isActive: true),
            returnPort: PortOption(id: "p-new", name: "Newlyn", coordinate: nil, code: "GBNEW", countryCode: "GBR", isActive: true),
            gearCatches: [
                GearCatch(
                    gear: GearOption(
                        id: "seine-nets",
                        name: "Seine nets",
                        requiredMeasurements: [GearMeasurement(id: "meshSize", labelKey: "k", value: 80, apiCode: "MESH_SIZE")],
                        apiMetadata: .init(referenceId: "gear-ref-seine-nets")
                    ),
                    statisticalArea: "27.7.e",
                    speciesCaught: [SpeciesOption(id: "cod", name: "Atlantic cod (COD)", weights: .init(aboveMinimumKg: "250"))]
                )
            ],
            speciesNotLanded: [SpeciesOption(id: "cod", name: "Atlantic cod (COD)", weights: .init(aboveMinimumKg: "5"))]
        )
    }

    private func map(
        payload: CatchRecordDraftPayload,
        vessel: VesselOption?,
        statisticalAreas: [String: ResolvedStatisticalArea]? = nil,
        gearReferences: [String: String]? = nil,
        speciesReferences: [String: String]? = nil
    ) throws -> CompleteReplacementPayload {
        try CatchRecordPayloadMapper.map(
            payload: payload,
            vessel: vessel,
            statisticalAreas: statisticalAreas ?? self.statisticalAreas,
            gearReferences: gearReferences ?? self.gearReferences,
            speciesReferences: speciesReferences ?? self.speciesReferences
        )
    }

    // MARK: Happy path

    func test_map_withEveryFieldCaptured_producesTheExpectedReplacementPayload() throws {
        let replacement = try map(payload: makeCompletePayload(), vessel: achilles)

        XCTAssertEqual(replacement.vessel.id, "A12345")
        XCTAssertEqual(replacement.vessel.nameSnapshot, "ACHILLES")
        XCTAssertEqual(replacement.vessel.rssSnapshot, "A12345")
        XCTAssertEqual(replacement.trip.dateStarted, "2023-11-14")
        XCTAssertEqual(replacement.trip.dateEnded, "2023-11-15")
        XCTAssertEqual(replacement.trip.departurePort?.nameSnapshot, "Plymouth")
        XCTAssertEqual(replacement.trip.returnPort?.nameSnapshot, "Newlyn")
        XCTAssertEqual(replacement.trip.startedAndFinishedToday, false)
        XCTAssertEqual(replacement.gears.count, 1)
        // The reference-data API's own real gear id, resolved fresh from `gearReferences` — never
        // the FAO code, and never trusted from `gear.referenceId` directly (ADR-0028 addendum
        // "Gear reference id fix, take two").
        XCTAssertEqual(replacement.gears[0].gear.id, "gear-ref-seine-nets")
        XCTAssertEqual(replacement.gears[0].gear.codeSnapshot, "seine-nets")
        // The real Reference Data Service identifier (the ArcGIS `OBJECTID`), never the ICES code —
        // see ADR-0028 addendum "real statistical-area reference resolution".
        XCTAssertEqual(replacement.gears[0].statisticalArea?.id, "25719")
        XCTAssertEqual(replacement.gears[0].statisticalArea?.codeSnapshot, "27.7.e")
        XCTAssertEqual(replacement.gears[0].statisticalArea?.nameSnapshot, "VII e")
        // The real Reference Data Service identifier, resolved fresh from `speciesReferences` —
        // never the possibly-stale/fabricated `species.id` directly (ADR-0028 addendum "Species
        // reference id fix").
        XCTAssertEqual(replacement.gears[0].speciesCaught.first?.id, "species-ref-atlantic-cod")
        XCTAssertEqual(replacement.gears[0].speciesCaught.first?.weightAboveMinimumKg, 250)
        // `characteristicId` must be the Reference Data Service's own real id (`measurement.id`),
        // never the short display code (`measurement.apiCode`) — see `CatchRecordPayloadMapper`'s
        // doc comment, "Gear characteristic id fix".
        XCTAssertEqual(replacement.gears[0].characteristics.first?.characteristicId, "meshSize")
        XCTAssertEqual(replacement.gears[0].characteristics.first?.nameSnapshot, "MESH_SIZE")
        XCTAssertEqual(replacement.speciesNotLanded.first?.id, "species-ref-atlantic-cod")
        XCTAssertEqual(replacement.speciesNotLanded.first?.weightAboveMinimumKg, 5)
    }

    /// Regression test for a real `422 SECTION_VALIDATION_FAILED` ("unknown/forged associationId")
    /// confirmed against a live run (docs/dev-handoff — "Gear association id fix"): this coordinator
    /// only ever replaces a just-created, still-empty draft, so there is never a previously-confirmed
    /// server associationId to retain. `associationId` must be `nil` (and therefore omitted from the
    /// wire payload entirely — see `GearAssociationDTO`'s `encode(to:)`), never `gear.id` (the gear's
    /// own FAO code), which can never match a real server-issued association id.
    func test_map_neverSendsAFabricatedAssociationId() throws {
        let replacement = try map(payload: makeCompletePayload(), vessel: achilles)

        XCTAssertNil(replacement.gears[0].associationId)

        let encoded = try JSONEncoder().encode(replacement)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let gears = try XCTUnwrap(json["gears"] as? [[String: Any]])
        XCTAssertNil(gears.first?["associationId"], "associationId must be omitted from the JSON body, not sent as null or the FAO code")
    }

    func test_map_whenDepartureAndReturnAreTheSameDay_setsStartedAndFinishedToday() throws {
        var payload = makeCompletePayload()
        payload.returnDate = payload.departureDate
        let replacement = try map(payload: payload, vessel: achilles)
        XCTAssertEqual(replacement.trip.startedAndFinishedToday, true)
    }

    /// A gear whose persisted `GearOption.referenceId` is stale/wrong must still resolve
    /// correctly, because `gearReferences` (never `gear.referenceId`) is the only source `map`
    /// trusts (ADR-0028 addendum "Gear reference id fix, take two").
    func test_map_ignoresAStalePersistedReferenceId_andUsesTheFreshlyResolvedOneInstead() throws {
        var payload = makeCompletePayload()
        payload.gearCatches[0].gear = GearOption(
            id: "seine-nets", name: "Seine nets", apiMetadata: .init(referenceId: "stale-wrong-id")
        )
        let replacement = try map(payload: payload, vessel: achilles)
        XCTAssertEqual(replacement.gears[0].gear.id, "gear-ref-seine-nets")
    }

    /// A species whose persisted `SpeciesOption.id` is a stale/fabricated value (e.g. baked in by
    /// `AddSpeciesViewModel.selectedSpecies` before its 2026-12 fix, where `id` was fabricated as a
    /// copy of the display name) must still resolve correctly, because `speciesReferences` (never
    /// `species.id`) is the only source `map` trusts (ADR-0028 addendum "Species reference id
    /// fix").
    func test_map_ignoresAStaleFabricatedSpeciesId_andUsesTheFreshlyResolvedOneInstead() throws {
        var payload = makeCompletePayload()
        payload.gearCatches[0].speciesCaught = [
            SpeciesOption(id: "Atlantic cod (COD)", name: "Atlantic cod (COD)", weights: .init(aboveMinimumKg: "250"))
        ]
        let replacement = try map(payload: payload, vessel: achilles)
        XCTAssertEqual(replacement.gears[0].speciesCaught.first?.id, "species-ref-atlantic-cod")
    }

    // MARK: Every CatchRecordMappingError case — every one is a permanent, non-retryable failure

    func test_map_throwsMissingVessel_whenNoVesselCaptured() {
        var payload = makeCompletePayload()
        payload.vessel = nil
        XCTAssertThrowsError(try map(payload: payload, vessel: achilles)) {
            XCTAssertEqual($0 as? CatchRecordMappingError, .missingVessel)
            XCTAssertEqual(($0 as? CatchRecordMappingError)?.errorCode, "mapping_missing_vessel")
        }
    }

    func test_map_throwsMissingVesselDetails_whenVesselCouldNotBeResolved() {
        let payload = makeCompletePayload()
        XCTAssertThrowsError(try map(payload: payload, vessel: nil)) {
            XCTAssertEqual($0 as? CatchRecordMappingError, .missingVesselDetails)
            XCTAssertEqual(($0 as? CatchRecordMappingError)?.errorCode, "mapping_missing_vessel_details")
        }
    }

    func test_map_throwsMissingVesselDetails_whenVesselHasNoRSSNumber() {
        let payload = makeCompletePayload()
        let vesselWithNoRSSNumber = VesselOption(id: "v-1", name: "ACHILLES")
        XCTAssertThrowsError(try map(payload: payload, vessel: vesselWithNoRSSNumber)) {
            XCTAssertEqual($0 as? CatchRecordMappingError, .missingVesselDetails)
        }
    }

    func test_map_throwsMissingTripDates_whenDepartureDateIsNil() {
        var payload = makeCompletePayload()
        payload.departureDate = nil
        XCTAssertThrowsError(try map(payload: payload, vessel: achilles)) {
            XCTAssertEqual($0 as? CatchRecordMappingError, .missingTripDates)
        }
    }

    func test_map_throwsMissingTripDates_whenReturnDateIsNil() {
        var payload = makeCompletePayload()
        payload.returnDate = nil
        XCTAssertThrowsError(try map(payload: payload, vessel: achilles)) {
            XCTAssertEqual($0 as? CatchRecordMappingError, .missingTripDates)
        }
    }

    func test_map_throwsMissingPorts_whenDeparturePortIsNil() {
        var payload = makeCompletePayload()
        payload.departurePort = nil
        XCTAssertThrowsError(try map(payload: payload, vessel: achilles)) {
            XCTAssertEqual($0 as? CatchRecordMappingError, .missingPorts)
        }
    }

    func test_map_throwsMissingPorts_whenReturnPortIsNil() {
        var payload = makeCompletePayload()
        payload.returnPort = nil
        XCTAssertThrowsError(try map(payload: payload, vessel: achilles)) {
            XCTAssertEqual($0 as? CatchRecordMappingError, .missingPorts)
        }
    }

    func test_map_throwsMissingGear_whenNoGearCatchesRecorded() {
        var payload = makeCompletePayload()
        payload.gearCatches = []
        XCTAssertThrowsError(try map(payload: payload, vessel: achilles)) {
            XCTAssertEqual($0 as? CatchRecordMappingError, .missingGear)
        }
    }

    func test_map_throwsMissingStatisticalArea_whenAGearCatchHasNoStatisticalArea() {
        var payload = makeCompletePayload()
        payload.gearCatches[0].statisticalArea = nil
        XCTAssertThrowsError(try map(payload: payload, vessel: achilles)) {
            XCTAssertEqual($0 as? CatchRecordMappingError, .missingStatisticalArea(gearID: "seine-nets"))
            XCTAssertEqual(($0 as? CatchRecordMappingError)?.errorCode, "mapping_missing_statistical_area")
        }
    }

    /// New case (ADR-0028 addendum "real statistical-area reference resolution"): a code present on
    /// the gear catch but absent from the resolved lookup (e.g. the `map-statistical-areas` dataset
    /// has never synced, or the code is no longer present in it) is a permanent mapping failure —
    /// never a silently synthesised id/name, since the Catch Recording Service's own submission-time
    /// revalidation is guaranteed to reject a fabricated identifier.
    func test_map_throwsUnresolvedStatisticalArea_whenCodeHasNoResolvedMatch() {
        let payload = makeCompletePayload()
        XCTAssertThrowsError(try map(payload: payload, vessel: achilles, statisticalAreas: [:])) {
            XCTAssertEqual($0 as? CatchRecordMappingError, .unresolvedStatisticalArea(gearID: "seine-nets", code: "27.7.e"))
            XCTAssertEqual(($0 as? CatchRecordMappingError)?.errorCode, "mapping_unresolved_statistical_area")
        }
    }

    /// New case (ADR-0028 addendum "Gear reference id fix, take two"): a gear code with no match in
    /// the freshly-resolved `gearReferences` lookup (e.g. the `gears` dataset has never synced, or
    /// the code is no longer present in it) can never be sent as-is — not even when the persisted
    /// `GearOption.referenceId` happens to be populated, since that value is never trusted directly
    /// any more. Sending the FAO code in its place is guaranteed to be rejected by the Catch
    /// Recording Service's own submission-time gear revalidation.
    func test_map_throwsUnresolvedGearReference_whenCodeHasNoResolvedMatch() {
        let payload = makeCompletePayload()
        XCTAssertThrowsError(try map(payload: payload, vessel: achilles, gearReferences: [:])) {
            XCTAssertEqual($0 as? CatchRecordMappingError, .unresolvedGearReference(gearID: "seine-nets"))
            XCTAssertEqual(($0 as? CatchRecordMappingError)?.errorCode, "mapping_unresolved_gear_reference")
        }
    }

    /// New case (ADR-0028 addendum "Species reference id fix"): a species name with no match in the
    /// freshly-resolved `speciesReferences` lookup (e.g. the `species` dataset has never synced, or
    /// the name is no longer present in it) can never be sent as-is — not even when the persisted
    /// `SpeciesOption.id` happens to be populated, since that value is never trusted directly any
    /// more. Sending a stale/fabricated identifier in its place is guaranteed to be rejected by the
    /// Catch Recording Service's own submission-time species revalidation (`resolveSpecies`),
    /// surfacing as a `502 UPSTREAM_INVALID_RESPONSE` if it were ever allowed through.
    func test_map_throwsUnresolvedSpeciesReference_whenGearCaughtSpeciesHasNoResolvedMatch() {
        let payload = makeCompletePayload()
        XCTAssertThrowsError(try map(payload: payload, vessel: achilles, speciesReferences: [:])) {
            XCTAssertEqual($0 as? CatchRecordMappingError, .unresolvedSpeciesReference(speciesName: "Atlantic cod (COD)"))
            XCTAssertEqual(($0 as? CatchRecordMappingError)?.errorCode, "mapping_unresolved_species_reference")
        }
    }

    /// Mirrors the previous test, but for a `speciesNotLanded` entry rather than a gear's
    /// `speciesCaught` — both are mapped through the same `speciesWeightEntry(for:
    /// speciesReferences:)` helper, so both must be covered independently.
    func test_map_throwsUnresolvedSpeciesReference_whenSpeciesNotLandedHasNoResolvedMatch() {
        var payload = makeCompletePayload()
        // Give the gear-caught species a name that *does* resolve, isolating the failure to
        // `speciesNotLanded`.
        payload.gearCatches[0].speciesCaught = []
        XCTAssertThrowsError(
            try map(payload: payload, vessel: achilles, speciesReferences: [:])
        ) {
            XCTAssertEqual($0 as? CatchRecordMappingError, .unresolvedSpeciesReference(speciesName: "Atlantic cod (COD)"))
        }
    }
}
