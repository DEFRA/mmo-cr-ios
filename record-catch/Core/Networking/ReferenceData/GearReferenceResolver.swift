//
//  GearReferenceResolver.swift
//  record-catch
//
//  Resolves a gear's on-device **code** (`GearOption.id`, the stable FAO gear code, e.g. `"TBB"`)
//  to the Reference Data Service's real, re-fetchable id — **fresh from the currently-synced
//  `gears` dataset**, never from whatever `GearOption.referenceId` happens to already be attached
//  to a given `GearCatch`/favourite.
//
//  This is deliberately a second, independent fix alongside `GearOption.make`'s own
//  `referenceId: mobile.id` correction (ADR-0028 addendum "Gear reference id fix, take two"): a
//  gear added to favourites **before** that fix shipped (or synced from a stage whose canonical/
//  mobile id namespaces still happened to diverge) has the *wrong* `referenceId` baked into its
//  persisted snapshot forever, with no way for the user to notice or fix it themselves short of
//  removing and re-adding the favourite. Exactly like `StatisticalAreaReferenceResolver`, this
//  resolver re-derives the real identifier from the live, currently-synced catalogue at submission
//  time, so a stale snapshot — however it got stale — can never poison a submission again.
//

import Foundation

/// Seam for resolving gear codes to their real, submission-time reference-data identifiers, so
/// `CatchRecordSubmissionCoordinator` never has to know how that lookup is actually performed (see
/// `CachedGearReferenceResolver` for the production implementation).
nonisolated protocol GearReferenceResolving: Sendable {
    /// Resolves every code in `codes` it can find a match for, keyed by that code. A code with no
    /// match in the currently-synced catalogue (not yet synced at all, or no longer present) is
    /// simply absent from the result — never a thrown error; the caller decides how to treat a
    /// miss (see `CatchRecordMappingError.unresolvedGearReference`).
    func resolve(codes: Set<String>) async -> [String: String]
}

/// Production implementation, reading the already-persisted, currently-synced `gears` dataset
/// (synced by `ReferenceDataSyncService` — ADR-0024, the same dataset `SyncedGearSearchProvider`
/// reads) from an injected `ReferenceDataStore` (defaulting to `ReferenceDataStoreProvider.shared`,
/// mirroring `CachedStatisticalAreaReferenceResolver`'s own seam).
nonisolated struct CachedGearReferenceResolver: GearReferenceResolving {

    private let store: ReferenceDataStore?

    init(store: ReferenceDataStore? = ReferenceDataStoreProvider.shared) {
        self.store = store
    }

    func resolve(codes: Set<String>) async -> [String: String] {
        guard !codes.isEmpty, let store else { return [:] }
        guard let gears = try? await store.decodedItems(for: .gears, as: GearOption.self) else { return [:] }

        var resolved: [String: String] = [:]
        for gear in gears {
            guard codes.contains(gear.id), let referenceId = gear.referenceId else { continue }
            resolved[gear.id] = referenceId
        }
        return resolved
    }
}

/// Deterministic, fixture-backed double for tests/previews — resolves every code in `fixtures`
/// (defaulting to `"seine-nets"`, the code used throughout `CatchRecordSubmissionCoordinatorTests`'s/
/// `CatchRecordPayloadMapperTests`'s shared fixtures) and nothing else, mirroring
/// `StubStatisticalAreaReferenceResolver`.
nonisolated struct StubGearReferenceResolver: GearReferenceResolving {
    private let fixtures: [String: String]

    init(fixtures: [String: String] = ["seine-nets": "gear-ref-seine-nets"]) {
        self.fixtures = fixtures
    }

    func resolve(codes: Set<String>) async -> [String: String] {
        fixtures.filter { codes.contains($0.key) }
    }
}
