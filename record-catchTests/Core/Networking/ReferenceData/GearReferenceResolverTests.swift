//
//  GearReferenceResolverTests.swift
//  record-catchTests
//
//  Covers `CachedGearReferenceResolver` against a real, in-memory `ReferenceDataStore` (mirrors
//  `SyncedGearSearchProviderTests`'s seeding pattern) and `StubGearReferenceResolver` (ADR-0028
//  addendum "Gear reference id fix, take two"). Core business logic requires >=95% coverage
//  (testing.instructions.md).
//

import XCTest
import SwiftData
@testable import record_catch

final class GearReferenceResolverTests: XCTestCase {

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

    private func seed(_ store: ReferenceDataStore, gears: [GearOption]) async throws {
        let encoder = JSONEncoder()
        let items = try gears.map {
            ReferenceDataStore.ItemPayload(itemID: $0.id, sortName: $0.name, payload: try encoder.encode($0))
        }
        try await store.replace(dataset: .gears, items: items, state: makeState())
    }

    private func gear(code: String, referenceId: String?) -> GearOption {
        GearOption(id: code, name: code, apiMetadata: .init(referenceId: referenceId))
    }

    // MARK: - CachedGearReferenceResolver

    func test_resolve_returnsTheReferenceId_forAMatchingCode() async throws {
        let store = try makeStore()
        try await seed(store, gears: [gear(code: "TBB", referenceId: "gear-ref-tbb")])
        let sut = CachedGearReferenceResolver(store: store)

        let resolved = await sut.resolve(codes: ["TBB"])

        XCTAssertEqual(resolved["TBB"], "gear-ref-tbb")
    }

    func test_resolve_resolvesEveryRequestedCode_inOnePass() async throws {
        let store = try makeStore()
        try await seed(store, gears: [
            gear(code: "TBB", referenceId: "gear-ref-tbb"),
            gear(code: "SDN", referenceId: "gear-ref-sdn")
        ])
        let sut = CachedGearReferenceResolver(store: store)

        let resolved = await sut.resolve(codes: ["TBB", "SDN"])

        XCTAssertEqual(resolved, ["TBB": "gear-ref-tbb", "SDN": "gear-ref-sdn"])
    }

    func test_resolve_omitsACodeWithNoReferenceId_ratherThanFailing() async throws {
        let store = try makeStore()
        try await seed(store, gears: [gear(code: "TBB", referenceId: nil)])
        let sut = CachedGearReferenceResolver(store: store)

        let resolved = await sut.resolve(codes: ["TBB"])

        XCTAssertTrue(resolved.isEmpty)
    }

    func test_resolve_omitsACodeWithNoMatch_ratherThanThrowing() async throws {
        let store = try makeStore()
        try await seed(store, gears: [gear(code: "TBB", referenceId: "gear-ref-tbb")])
        let sut = CachedGearReferenceResolver(store: store)

        let resolved = await sut.resolve(codes: ["not-a-real-code"])

        XCTAssertTrue(resolved.isEmpty)
    }

    func test_resolve_returnsEmpty_whenNoCodesRequested() async throws {
        let store = try makeStore()
        try await seed(store, gears: [gear(code: "TBB", referenceId: "gear-ref-tbb")])
        let sut = CachedGearReferenceResolver(store: store)

        let resolved = await sut.resolve(codes: [])

        XCTAssertTrue(resolved.isEmpty)
    }

    func test_resolve_returnsEmpty_whenTheDatasetHasNeverSynced() async throws {
        let store = try makeStore()
        let sut = CachedGearReferenceResolver(store: store)

        let resolved = await sut.resolve(codes: ["TBB"])

        XCTAssertTrue(resolved.isEmpty)
    }

    func test_resolve_returnsEmpty_whenNoStoreIsInjected() async throws {
        let sut = CachedGearReferenceResolver(store: nil)

        let resolved = await sut.resolve(codes: ["TBB"])

        XCTAssertTrue(resolved.isEmpty)
    }

    // MARK: - StubGearReferenceResolver

    func test_stubResolver_resolvesItsDefaultFixture() async {
        let sut = StubGearReferenceResolver()

        let resolved = await sut.resolve(codes: ["seine-nets", "unknown"])

        XCTAssertEqual(resolved, ["seine-nets": "gear-ref-seine-nets"])
    }

    func test_stubResolver_resolvesACustomFixtureSet() async {
        let sut = StubGearReferenceResolver(fixtures: ["TBB": "gear-ref-tbb"])

        let resolved = await sut.resolve(codes: ["TBB", "seine-nets"])

        XCTAssertEqual(resolved, ["TBB": "gear-ref-tbb"])
    }
}
