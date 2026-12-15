//
//  SpeciesReferenceResolver.swift
//  record-catch
//
//  Resolves a species' on-device display **name** (e.g. `"King crabs, stone crabs nei (KCX)"`) to
//  the Reference Data Service's real, re-fetchable `id` — **fresh from the currently-synced
//  `species` dataset**, never from whatever `SpeciesOption.id` happens to already be attached to a
//  given `GearCatch.speciesCaught`/`speciesNotLanded` entry or a persisted favourite.
//
//  This closes the same class of bug as `GearReferenceResolver`/`StatisticalAreaReferenceResolver`
//  (ADR-0028 addendum "Gear reference id fix, take two" / "Real statistical-area reference
//  resolution"), but for species: `AddSpeciesViewModel.selectedSpecies` previously fabricated a
//  `SpeciesOption` via `SpeciesOption.init(name:)` (`id = name`, 2026-12 fix). Any species added to
//  favourites **before** that fix shipped has the wrong, fabricated `id` baked into its persisted
//  snapshot forever — with no way for the user to notice or fix it themselves short of removing and
//  re-adding the favourite. Exactly like the gear/statistical-area resolvers, this one re-derives
//  the real identifier from the live, currently-synced catalogue at submission time, so a stale
//  snapshot — however it got stale, and regardless of which screen it travelled through — can never
//  poison a submission again.
//
//  Matched by **name**, not a stable code: unlike `GearOption` (whose `id` is always the stable FAO
//  gear code, with a separate `referenceId` for the real reference-data id), `SpeciesOption.id` is
//  *meant* to already be the Reference Data Service's own GUID (see `SpeciesOption.init(dto:)`) —
//  there is no separate stable "species code" field reliably present on every persisted
//  `SpeciesOption` (a fabricated one has `faoCode == nil`). The display `name` is the one value both
//  a correctly- and a badly-constructed `SpeciesOption` reliably share, and is exactly what
//  `AddSpeciesViewModel.selectedSpecies` itself now matches on — so re-resolving by name here closes
//  the gap for every species-selection path, not just the search screen that was fixed.
//

import Foundation

/// Seam for resolving species display names to their real, submission-time reference-data
/// identifiers, so `CatchRecordSubmissionCoordinator` never has to know how that lookup is
/// actually performed (see `CachedSpeciesReferenceResolver` for the production implementation).
nonisolated protocol SpeciesReferenceResolving: Sendable {
    /// Resolves every name in `names` it can find a match for, keyed by that name. A name with no
    /// match in the currently-synced catalogue (not yet synced at all, or no longer present) is
    /// simply absent from the result — never a thrown error; the caller decides how to treat a
    /// miss (see `CatchRecordMappingError.unresolvedSpeciesReference`).
    func resolve(names: Set<String>) async -> [String: String]
}

/// Production implementation, reading the already-persisted, currently-synced `species` dataset
/// (synced by `ReferenceDataSyncService` — ADR-0024, the same dataset `SyncedSpeciesSearchProvider`
/// reads) from an injected `ReferenceDataStore` (defaulting to `ReferenceDataStoreProvider.shared`,
/// mirroring `CachedGearReferenceResolver`'s own seam).
nonisolated struct CachedSpeciesReferenceResolver: SpeciesReferenceResolving {

    private let store: ReferenceDataStore?

    init(store: ReferenceDataStore? = ReferenceDataStoreProvider.shared) {
        self.store = store
    }

    func resolve(names: Set<String>) async -> [String: String] {
        guard !names.isEmpty, let store else { return [:] }
        guard let species = try? await store.decodedItems(for: .species, as: SpeciesOption.self) else { return [:] }

        var resolved: [String: String] = [:]
        for option in species {
            guard names.contains(option.name) else { continue }
            resolved[option.name] = option.id
        }
        return resolved
    }
}

/// Deterministic, fixture-backed double for tests/previews — resolves every name in `fixtures`
/// (defaulting to the Atlantic cod worked example) and nothing else, mirroring
/// `StubGearReferenceResolver`/`StubStatisticalAreaReferenceResolver`.
nonisolated struct StubSpeciesReferenceResolver: SpeciesReferenceResolving {
    private let fixtures: [String: String]

    init(fixtures: [String: String] = ["Atlantic cod (COD)": "species-ref-atlantic-cod"]) {
        self.fixtures = fixtures
    }

    func resolve(names: Set<String>) async -> [String: String] {
        fixtures.filter { names.contains($0.key) }
    }
}
