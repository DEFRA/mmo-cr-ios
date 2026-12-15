//
//  ReferenceDataSyncCoordinatorTests.swift
//  record-catchTests
//
//  Covers `ReferenceDataSyncCoordinator`'s triggers/throttle/status logic (see ADR-0024
//  "Triggers"/"Error UI"/"Sign-out") against a real `ReferenceDataSyncService` + in-memory
//  `ReferenceDataStore`, with a configurable fake `ReferenceDataFetching` double (see
//  `ReferenceDataSyncServiceTests.swift`'s file header for why `StubReferenceDataClient` isn't
//  reused). `attemptSync` is fire-and-forget (`Task { ... }`, no completion hook exposed to
//  callers — matching `ReferenceDataSyncCoordinator`'s real call sites, which only ever observe
//  `status` changing), so these tests poll `status`/`fetchManifestCallCount` with a short bounded
//  wait rather than a fixed `sleep` — the closest approximation to "wait for an expectation" this
//  fire-and-forget design allows.
//

import XCTest
import SwiftData
@testable import record_catch

private final class FakeReferenceDataFetching: ReferenceDataFetching, @unchecked Sendable {
    var manifestResult: Result<ReferenceDataManifest, Error> = .success(
        ReferenceDataManifest(manifestId: "00000000-0000-4000-8000-000000000001", version: "v1", datasets: [])
    )
    /// When `true`, every dataset fetch also fails — paired with a failing `manifestResult` so a
    /// sync can be made to genuinely fail end-to-end (a failing manifest alone is not enough: the
    /// service falls back to a blind per-dataset refetch, which these fakes' otherwise-successful
    /// fetch methods would satisfy).
    var allFetchesFail = false
    private let lock = NSLock()
    private var _fetchManifestCallCount = 0
    var fetchManifestCallCount: Int { lock.withLock { _fetchManifestCallCount } }

    func fetchVessels() async throws -> [VesselOption] {
        if allFetchesFail { throw APIError.response(status: 500, details: nil) }
        return vesselsToReturn
    }
    var vesselsToReturn: [VesselOption] = [VesselOption(id: "1", name: "ACHILLES")]
    func fetchVessel(id _: String) async throws -> VesselOption { throw APIError.response(status: 404, details: nil) }
    func fetchSpecies() async throws -> [SpeciesOption] {
        if allFetchesFail { throw APIError.response(status: 500, details: nil) }
        return [SpeciesOption(id: "1", name: "Cod")]
    }
    func fetchSpecies(id _: String) async throws -> SpeciesOption { throw APIError.response(status: 404, details: nil) }
    func fetchPorts() async throws -> [PortOption] {
        if allFetchesFail { throw APIError.response(status: 500, details: nil) }
        return [PortOption(id: "1", name: "Aberdeen")]
    }
    func fetchPort(id _: String) async throws -> PortOption { throw APIError.response(status: 404, details: nil) }
    func fetchGears() async throws -> [GearOption] {
        if allFetchesFail { throw APIError.response(status: 500, details: nil) }
        return [GearOption(id: "TBB", name: "Beam trawl")]
    }
    func fetchManifest() async throws -> ReferenceDataManifest {
        lock.withLock { _fetchManifestCallCount += 1 }
        return try manifestResult.get()
    }
    /// Never exercised by these coordinator-level tests (the default manifest's `datasets` is
    /// empty, so `ReferenceDataSyncService` never calls this for a blob dataset — see
    /// `syncBlobDataset`'s "no manifest entry" path) — present only to satisfy the protocol.
    func fetchBlob(urlString _: String) async throws -> Data { throw APIError.response(status: 404, details: nil) }
    func checkHealth() async throws {}
}

@MainActor
final class ReferenceDataSyncCoordinatorTests: XCTestCase {

    private func makeStore() throws -> ReferenceDataStore {
        let container = try ModelContainer(
            for: ReferenceItemEntity.self, ReferenceDatasetStateEntity.self, ReferenceBlobEntity.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        return ReferenceDataStore(modelContainer: container)
    }

    private func makeSUT(
        isOnline: Bool = true,
        isUITesting: Bool = false,
        now: @escaping () -> Date = Date.init
    ) throws -> (ReferenceDataSyncCoordinator, FakeReferenceDataFetching) {
        let client = FakeReferenceDataFetching()
        let service = ReferenceDataSyncService(client: client, store: try makeStore())
        let sut = ReferenceDataSyncCoordinator(service: service, isOnline: { isOnline }, now: now, isUITesting: isUITesting)
        return (sut, client)
    }

    /// Polls until `predicate()` is true or `timeout` elapses — see file header for why this
    /// (rather than a fixed `sleep`) is used to observe the fire-and-forget sync `Task`. The
    /// default is deliberately generous (rather than, say, 2s): a "resolves to `.failed`"
    /// assertion hops through two `Task`s plus an in-memory SwiftData query after the fake
    /// client's synchronous failure, and under contended CI runners (many simulator clones
    /// running the full ~1800-test suite in parallel) that chain can take longer than a couple of
    /// seconds to get main-actor scheduling time — causing an intermittent false failure, not a
    /// real regression. Callers asserting an absence within a short window (e.g. the throttle
    /// test) still pass an explicit short `timeout` override.
    private func waitUntil(timeout: TimeInterval = 10, _ predicate: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !predicate(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    // MARK: Initial state

    func test_init_statusIsIdle() throws {
        let (sut, _) = try makeSUT()

        XCTAssertEqual(sut.status, .idle)
    }

    // MARK: Offline — every trigger is a no-op

    func test_notifyReachedHome_whenOffline_neverAttemptsSync() async throws {
        let (sut, client) = try makeSUT(isOnline: false)

        sut.notifyReachedHome()
        await waitUntil { client.fetchManifestCallCount > 0 }

        XCTAssertEqual(client.fetchManifestCallCount, 0)
        XCTAssertEqual(sut.status, .idle)
    }

    // MARK: UI test launches never sync

    func test_notifyReachedHome_duringUITesting_neverAttemptsSync() async throws {
        let (sut, client) = try makeSUT(isUITesting: true)

        sut.notifyReachedHome()
        await waitUntil { client.fetchManifestCallCount > 0 }

        XCTAssertEqual(client.fetchManifestCallCount, 0)
    }

    // MARK: Online — a trigger attempts a sync and resolves to idle on success

    func test_notifyReachedHome_whenOnline_attemptsSync_andResolvesToIdleOnSuccess() async throws {
        let (sut, client) = try makeSUT()

        sut.notifyReachedHome()
        await waitUntil { sut.status == .idle && client.fetchManifestCallCount > 0 }

        XCTAssertEqual(client.fetchManifestCallCount, 1)
        XCTAssertEqual(sut.status, .idle)
    }

    func test_sync_whenManifestFails_resolvesToFailedStatus_withNoLocalData() async throws {
        let (sut, client) = try makeSUT()
        client.manifestResult = .failure(APIError.response(status: 503, details: nil))
        // A failing manifest alone isn't enough to fail the sync: with no local state yet, the
        // service falls back to a blind per-dataset refetch (see `ReferenceDataSyncService
        // .syncDataset`), which these fakes' otherwise-successful fetch methods would satisfy.
        client.allFetchesFail = true

        sut.notifyReachedHome()
        await waitUntil { if case .failed = sut.status { return true } else { return false } }

        XCTAssertEqual(sut.status, .failed(hasLocalData: false))
    }

    // MARK: Throttle

    func test_notifyForeground_withinThrottleWindow_doesNotAttemptASecondSync() async throws {
        var now = Date()
        let (sut, client) = try makeSUT(now: { now })
        sut.notifyReachedHome()
        await waitUntil { sut.status == .idle && client.fetchManifestCallCount > 0 }
        XCTAssertEqual(client.fetchManifestCallCount, 1)

        now = now.addingTimeInterval(60) // well within the 15-minute throttle
        sut.notifyForeground()
        await waitUntil(timeout: 0.3) { client.fetchManifestCallCount > 1 }

        XCTAssertEqual(client.fetchManifestCallCount, 1, "A second attempt inside the throttle window must be a no-op")
    }

    func test_notifyForeground_afterThrottleIntervalElapses_attemptsAnotherSync() async throws {
        var now = Date()
        let (sut, client) = try makeSUT(now: { now })
        sut.notifyReachedHome()
        await waitUntil { sut.status == .idle && client.fetchManifestCallCount > 0 }

        now = now.addingTimeInterval(ReferenceDataSyncCoordinator.throttleInterval + 1)
        sut.notifyForeground()
        await waitUntil { client.fetchManifestCallCount > 1 }

        XCTAssertEqual(client.fetchManifestCallCount, 2)
    }

    func test_retry_alwaysBypassesTheThrottle() async throws {
        var now = Date()
        let (sut, client) = try makeSUT(now: { now })
        sut.notifyReachedHome()
        await waitUntil { sut.status == .idle && client.fetchManifestCallCount > 0 }

        now = now.addingTimeInterval(1) // nowhere near the throttle interval
        sut.retry()
        await waitUntil { client.fetchManifestCallCount > 1 }

        XCTAssertEqual(client.fetchManifestCallCount, 2)
    }

    // MARK: dismissError

    func test_dismissError_whenFailed_resetsStatusToIdle() async throws {
        let (sut, client) = try makeSUT()
        client.manifestResult = .failure(APIError.response(status: 503, details: nil))
        sut.notifyReachedHome()
        await waitUntil { if case .failed = sut.status { return true } else { return false } }

        sut.dismissError()

        XCTAssertEqual(sut.status, .idle)
    }

    func test_dismissError_whenNotFailed_isANoOp() throws {
        let (sut, _) = try makeSUT()

        sut.dismissError()

        XCTAssertEqual(sut.status, .idle)
    }

    // MARK: resetForSignOut

    func test_resetForSignOut_clearsThrottle_soTheNextReachedHomeAttemptsImmediately() async throws {
        var now = Date()
        let (sut, client) = try makeSUT(now: { now })
        sut.notifyReachedHome()
        await waitUntil { sut.status == .idle && client.fetchManifestCallCount > 0 }

        sut.resetForSignOut()
        now = now.addingTimeInterval(1) // nowhere near the throttle interval, but reset clears it anyway
        sut.notifyForeground()
        await waitUntil { client.fetchManifestCallCount > 1 }

        XCTAssertEqual(client.fetchManifestCallCount, 2)
    }

    func test_resetForSignOut_setsStatusToIdle() async throws {
        let (sut, client) = try makeSUT()
        client.manifestResult = .failure(APIError.response(status: 503, details: nil))
        sut.notifyReachedHome()
        await waitUntil { if case .failed = sut.status { return true } else { return false } }

        sut.resetForSignOut()

        XCTAssertEqual(sut.status, .idle)
    }

    // MARK: isDeviceOnline

    func test_isDeviceOnline_reflectsTheInjectedIsOnlineClosure() throws {
        let (onlineSut, _) = try makeSUT(isOnline: true)
        let (offlineSut, _) = try makeSUT(isOnline: false)

        XCTAssertTrue(onlineSut.isDeviceOnline)
        XCTAssertFalse(offlineSut.isDeviceOnline)
    }

    // MARK: hasRequiredData() (ADR-0024 "Data before Home")

    func test_hasRequiredData_isFalse_beforeAnySync() async throws {
        let (sut, _) = try makeSUT()

        let result = await sut.hasRequiredData()

        XCTAssertFalse(result)
    }

    func test_hasRequiredData_isTrue_afterASuccessfulSyncOfPortsSpeciesAndGears() async throws {
        let (sut, client) = try makeSUT()
        sut.notifyReachedHome()
        await waitUntil { sut.status == .idle && client.fetchManifestCallCount > 0 }

        let result = await sut.hasRequiredData()

        XCTAssertTrue(result)
    }

    /// A per-user vessel list can legitimately be empty (a fisher with no vessels linked to their
    /// account yet) — that must never block Home, unlike ports/species/gears which must each have
    /// at least one item (see `ReferenceDataSyncService.hasData(for:)`'s per-kind rule, ADR-0024
    /// "Vessels" amendment/ADR-0028).
    func test_hasRequiredData_isTrue_whenVesselsDownloadedButEmpty() async throws {
        let (sut, client) = try makeSUT()
        client.vesselsToReturn = []
        sut.notifyReachedHome()
        await waitUntil { sut.status == .idle && client.fetchManifestCallCount > 0 }

        let result = await sut.hasRequiredData()

        XCTAssertTrue(result)
    }

    /// Reproduces the real-world bug this regression test guards against: a vessels sync that
    /// *fails validation* (e.g. the manifest's advertised `itemCount` not matching the actual
    /// per-user fetch — `ReferenceDataValidationError.itemCountMismatch`) must still never block
    /// Home, even though ports/species/gears succeeded (ADR-0028 addendum "vessels must never gate
    /// Home"). Previously `.vessels` was in `requiredKinds` with a "synced at least once" exception
    /// that only covered a *successful* empty-array sync — a genuine validation failure never
    /// persisted a state row, so `hasRequiredData()` stayed permanently `false` and trapped a
    /// signed-in user on the "Downloading data" screen forever.
    func test_hasRequiredData_isTrue_whenVesselsSyncFailsValidation_withItemCountMismatch() async throws {
        let (sut, client) = try makeSUT()
        client.manifestResult = .success(ReferenceDataManifest(
            manifestId: "00000000-0000-4000-8000-000000000001",
            version: "v1",
            datasets: [
                ReferenceDataManifestEntry(
                    dataset: "vessels",
                    collectionId: "c1",
                    version: "v1",
                    schemaVersion: "1",
                    format: "json",
                    itemCount: 3,
                    lastModified: "2026-12-01T00:00:00Z",
                    url: ""
                )
            ]
        ))
        client.vesselsToReturn = [VesselOption(id: "1", name: "ACHILLES"), VesselOption(id: "2", name: "HMS Pinafore")]
        sut.notifyReachedHome()
        await waitUntil { sut.status == .idle && client.fetchManifestCallCount > 0 }

        let result = await sut.hasRequiredData()

        XCTAssertTrue(result)
    }

    /// `.vessels` must never gate Home at all — not even via the old "synced at least once"
    /// exception — since a vessels sync can legitimately fail validation and Home itself never
    /// reads vessels data (see `requiredKinds`'s doc comment, ADR-0028 addendum "vessels must never
    /// gate Home").
    func test_requiredKinds_excludesVessels() {
        XCTAssertFalse(ReferenceDataSyncCoordinator.requiredKinds.contains(.vessels))
    }


    // MARK: prepareRequiredData(timeout:) (ADR-0024 "Data before Home")

    func test_prepareRequiredData_whenOnlineAndSyncSucceeds_returnsTrue() async throws {
        let (sut, _) = try makeSUT()

        let result = await sut.prepareRequiredData(timeout: 5)

        XCTAssertTrue(result)
    }

    func test_prepareRequiredData_whenOffline_returnsFalse_withoutAttemptingASync() async throws {
        let (sut, client) = try makeSUT(isOnline: false)

        let result = await sut.prepareRequiredData(timeout: 5)

        XCTAssertFalse(result)
        XCTAssertEqual(client.fetchManifestCallCount, 0)
    }

    func test_prepareRequiredData_whenEveryFetchFails_returnsFalse() async throws {
        let (sut, client) = try makeSUT()
        client.manifestResult = .failure(APIError.response(status: 503, details: nil))
        client.allFetchesFail = true

        let result = await sut.prepareRequiredData(timeout: 5)

        XCTAssertFalse(result)
    }

    func test_prepareRequiredData_duringUITesting_returnsTrue_withoutAttemptingASync() async throws {
        let (sut, client) = try makeSUT(isUITesting: true)

        let result = await sut.prepareRequiredData(timeout: 5)

        XCTAssertTrue(result)
        XCTAssertEqual(client.fetchManifestCallCount, 0)
    }

    func test_prepareRequiredData_whenASyncIsAlreadyInFlight_waitsForItInsteadOfStartingASecondOne() async throws {
        let (sut, client) = try makeSUT()
        // Starts a sync via a different trigger first (mirrors a foreground re-entry racing with
        // `DataPreparationViewModel.prepare()`), then immediately calls `prepareRequiredData` —
        // it should wait for the in-flight sync rather than attempting a second, redundant one.
        sut.notifyReachedHome()

        let result = await sut.prepareRequiredData(timeout: 5)

        XCTAssertTrue(result)
        XCTAssertEqual(client.fetchManifestCallCount, 1)
    }

    // MARK: Factory

    /// Covers `ReferenceDataSyncCoordinator.make(store:connectivityMonitor:)` (see ADR-0020 §2's
    /// "misconfigured Info.plist" gap): an explicit, empty `InfoDictionaryProviding` double (see
    /// `unconfiguredConfiguration()`) is injected via the `configuration` seam so
    /// `APIConfiguration(service:)` deterministically throws here, exercising the
    /// `FailingReferenceDataClient` fallback branch — the one this factory exists to provide a
    /// safe degradation for. The resulting coordinator must still be fully usable (idle status,
    /// reflects the injected connectivity monitor) rather than crashing app launch.
    ///
    /// Deliberately does NOT rely on `Bundle.main` (the default `configuration` argument) having
    /// no `BACKEND_BASE_URL` entry: a developer's git-ignored `Config/Local.xcconfig` may
    /// legitimately set `CR_APP_CFG_BACKEND_BASE_URL` for manual testing against a real backend,
    /// which bakes a real value into the test bundle's `Info.plist` and would otherwise make this
    /// test flake between machines/configurations (see `testing.instructions.md` — no implicit
    /// ambient state, inject dependencies via protocols — and
    /// `CatchRecordServicesFactoryTests`'s identical rationale).
    ///
    /// `tokenProvider` is left at its default (see `make`'s doc comment) — this test exercises the
    /// `APIConfiguration` failure path only, which is independent of which token provider was
    /// supplied.
    @MainActor
    func test_make_whenAPIConfigurationThrows_returnsAUsableCoordinator_backedByFailingClient() throws {
        let store = try makeStore()
        let monitor = record_catch.StubConnectivityMonitor(isOnline: true)

        let sut = ReferenceDataSyncCoordinator.make(
            store: store, connectivityMonitor: monitor, tokenProvider: NilAuthTokenProvider(), configuration: Self.unconfiguredConfiguration
        )

        XCTAssertEqual(sut.status, .idle)
        XCTAssertTrue(sut.isDeviceOnline)
    }

    @MainActor
    func test_make_reflectsConnectivityMonitorGoingOffline() throws {
        let store = try makeStore()
        let monitor = record_catch.StubConnectivityMonitor(isOnline: true)

        let sut = ReferenceDataSyncCoordinator.make(store: store, connectivityMonitor: monitor, tokenProvider: NilAuthTokenProvider())
        monitor.isOnline = false

        XCTAssertFalse(sut.isDeviceOnline)
    }

    /// Exercises `tokenProvider`'s default value (`makeDefaultTokenProvider()`) — every other
    /// `.make(...)` test above injects an explicit `NilAuthTokenProvider` for determinism, which
    /// never executes the default-value expression itself. `RecordCatchApp` always supplies the
    /// real provider explicitly (see `make`'s doc comment), so this only confirms the default
    /// compiles and runs to produce a usable coordinator — not which concrete provider it resolves
    /// to.
    @MainActor
    func test_make_withNoTokenProviderSupplied_usesItsDefault_andReturnsAUsableCoordinator() throws {
        let store = try makeStore()
        let monitor = record_catch.StubConnectivityMonitor(isOnline: true)

        let sut = ReferenceDataSyncCoordinator.make(
            store: store, connectivityMonitor: monitor, configuration: Self.unconfiguredConfiguration
        )

        XCTAssertEqual(sut.status, .idle)
        XCTAssertTrue(sut.isDeviceOnline)
    }

    // MARK: Factory logging (DEFRA "must log errors" requirement — security.instructions.md)
    //
    // Mirrors `CatchRecordServicesFactoryTests`'s own "not configured" logging test — without this,
    // a missing/invalid `BACKEND_BASE_URL` looks indistinguishable from the device simply being
    // offline.

    @MainActor
    func test_make_whenAPIConfigurationThrows_logsDiagnostic() throws {
        let store = try makeStore()
        let monitor = record_catch.StubConnectivityMonitor(isOnline: true)
        let logSink = RecordingNetworkLogSink()

        _ = ReferenceDataSyncCoordinator.make(
            store: store, connectivityMonitor: monitor, tokenProvider: NilAuthTokenProvider(),
            configuration: Self.unconfiguredConfiguration, logSink: logSink
        )

        XCTAssertEqual(logSink.messages.count, 1)
        XCTAssertTrue(logSink.messages[0].contains("not configured"))
        XCTAssertTrue(logSink.messages[0].contains("BACKEND_BASE_URL"))
    }

    private struct FakeInfoDictionary: InfoDictionaryProviding {
        let values: [String: Any]
        func object(forInfoDictionaryKey key: String) -> Any? { values[key] }
    }

    /// An `MMOCRAppConfig` with no `BACKEND_BASE_URL` entry at all — deterministically fails
    /// `APIConfiguration(bundle:service:allowsInsecureHTTP:)` regardless of what the real
    /// `Bundle.main` (and any developer's `Config/Local.xcconfig`) happens to contain — see
    /// `test_make_whenAPIConfigurationThrows_returnsAUsableCoordinator_backedByFailingClient`'s doc
    /// comment (mirrors `CatchRecordServicesFactoryTests.unconfiguredBundle()`).
    private static func unconfiguredConfiguration() throws -> APIConfiguration {
        try APIConfiguration(
            bundle: FakeInfoDictionary(values: ["MMOCRAppConfig": [:]]),
            service: .referenceData,
            allowsInsecureHTTP: true
        )
    }
}
