//
//  StatisticalAreaReferenceResolver.swift
//  record-catch
//
//  Resolves a statistical area's on-device **code** (e.g. `"27.7.e"`) to the Reference Data
//  Service's real `(id, name)` pair, from the already-synced `map-statistical-areas` blob dataset
//  (ADR-0024 "Map data").
//
//  Supersedes the id/name *synthesis* `CatchRecordPayloadMapper` previously fell back to (ADR-0028
//  "Known simplifications", pending "a real statistical-areas reference dataset") — confirmed
//  against the Catch Recording Service's own source (`statistical-areas-client.js`/
//  `reference-resolvers.js` in `mmo-cr-catch-recording-service`, not guessed) that its submission-
//  time reference-data revalidation (Step 32) re-fetches a submitted gear's `statisticalArea.id`
//  from `GET /api/v1/reference-data/map/statistical-areas/{id}` — the dataset's raw ArcGIS
//  `OBJECTID`, never the ICES `sub_code`. Sending anything else there (e.g. the code itself, as the
//  synthesis previously did) passes the service's own loose "non-empty string" id validation, but
//  then fails that re-fetch and surfaces as a `502 UPSTREAM_INVALID_RESPONSE` — exactly the
//  behaviour seen against the real dev backend that prompted this fix.
//

import Foundation

/// A statistical area resolved from the Reference Data Service's own `map-statistical-areas`
/// dataset — the authoritative `(id, code, name)` triple the Catch Recording Service's submission-
/// time revalidation expects to be able to look up again by `id`.
nonisolated struct ResolvedStatisticalArea: Equatable, Sendable {
    /// The ArcGIS `OBJECTID`, stringified — the Reference Data Service's own stable identifier for
    /// this area, **not** the ICES code. This is what must be sent as `StatisticalAreaDTO.id`.
    let id: String
    /// The ICES sub-area/rectangle code (`sub_code`) — what the device actually captures today when
    /// the user picks a location (see `GearCatch.statisticalArea`).
    let code: String
    /// The ICES area name (`ICESNAME`), falling back to `code` when the dataset carries no name for
    /// this feature.
    let name: String
}

/// Seam for resolving statistical-area codes to their real reference-data identifiers, so
/// `CatchRecordSubmissionCoordinator` never has to know how that lookup is actually performed (see
/// `CachedStatisticalAreaReferenceResolver` for the production implementation).
nonisolated protocol StatisticalAreaReferenceResolving: Sendable {
    /// Resolves every code in `codes` it can find a match for, keyed by that code. A code with no
    /// match in the currently-synced dataset (not yet synced at all, or a code no longer present) is
    /// simply absent from the result — never a thrown error; the caller decides how to treat a miss
    /// (see `CatchRecordMappingError.unresolvedStatisticalArea`).
    func resolve(codes: Set<String>) async -> [String: ResolvedStatisticalArea]
}

/// Production implementation, reading the already-persisted `map-statistical-areas` blob (synced by
/// `ReferenceDataSyncService` — see ADR-0024) from an injected `ReferenceDataStore` (defaulting to
/// `ReferenceDataStoreProvider.shared`, mirroring `SyncedPortSearchProvider`'s own seam). Parses the
/// raw GeoJSON with the same resilient, skip-the-bad-feature `RawGeoJSON` reader the Map feature
/// itself uses (`SubrectangleLoader`) rather than `MKGeoJSONDecoder` or a shared `Decodable` model —
/// this type only ever needs three scalar properties per feature, never the geometry.
nonisolated struct CachedStatisticalAreaReferenceResolver: StatisticalAreaReferenceResolving {

    /// Mirrors the confirmed upstream `StatisticalAreaProperties` contract (`OBJECTID`, `ICESNAME`,
    /// `sub_code` — see the Catch Recording Service's `statistical-areas-client.js`), kept private
    /// and narrower than the Map feature's own `SubrectangleProperties` since this type never reads
    /// geometry or the remaining display-only fields.
    private struct FeatureProperties: Decodable {
        let objectID: Int
        let icesName: String?
        let subCode: String

        private enum CodingKeys: String, CodingKey {
            case objectID = "OBJECTID"
            case icesName = "ICESNAME"
            case subCode = "sub_code"
        }
    }

    private let store: ReferenceDataStore?

    init(store: ReferenceDataStore? = ReferenceDataStoreProvider.shared) {
        self.store = store
    }

    func resolve(codes: Set<String>) async -> [String: ResolvedStatisticalArea] {
        guard !codes.isEmpty, let store else { return [:] }
        guard let blob = try? await store.blob(for: .mapStatisticalAreas) else { return [:] }
        guard let features = try? RawGeoJSON.features(from: blob) else { return [:] }

        let decoder = JSONDecoder()
        var resolved: [String: ResolvedStatisticalArea] = [:]
        for feature in features {
            guard let propertiesData = feature.propertiesData,
                  let properties = try? decoder.decode(FeatureProperties.self, from: propertiesData),
                  codes.contains(properties.subCode)
            else { continue }
            resolved[properties.subCode] = ResolvedStatisticalArea(
                id: String(properties.objectID),
                code: properties.subCode,
                name: properties.icesName ?? properties.subCode
            )
        }
        return resolved
    }
}

/// Deterministic, fixture-backed double for tests/previews — resolves every code in `fixtures`
/// (defaulting to `"27.7.e"`, the code used throughout `CatchRecordSubmissionCoordinatorTests`'s/
/// `CatchRecordPayloadMapperTests`'s shared fixtures) and nothing else, mirroring every other
/// `Stub*` reference-data seam (`StubVesselProvider`, etc.).
nonisolated struct StubStatisticalAreaReferenceResolver: StatisticalAreaReferenceResolving {
    private let fixtures: [String: ResolvedStatisticalArea]

    init(fixtures: [String: ResolvedStatisticalArea] = [
        "27.7.e": ResolvedStatisticalArea(id: "25719", code: "27.7.e", name: "VII e")
    ]) {
        self.fixtures = fixtures
    }

    func resolve(codes: Set<String>) async -> [String: ResolvedStatisticalArea] {
        fixtures.filter { codes.contains($0.key) }
    }
}
