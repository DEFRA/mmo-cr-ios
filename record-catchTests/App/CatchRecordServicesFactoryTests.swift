//
//  CatchRecordServicesFactoryTests.swift
//  record-catchTests
//
//  Covers `CatchRecordServicesFactory.make` (ADR-0025, consolidated by ADR-0030): an explicit,
//  empty `InfoDictionaryProviding` double (see `unconfiguredBundle()`) is injected via the
//  `configuration` seam so `APIConfiguration(service:)` deterministically throws here, exercising
//  the `Failing*` fallback branch — mirrors `ReferenceDataSyncCoordinatorTests`'s "misconfigured
//  Info.plist" factory test.
//
//  Deliberately does NOT rely on `Bundle.main` (the default `configuration` argument) having no
//  `BACKEND_BASE_URL` entry: a developer's git-ignored `Config/Local.xcconfig` may legitimately
//  set `CR_APP_CFG_BACKEND_BASE_URL` for manual testing against a real backend, which bakes a real
//  value into the test bundle's `Info.plist` and would otherwise make this test flake between
//  machines/configurations (see `testing.instructions.md` — no implicit ambient state, inject
//  dependencies via protocols).
//

import XCTest
@testable import record_catch

@MainActor
final class CatchRecordServicesFactoryTests: XCTestCase {

    func test_make_whenBaseURLNotConfigured_returnsFailingServices() async {
        let services = CatchRecordServicesFactory.make(
            authenticator: { FakeAuthenticator() },
            isUITesting: false,
            configuration: { try APIConfiguration(bundle: Self.unconfiguredBundle(), service: .catchRecord, allowsInsecureHTTP: true) }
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
            configuration: { try APIConfiguration(bundle: Self.unconfiguredBundle(), service: .catchRecord, allowsInsecureHTTP: true) }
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
            configuration: { try APIConfiguration(bundle: Self.configuredBundle(), service: .catchRecord, allowsInsecureHTTP: true) }
        )

        XCTAssertTrue(services.catchRecords is StubCatchRecordService)
        XCTAssertTrue(services.vesselFavourites is StubVesselFavouritesService)
        XCTAssertTrue(services.platform is StubCatchRecordPlatformService)
    }

    func test_make_whenBaseURLConfigured_returnsRealServices() async {
        let services = CatchRecordServicesFactory.make(
            authenticator: { FakeAuthenticator() },
            isUITesting: false,
            configuration: { try APIConfiguration(bundle: Self.configuredBundle(), service: .catchRecord, allowsInsecureHTTP: true) }
        )

        XCTAssertTrue(services.catchRecords is CatchRecordService)
        XCTAssertTrue(services.vesselFavourites is VesselFavouritesService)
        XCTAssertTrue(services.platform is CatchRecordPlatformService)
    }

    // MARK: - Logging (DEFRA "must log errors" requirement — security.instructions.md)
    //
    // A not-yet-configured backend must never degrade silently: without this log line there is no
    // way to tell a misconfigured/unreachable backend apart from a device that is simply offline
    // (see `CatchRecordSubmissionCoordinator`'s own logging of the resulting `invalidConfiguration`
    // failures).

    func test_make_whenBaseURLNotConfigured_logsDiagnostic() async {
        let logSink = RecordingNetworkLogSink()

        _ = CatchRecordServicesFactory.make(
            authenticator: { FakeAuthenticator() },
            configuration: { try APIConfiguration(bundle: Self.unconfiguredBundle(), service: .catchRecord, allowsInsecureHTTP: true) },
            logSink: logSink
        )

        XCTAssertEqual(logSink.messages.count, 1)
        XCTAssertTrue(logSink.messages[0].contains("not configured"))
        XCTAssertTrue(logSink.messages[0].contains("BACKEND_BASE_URL"))
    }

    func test_make_whenBaseURLConfigured_logsNothing() async {
        let logSink = RecordingNetworkLogSink()

        _ = CatchRecordServicesFactory.make(
            authenticator: { FakeAuthenticator() },
            configuration: { try APIConfiguration(bundle: Self.configuredBundle(), service: .catchRecord, allowsInsecureHTTP: true) },
            logSink: logSink
        )

        XCTAssertTrue(logSink.messages.isEmpty)
    }

    func test_make_whenUITesting_logsNothing_regardlessOfConfiguration() async {
        let logSink = RecordingNetworkLogSink()

        _ = CatchRecordServicesFactory.make(
            authenticator: { FakeAuthenticator() },
            isUITesting: true,
            configuration: { try APIConfiguration(bundle: Self.unconfiguredBundle(), service: .catchRecord, allowsInsecureHTTP: true) },
            logSink: logSink
        )

        XCTAssertTrue(logSink.messages.isEmpty)
    }

    private struct FakeInfoDictionary: InfoDictionaryProviding {
        let values: [String: Any]
        func object(forInfoDictionaryKey key: String) -> Any? { values[key] }
    }

    private static func configuredBundle() -> InfoDictionaryProviding {
        FakeInfoDictionary(values: ["MMOCRAppConfig": ["BACKEND_BASE_URL": "https://example.invalid"]])
    }

    /// An `MMOCRAppConfig` with no `BACKEND_BASE_URL` entry at all — deterministically fails
    /// `APIConfiguration(bundle:service:allowsInsecureHTTP:)` regardless of what the real
    /// `Bundle.main` (and any developer's `Config/Local.xcconfig`) happens to contain, see the
    /// type doc comment.
    private static func unconfiguredBundle() -> InfoDictionaryProviding {
        FakeInfoDictionary(values: ["MMOCRAppConfig": [:]])
    }
}
