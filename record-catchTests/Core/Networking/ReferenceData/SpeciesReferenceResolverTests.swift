//
//  SpeciesReferenceResolverTests.swift
//  record-catchTests
//
//  Covers `CachedSpeciesReferenceResolver` against a real, in-memory `ReferenceDataStore` (mirrors
//  `SyncedSpeciesSearchProviderTests`'s seeding pattern) and `StubSpeciesReferenceResolver`
//  (2026-12 fix: species reference-id fabrication). Core business logic requires >=95% coverage
//  (testing.instructions.md).
//

import XCTest
import SwiftData
@testable import record_catch

final class SpeciesReferenceResolverTests: XCTestCase {

    private func makeStore() throws -> ReferenceDataStore {
        let container = try ModelContainer(
            for: ReferenceItemEntity.self, ReferenceDatasetStateEntity.self, ReferenceBlobEntity.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        return ReferenceDataStore(modelContainer: container)
    }

    private func makeState() -> ReferenceDataStore.StateSnapshot {
        ReferenceDataStore.StateSnapshot(
            collectionId: "c1", version: "v1", schemaVersion: "1.0", itemCount: nil,
            lastModified: "2026-01-01T00:00:00Z", syncedAt: Date(), payloadFormatVersion: 1
        )
    }

    private func seed(_ store: ReferenceDataStore, species: [SpeciesOption]) async throws {
        let encoder = JSONEncoder()
        let items = try species.map {
            ReferenceDataStore.ItemPayload(itemID: $0.id, sortName: $0.name, payload: try encoder.encode($0))
        }
        try await store.replace(dataset: .species, items: items, state: makeState())
    }

    // MARK: - CachedSpeciesReferenceResolver

    func test_resolve_returnsTheRealId_forAMatchingName() async throws {
        let store = try makeStore()
        try await seed(store, species: [SpeciesOption(id: "species-ref-cod", name: "Atlantic cod (COD)")])
        let sut = CachedSpeciesReferenceResolver(store: store)

        let resolved = await sut.resolve(names: ["Atlantic cod (COD)"])

        XCTAssertEqual(resolved["Atlantic cod (COD)"], "species-ref-cod")
    }

    func test_resolve_resolvesEveryRequestedName_inOnePass() async throws {
        let store = try makeStore()
        try await seed(store, species: [
            SpeciesOption(id: "species-ref-cod", name: "Atlantic cod (COD)"),
            SpeciesOption(id: "species-ref-had", name: "Haddock (HAD)")
        ])
        let sut = CachedSpeciesReferenceResolver(store: store)

        let resolved = await sut.resolve(names: ["Atlantic cod (COD)", "Haddock (HAD)"])

        XCTAssertEqual(resolved, [
            "Atlantic cod (COD)": "species-ref-cod",
            "Haddock (HAD)": "species-ref-had"
        ])
    }

    func test_resolve_omitsANameWithNoMatch_ratherThanThrowing() async throws {
        let store = try makeStore()
        try await seed(store, species: [SpeciesOption(id: "species-ref-cod", name: "Atlantic cod (COD)")])
        let sut = CachedSpeciesReferenceResolver(store: store)

        let resolved = await sut.resolve(names: ["not-a-real-species"])

        XCTAssertTrue(resolved.isEmpty)
    }

    func test_resolve_returnsEmpty_whenNoNamesRequested() async throws {
        let store = try makeStore()
        try await seed(store, species: [SpeciesOption(id: "species-ref-cod", name: "Atlantic cod (COD)")])
        let sut = CachedSpeciesReferenceResolver(store: store)

        let resolved = await sut.resolve(names: [])

        XCTAssertTrue(resolved.isEmpty)
    }

    func test_resolve_returnsEmpty_whenTheDatasetHasNeverSynced() async throws {
        let store = try makeStore()
        let sut = CachedSpeciesReferenceResolver(store: store)

        let resolved = await sut.resolve(names: ["Atlantic cod (COD)"])

        XCTAssertTrue(resolved.isEmpty)
    }

    func test_resolve_returnsEmpty_whenNoStoreIsInjected() async throws {
        let sut = CachedSpeciesReferenceResolver(store: nil)

        let resolved = await sut.resolve(names: ["Atlantic cod (COD)"])

        XCTAssertTrue(resolved.isEmpty)
    }

    // MARK: - StubSpeciesReferenceResolver

    func test_stubResolver_resolvesItsDefaultFixture() async {
        let sut = StubSpeciesReferenceResolver()

        let resolved = await sut.resolve(names: ["Atlantic cod (COD)", "unknown"])

        XCTAssertEqual(resolved, ["Atlantic cod (COD)": "species-ref-atlantic-cod"])
    }

    func test_stubResolver_resolvesACustomFixtureSet() async {
        let sut = StubSpeciesReferenceResolver(fixtures: ["Haddock (HAD)": "species-ref-haddock"])

        let resolved = await sut.resolve(names: ["Haddock (HAD)", "Atlantic cod (COD)"])

        XCTAssertEqual(resolved, ["Haddock (HAD)": "species-ref-haddock"])
    }
}
