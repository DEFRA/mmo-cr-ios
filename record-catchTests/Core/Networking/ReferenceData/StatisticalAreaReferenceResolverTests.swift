//
//  StatisticalAreaReferenceResolverTests.swift
//  record-catchTests
//
//  Covers `CachedStatisticalAreaReferenceResolver` against a real, in-memory `ReferenceDataStore`
//  (mirrors `SyncedPortSearchProviderTests`'s pattern) and `StubStatisticalAreaReferenceResolver`
//  (ADR-0028 addendum "real statistical-area reference resolution"). Core business logic requires
//  >=95% coverage (testing.instructions.md).
//

import XCTest
import SwiftData
@testable import record_catch

final class StatisticalAreaReferenceResolverTests: XCTestCase {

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

    private let sampleGeoJSON = """
    {
      "type": "FeatureCollection",
      "features": [
        {
          "type": "Feature",
          "properties": { "OBJECTID": 25719, "ICESNAME": "VII e", "sub_code": "27.7.e", "AREA_KM2": 4048 },
          "geometry": { "type": "Polygon", "coordinates": [[[-4.0, 54.0], [-3.0, 54.0], [-3.0, 55.0], [-4.0, 54.0]]] }
        },
        {
          "type": "Feature",
          "properties": { "OBJECTID": 25720, "ICESNAME": "VII f", "sub_code": "27.7.f", "AREA_KM2": 3200 },
          "geometry": { "type": "Polygon", "coordinates": [[[-3.0, 54.0], [-2.0, 54.0], [-2.0, 55.0], [-3.0, 54.0]]] }
        },
        {
          "type": "Feature",
          "properties": { "OBJECTID": 25721, "sub_code": "27.7.g", "AREA_KM2": 1500 },
          "geometry": { "type": "Polygon", "coordinates": [[[-2.0, 54.0], [-1.0, 54.0], [-1.0, 55.0], [-2.0, 54.0]]] }
        }
      ]
    }
    """

    private func seedBlob(_ store: ReferenceDataStore, json: String) async throws {
        try await store.replaceBlob(dataset: .mapStatisticalAreas, payload: Data(json.utf8), state: makeState())
    }

    // MARK: - CachedStatisticalAreaReferenceResolver

    func test_resolve_returnsTheRealObjectIDAndName_forAMatchingCode() async throws {
        let store = try makeStore()
        try await seedBlob(store, json: sampleGeoJSON)
        let sut = CachedStatisticalAreaReferenceResolver(store: store)

        let resolved = await sut.resolve(codes: ["27.7.e"])

        XCTAssertEqual(resolved["27.7.e"], ResolvedStatisticalArea(id: "25719", code: "27.7.e", name: "VII e"))
    }

    func test_resolve_resolvesEveryRequestedCode_inOnePass() async throws {
        let store = try makeStore()
        try await seedBlob(store, json: sampleGeoJSON)
        let sut = CachedStatisticalAreaReferenceResolver(store: store)

        let resolved = await sut.resolve(codes: ["27.7.e", "27.7.f"])

        XCTAssertEqual(resolved.count, 2)
        XCTAssertEqual(resolved["27.7.e"]?.id, "25719")
        XCTAssertEqual(resolved["27.7.f"]?.id, "25720")
    }

    func test_resolve_fallsBackToTheCode_whenICESNAMEIsMissing() async throws {
        let store = try makeStore()
        try await seedBlob(store, json: sampleGeoJSON)
        let sut = CachedStatisticalAreaReferenceResolver(store: store)

        let resolved = await sut.resolve(codes: ["27.7.g"])

        XCTAssertEqual(resolved["27.7.g"], ResolvedStatisticalArea(id: "25721", code: "27.7.g", name: "27.7.g"))
    }

    func test_resolve_omitsACodeWithNoMatch_ratherThanThrowing() async throws {
        let store = try makeStore()
        try await seedBlob(store, json: sampleGeoJSON)
        let sut = CachedStatisticalAreaReferenceResolver(store: store)

        let resolved = await sut.resolve(codes: ["not-a-real-code"])

        XCTAssertTrue(resolved.isEmpty)
    }

    func test_resolve_returnsEmpty_whenNoCodesRequested() async throws {
        let store = try makeStore()
        try await seedBlob(store, json: sampleGeoJSON)
        let sut = CachedStatisticalAreaReferenceResolver(store: store)

        let resolved = await sut.resolve(codes: [])

        XCTAssertTrue(resolved.isEmpty)
    }

    func test_resolve_returnsEmpty_whenTheDatasetHasNeverSynced() async throws {
        let store = try makeStore()
        let sut = CachedStatisticalAreaReferenceResolver(store: store)

        let resolved = await sut.resolve(codes: ["27.7.e"])

        XCTAssertTrue(resolved.isEmpty)
    }

    func test_resolve_returnsEmpty_whenNoStoreIsInjected() async throws {
        let sut = CachedStatisticalAreaReferenceResolver(store: nil)

        let resolved = await sut.resolve(codes: ["27.7.e"])

        XCTAssertTrue(resolved.isEmpty)
    }

    func test_resolve_returnsEmpty_whenTheSyncedBlobIsMalformed() async throws {
        let store = try makeStore()
        try await seedBlob(store, json: "{ not valid geojson")
        let sut = CachedStatisticalAreaReferenceResolver(store: store)

        let resolved = await sut.resolve(codes: ["27.7.e"])

        XCTAssertTrue(resolved.isEmpty)
    }

    /// A feature missing a required property (e.g. `OBJECTID`) is skipped individually — mirrors
    /// `SubrectangleLoader`'s own "don't fail the whole layer over one bad feature" behaviour.
    func test_resolve_skipsAFeatureMissingARequiredProperty_withoutFailingTheWholeParse() async throws {
        let store = try makeStore()
        let json = """
        {
          "type": "FeatureCollection",
          "features": [
            { "type": "Feature", "properties": { "ICESNAME": "No id", "sub_code": "27.7.x" }, "geometry": null },
            { "type": "Feature", "properties": { "OBJECTID": 1, "sub_code": "27.7.e" }, "geometry": null }
          ]
        }
        """
        try await seedBlob(store, json: json)
        let sut = CachedStatisticalAreaReferenceResolver(store: store)

        let resolved = await sut.resolve(codes: ["27.7.x", "27.7.e"])

        XCTAssertNil(resolved["27.7.x"])
        XCTAssertEqual(resolved["27.7.e"]?.id, "1")
    }

    // MARK: - StubStatisticalAreaReferenceResolver

    func test_stubResolver_resolvesItsDefaultFixture() async {
        let sut = StubStatisticalAreaReferenceResolver()

        let resolved = await sut.resolve(codes: ["27.7.e", "unknown"])

        XCTAssertEqual(resolved.count, 1)
        XCTAssertEqual(resolved["27.7.e"], ResolvedStatisticalArea(id: "25719", code: "27.7.e", name: "VII e"))
    }

    func test_stubResolver_resolvesACustomFixtureSet() async {
        let sut = StubStatisticalAreaReferenceResolver(fixtures: [
            "A1": ResolvedStatisticalArea(id: "1", code: "A1", name: "Area One")
        ])

        let resolved = await sut.resolve(codes: ["A1", "27.7.e"])

        XCTAssertEqual(resolved, ["A1": ResolvedStatisticalArea(id: "1", code: "A1", name: "Area One")])
    }
}
