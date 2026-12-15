import Foundation

/// Errors mapping a locally-held `CatchRecordDraftPayload` into the Catch Recording Service's
/// `CompleteReplacementPayload` wire shape (see ADR-0025/ADR-0028). Every case is a **permanent**
/// failure — nothing here is a transient network condition, so `CatchRecordSubmissionCoordinator`
/// never retries a mapping failure automatically; the record falls back to showing as **Draft**
/// (AC7) and the error is logged for diagnostics (never the record's content — see security
/// instructions).
nonisolated enum CatchRecordMappingError: Error, Equatable, Sendable {
    case missingVessel
    /// The vessel is known, but no RSS (Registry of Shipping and Seamen) number is held for it —
    /// see `VesselOption.rssNumber`. Thrown whenever the selected vessel's registration number is
    /// missing from the downloaded reference data (see ADR-0025/ADR-0028).
    case missingVesselDetails
    case missingTripDates
    case missingPorts
    case missingGear
    case missingStatisticalArea(gearID: String)
    /// The gear's statistical-area **code** is present, but could not be resolved to a real
    /// Reference Data Service identifier (see `StatisticalAreaReferenceResolving`) — e.g. the
    /// `map-statistical-areas` dataset has never synced on this device, or the code is no longer
    /// present in the currently-synced dataset. A permanent mapping failure, like every other case
    /// here: sending a placeholder/synthesised id is guaranteed to be rejected by the Catch
    /// Recording Service's own submission-time reference-data revalidation (confirmed from its
    /// source — see `StatisticalAreaReferenceResolver.swift`), so this never retries blindly.
    case unresolvedStatisticalArea(gearID: String, code: String)
    /// A gear catch references a `GearOption` whose code has no resolved reference-data id — e.g.
    /// a favourite saved from the bundled ADR-0012 catalogue, a favourite persisted with a stale/
    /// wrong `referenceId` from before ADR-0028's "Gear reference id fix, take two", or a code no
    /// longer present in the currently-synced `gears` dataset (see `GearReferenceResolving`).
    /// Confirmed from the Catch Recording Service's own source (`reference-resolvers.js`'s
    /// `resolveGear`) that submission-time revalidation re-fetches a submitted gear by its `id` —
    /// sending anything else (a stale or synthesised id) is guaranteed to fail that re-fetch, so
    /// this is a permanent mapping failure, never retried blindly.
    case unresolvedGearReference(gearID: String)
    /// A species catch (landed or not-landed) references a `SpeciesOption` whose display **name**
    /// has no resolved reference-data id — e.g. a favourite saved before the 2026-12
    /// `AddSpeciesViewModel.selectedSpecies` fix (when its `id` was fabricated from the display
    /// name — see `SpeciesReferenceResolving`), or a name no longer present in the currently-synced
    /// `species` dataset. Confirmed from the Catch Recording Service's own source
    /// (`reference-resolvers.js`'s `resolveSpecies`) that submission-time revalidation re-fetches a
    /// submitted species by its `id` against the Reference Data Service — sending anything else (a
    /// fabricated or otherwise stale id) is guaranteed to fail that re-fetch and surfaces as a `502
    /// UPSTREAM_INVALID_RESPONSE`, so this is a permanent mapping failure, never retried blindly.
    case unresolvedSpeciesReference(speciesName: String)

    /// A machine-readable diagnostic code (never free text) for `CatchRecordDraftStoring.
    /// markSubmissionFailed(localID:permanent:errorCode:)`.
    var errorCode: String {
        switch self {
        case .missingVessel: return "mapping_missing_vessel"
        case .missingVesselDetails: return "mapping_missing_vessel_details"
        case .missingTripDates: return "mapping_missing_trip_dates"
        case .missingPorts: return "mapping_missing_ports"
        case .missingGear: return "mapping_missing_gear"
        case .missingStatisticalArea: return "mapping_missing_statistical_area"
        case .unresolvedStatisticalArea: return "mapping_unresolved_statistical_area"
        case .unresolvedGearReference: return "mapping_unresolved_gear_reference"
        case .unresolvedSpeciesReference: return "mapping_unresolved_species_reference"
        }
    }
}

/// Converts the device's own `CatchRecordDraftPayload` into the Catch Recording Service's
/// `CompleteReplacementPayload` (see ADR-0025 §4 "Complete replacement"), so
/// `CatchRecordSubmissionCoordinator` can submit a locally-completed catch record for real.
///
/// Pure, free-standing `enum` (no stored state) so the mapping is trivially unit-testable in
/// isolation from any networking/persistence concern — mirrors `CatchRecordRouting`/
/// `RecordsMerging`.
///
/// The Catch Recording Service's schema expects a statistical-area *id*, *code* and *name* triple;
/// the device only ever captures a statistical-area **code** (`GearCatch.statisticalArea`). The
/// real `id`/`name` pair is now resolved from the synced `map-statistical-areas` reference dataset
/// (`StatisticalAreaReferenceResolving`, resolved by the caller — see
/// `CatchRecordSubmissionCoordinator`) rather than synthesised, superseding the previous "Known
/// simplification" (ADR-0028 addendum "Real statistical-area reference resolution") — confirmed
/// against the Catch Recording Service's own source that it re-resolves a submitted `id` against
/// this exact dataset at submission time, so a synthesised id is guaranteed to be rejected.
///
/// A gear association's `id` has the same shape of requirement: the Catch Recording Service
/// re-resolves it against the reference-data gear catalogue at submission time too
/// (`resolveGear`), so it must be the reference-data API's own real, re-fetchable id — resolved
/// fresh from the currently-synced `gears` dataset by the caller (`GearReferenceResolving`, see
/// `CatchRecordSubmissionCoordinator`), **never** trusted from whatever `GearOption.referenceId`
/// happens to already be attached to a persisted favourite/`GearCatch` (ADR-0028 addendum "Gear
/// reference id fix, take two" — a stale/wrong snapshot can otherwise never self-correct).
nonisolated enum CatchRecordPayloadMapper {

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(identifier: "Europe/London")
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    /// - Parameter vessel: the resolved vessel for this draft — already looked up (by snapshot or
    ///   by name) by the caller (see `CatchRecordSubmissionCoordinator`), since resolving it is an
    ///   `async` operation this otherwise-pure mapper should not need to perform itself.
    /// - Parameter statisticalAreas: every gear's statistical-area code, already resolved to its
    ///   real Reference Data Service `(id, name)` pair by the caller (see
    ///   `StatisticalAreaReferenceResolving`) — resolving it is itself an `async` reference-data
    ///   lookup this otherwise-pure mapper should not need to perform.
    /// - Parameter gearReferences: every gear's code, already resolved to its real, current
    ///   reference-data id by the caller (see `GearReferenceResolving`) — keyed by `GearOption.id`
    ///   (the FAO code), resolved fresh from the synced catalogue rather than trusted from a
    ///   possibly-stale persisted `GearOption.referenceId`.
    /// - Parameter speciesReferences: every species' display name, already resolved to its real,
    ///   current reference-data id by the caller (see `SpeciesReferenceResolving`) — keyed by
    ///   `SpeciesOption.name`, resolved fresh from the synced catalogue rather than trusted from a
    ///   possibly-stale/fabricated persisted `SpeciesOption.id` (2026-12 fix — see
    ///   `SpeciesReferenceResolver`'s doc comment).
    static func map(
        payload: CatchRecordDraftPayload,
        vessel: VesselOption?,
        statisticalAreas: [String: ResolvedStatisticalArea],
        gearReferences: [String: String],
        speciesReferences: [String: String]
    ) throws -> CompleteReplacementPayload {
        guard payload.vessel != nil else { throw CatchRecordMappingError.missingVessel }
        guard let vessel, let rssNumber = vessel.rssNumber else {
            throw CatchRecordMappingError.missingVesselDetails
        }
        guard let departureDate = payload.departureDate, let returnDate = payload.returnDate else {
            throw CatchRecordMappingError.missingTripDates
        }
        guard let departurePort = payload.departurePort, let returnPort = payload.returnPort else {
            throw CatchRecordMappingError.missingPorts
        }
        guard !payload.gearCatches.isEmpty else { throw CatchRecordMappingError.missingGear }

        let vesselSnapshot = VesselSnapshotDTO(
            id: vessel.id,
            rssSnapshot: rssNumber,
            nameSnapshot: vessel.name,
            externalMarkSnapshot: vessel.externalMark ?? rssNumber,
            lengthOverallMetresSnapshot: vessel.lengthOverallMetres
        )

        let trip = TripDTO(
            startedAndFinishedToday: Calendar.current.isDate(departureDate, inSameDayAs: returnDate),
            dateStarted: dateFormatter.string(from: departureDate),
            dateEnded: dateFormatter.string(from: returnDate),
            departurePort: portDTO(for: departurePort),
            returnPort: portDTO(for: returnPort)
        )

        let gears = try payload.gearCatches.map {
            try gearAssociation(
                for: $0,
                statisticalAreas: statisticalAreas,
                gearReferences: gearReferences,
                speciesReferences: speciesReferences
            )
        }

        return CompleteReplacementPayload(
            vessel: vesselSnapshot,
            trip: trip,
            pairFishing: PairFishingDTO(enabled: false),
            gears: gears,
            speciesNotLanded: try payload.speciesNotLanded.map {
                try speciesWeightEntry(for: $0, speciesReferences: speciesReferences)
            }
        )
    }

    private static func portDTO(for port: PortOption) -> CatchRecordPortDTO {
        CatchRecordPortDTO(id: port.id, codeSnapshot: port.code ?? port.id, nameSnapshot: port.name)
    }

    private static func gearAssociation(
        for gearCatch: GearCatch,
        statisticalAreas: [String: ResolvedStatisticalArea],
        gearReferences: [String: String],
        speciesReferences: [String: String]
    ) throws -> GearAssociationDTO {
        guard let code = gearCatch.statisticalArea else {
            throw CatchRecordMappingError.missingStatisticalArea(gearID: gearCatch.gear.id)
        }
        guard let resolved = statisticalAreas[code] else {
            throw CatchRecordMappingError.unresolvedStatisticalArea(gearID: gearCatch.gear.id, code: code)
        }
        let gear = gearCatch.gear
        // `gear.id` is the stable FAO gear **code** (e.g. `"TBB"`), not the reference-data API's
        // own real id — see `GearOption`'s doc comment. The Catch Recording Service's submission-
        // time revalidation (`reference-resolvers.js`'s `resolveGear`) re-fetches a submitted gear
        // by `GearAssociationDTO.gear.id`, so only the freshly-resolved id (`gearReferences[code]`)
        // can be sent there — never `gear.referenceId`, which may be stale (ADR-0028 addendum
        // "Gear reference id fix, take two"); the FAO code belongs in `codeSnapshot` instead (the
        // server overwrites `codeSnapshot`/`nameSnapshot` from its own resolved record either way —
        // see `mapGearSnapshot` — so only `id` is actually validated).
        guard let gearReferenceId = gearReferences[gear.id] else {
            throw CatchRecordMappingError.unresolvedGearReference(gearID: gear.id)
        }
        let characteristics = (gear.requiredMeasurements + gear.variableMeasurements).compactMap { measurement -> CharacteristicDTO? in
            guard let value = measurement.value else { return nil }
            // `characteristicId` must be `measurement.id` — the Reference Data Service's own real
            // characteristic id (a GUID, e.g. `"16a48c8b-00b8-53a5-9614-4662a69be659"`), never
            // `measurement.apiCode` (its short display code, e.g. `"NR"`). Confirmed against the
            // Catch Recording Service's own source (`reference-resolvers.js`'s
            // `resolveGearCharacteristic`): it looks up the already-resolved gear's own
            // characteristics by exact `characteristicId` match and rejects anything else as
            // `INVALID_REFERENCE` ("The selected characteristic does not belong to this gear") —
            // confirmed against a live run (`docs/dev-handoff/
            // 2026-12-species-reference-id-fabrication-502.md`, "Gear characteristic id fix").
            // `nameSnapshot`/`unitSnapshot` are always overwritten server-side from its own resolved
            // record (`mapGearCharacteristicSnapshot`) — their client-supplied values are never
            // validated or persisted, so `apiCode` is safe to send there for local readability only.
            return CharacteristicDTO(
                characteristicId: measurement.id,
                nameSnapshot: measurement.apiCode ?? measurement.id,
                value: .number(Double(value))
            )
        }
        return GearAssociationDTO(
            // Always `nil` (omitted from the wire payload — see `GearAssociationDTO`'s doc comment):
            // this coordinator only ever replaces a just-created, still-empty draft, so there is never
            // a previously-confirmed server associationId to retain. Previously this sent `gear.id`
            // (the gear's own FAO code), which can never match a real server-issued association id —
            // every real save was rejected with `422 SECTION_VALIDATION_FAILED` ("unknown/forged
            // associationId" — confirmed against a live run).
            associationId: nil,
            gear: GearSnapshotDTO(id: gearReferenceId, codeSnapshot: gear.id, nameSnapshot: gear.name),
            characteristics: characteristics,
            statisticalArea: StatisticalAreaDTO(id: resolved.id, codeSnapshot: resolved.code, nameSnapshot: resolved.name),
            speciesCaught: try gearCatch.speciesCaught.map {
                try speciesWeightEntry(for: $0, speciesReferences: speciesReferences)
            }
        )
    }

    /// - Parameter speciesReferences: every species' display name, already resolved to its real,
    ///   current reference-data id (see `SpeciesReferenceResolving`) — **never** trusted from
    ///   `species.id` directly, which may be a stale/fabricated value baked into a persisted
    ///   favourite from before the 2026-12 `AddSpeciesViewModel.selectedSpecies` fix (ADR-0028
    ///   addendum "Species reference id fix" — the species equivalent of "Gear reference id fix,
    ///   take two"). The Catch Recording Service's submission-time revalidation re-fetches a
    ///   submitted species by `id` against the Reference Data Service, so only the freshly-resolved
    ///   id can be sent there.
    private static func speciesWeightEntry(
        for species: SpeciesOption,
        speciesReferences: [String: String]
    ) throws -> SpeciesWeightEntryDTO {
        guard let speciesReferenceId = speciesReferences[species.name] else {
            throw CatchRecordMappingError.unresolvedSpeciesReference(speciesName: species.name)
        }
        return SpeciesWeightEntryDTO(
            id: speciesReferenceId,
            faoCodeSnapshot: species.faoCode ?? species.id,
            nameSnapshot: species.name,
            weightAboveMinimumKg: Double(species.weightAboveMinimumKg),
            weightBelowMinimumKg: species.weightBelowMinimumKg.flatMap(Double.init),
            weightLegallyDiscardedKg: species.weightLegallyDiscardedKg.flatMap(Double.init)
        )
    }
}
