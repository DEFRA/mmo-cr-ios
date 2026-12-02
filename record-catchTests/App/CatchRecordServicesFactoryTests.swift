//
//  CatchRecordServicesFactoryTests.swift
//  record-catchTests
//
//  Covers `CatchRecordServicesFactory.make` (ADR-0025). Every test here injects an explicit
//  `configuration` closure (never the default, `Bundle.main`-resolving one): the test bundle's own
//  `Info.plist` is written by the same "Inject app config (Debug)" build phase as the app, so
//  whether `CATCH_RECORD_API_BASE_URL` happens to be configured there depends on the developer's
//  `Config/Local.xcconfig` — not something a hermetic unit test should assume either way (ADR-0025
//  addendum, testing.instructions.md). Mirrors `ReferenceDataSyncCoordinatorTests`'s "misconfigured
//  Info.plist" factory test, but via an explicit fake bundle rather than the ambient one.
//

import XCTest
@testable import record_catch

@MainActor
final class CatchRecordServicesFactoryTests: XCTestCase {

    func test_make_whenBaseURLNotConfigured_returnsFailingServices() async {
        let services = CatchRecordServicesFactory.make(
            authenticator: { FakeAuthenticator() },
            isUITesting: false,
            configuration: { try APIConfiguration(bundle: Self.unconfiguredBundle(), key: "CATCH_RECORD_API_BASE_URL") }
        )

        await XCTAssertThrowsErrorAsync(try await services.catchRecords.retrieveCatchRecord(catchRecordId: "cr-1")) {
            XCTAssertEqual($0 as? APIError, .invalidConfiguration)
        }
        await XCTAssertThrowsErrorAsync(try await services.vesselFavourites.listFavouriteGears(vesselId: "v1")) {
            XCTAssertEqual($0 as? APIError, .invalidConfiguration)
        }
        await XCTAssertThrowsErrorAsync(try await services.platform.checkHealth()) {
            XCTAssertEqual($0 as? APIError, .invalidConfiguration)
        }
    }

    func test_make_resolvesConsistently_forMultipleServiceCategories() async {
        // One `authenticator` closure backs all three connector categories (`catchRecords`,
        // `vesselFavourites`, `platform`) — proven here by every category independently degrading
        // to its own `Failing*` double rather than any category silently succeeding because it
        // was wired differently. `MSALAccessTokenProviderTests` separately proves the bridge
        // itself resolves the shared session's token correctly once a base URL is configured.
        let services = CatchRecordServicesFactory.make(
            authenticator: { FakeAuthenticator() },
            isUITesting: false,
            configuration: { try APIConfiguration(bundle: Self.unconfiguredBundle(), key: "CATCH_RECORD_API_BASE_URL") }
        )

        XCTAssertTrue(services.catchRecords is FailingCatchRecordService)
        XCTAssertTrue(services.vesselFavourites is FailingVesselFavouritesService)
        XCTAssertTrue(services.platform is FailingCatchRecordPlatformService)
    }

    func test_make_whenUITesting_returnsStubServices_regardlessOfConfiguration() async {
        // `isUITesting: true` short-circuits before `configuration` is even consulted — proven by
        // passing a `configuration` closure that would otherwise succeed, and still getting the
        // `Stub*` doubles (never live network access during XCUITest — ADR-0025).
        let services = CatchRecordServicesFactory.make(
            authenticator: { FakeAuthenticator() },
            isUITesting: true,
            configuration: { try APIConfiguration(bundle: Self.configuredBundle(), key: "CATCH_RECORD_API_BASE_URL") }
        )

        XCTAssertTrue(services.catchRecords is StubCatchRecordService)
        XCTAssertTrue(services.vesselFavourites is StubVesselFavouritesService)
        XCTAssertTrue(services.platform is StubCatchRecordPlatformService)
    }

    func test_make_whenBaseURLConfigured_returnsRealServices() async {
        let services = CatchRecordServicesFactory.make(
            authenticator: { FakeAuthenticator() },
            isUITesting: false,
            configuration: { try APIConfiguration(bundle: Self.configuredBundle(), key: "CATCH_RECORD_API_BASE_URL") }
        )

        XCTAssertTrue(services.catchRecords is CatchRecordService)
        XCTAssertTrue(services.vesselFavourites is VesselFavouritesService)
        XCTAssertTrue(services.platform is CatchRecordPlatformService)
    }

    private struct FakeInfoDictionary: InfoDictionaryProviding {
        let values: [String: Any]
        func object(forInfoDictionaryKey key: String) -> Any? { values[key] }
    }

    private static func configuredBundle() -> InfoDictionaryProviding {
        FakeInfoDictionary(values: ["MMOCRAppConfig": ["CATCH_RECORD_API_BASE_URL": "https://example.invalid"]])
    }

    /// A deliberately empty `Info.plist` double — no `MMOCRAppConfig` entry at all — so
    /// `APIConfiguration(key:)` always throws `.invalidConfiguration` regardless of what
    /// `Bundle.main`'s own (developer/CI-dependent) config actually contains.
    private static func unconfiguredBundle() -> InfoDictionaryProviding {
        FakeInfoDictionary(values: [:])
    }
}
