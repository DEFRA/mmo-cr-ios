//
//  CatchRecordSubmissionCoordinatorTests.swift
//  record-catchTests
//
//  Covers `CatchRecordSubmissionCoordinator` — the on-device submission queue/flush engine
//  (ADR-0028). Core business logic requires >=95% coverage (testing.instructions.md); error-
//  handling paths (permanent vs retryable failure) require 100%.
//

import XCTest
@testable import record_catch

@MainActor
final class CatchRecordSubmissionCoordinatorTests: XCTestCase {

    // MARK: - Fixtures

    /// Mirrors what `SelectVesselViewModel.submit()` always captures in production: a resolved
    /// `VesselOption` alongside the display-name string (see ADR-0028). Tests exercising a draft
    /// persisted *before* `vesselSnapshot` existed construct the draft directly instead (see
    /// `test_submitNow_whenVesselHasOnlyAName_resolvesItViaTheVesselProvider`).
    private func makeDraft(vessel: String? = "ACHILLES") -> CatchRecordDraft {
        let draft = CatchRecordDraft()
        draft.vessel = vessel
        draft.vesselSnapshot = vessel.map { VesselOption(id: "v-achilles", name: $0, registrationNumber: "A12345") }
        draft.departureDate = Date(timeIntervalSince1970: 1_700_000_000)
        draft.returnDate = Date(timeIntervalSince1970: 1_700_000_000)
        draft.departurePort = PortOption(name: "Plymouth")
        draft.returnPort = PortOption(name: "Plymouth")
        draft.gearCatches = [
            GearCatch(
                gear: GearOption(id: "seine-nets", name: "Seine nets", apiMetadata: .init(referenceId: "gear-ref-seine-nets")),
                statisticalArea: "27.7.e",
                speciesCaught: [SpeciesOption(id: "cod", name: "Atlantic cod (COD)", weights: .init(aboveMinimumKg: "250"))]
            )
        ]
        return draft
    }

    private func makeSaveResponse(status: PersistedCatchRecordStatus = .draft, version: Int = 1) -> StandardSaveResponseDTO {
        StandardSaveResponseDTO(
            id: "server-1", catchRecordReference: "A12345-11112026-100000", status: status,
            displayStatus: status == .submitted ? .submitted : .draft, version: version, savedSection: nil,
            sectionCompletion: SectionCompletionDTO(trip: true, pairFishing: true, gears: true),
            progress: CatchRecordProgressDTO(
                hasUnsubmittedChanges: false, numberOfSubmissions: 0,
                incompleteGearAssociationIds: [], currentIncompleteGearAssociationId: nil, allGearsComplete: true
            )
        )
    }

    private func makeSubmissionResponse(version: Int = 2) -> SubmissionResponseDTO {
        let json = Data("""
        {
          "id": "server-1", "catchRecordReference": "A12345-11112026-100000", "status": "SUBMITTED",
          "displayStatus": "Submitted", "version": \(version), "savedSection": null,
          "sectionCompletion": { "trip": true, "pairFishing": true, "gears": true },
          "progress": {
            "hasUnsubmittedChanges": false, "numberOfSubmissions": 1,
            "incompleteGearAssociationIds": [], "currentIncompleteGearAssociationId": null,
            "allGearsComplete": true
          },
          "submittedAt": "2026-11-11T10:00:00Z", "submittedBy": "user-1",
          "artifacts": []
        }
        """.utf8)
        // swiftlint:disable:next force_try
        return try! CatchRecordTransport.makeDecoder().decode(SubmissionResponseDTO.self, from: json)
    }

    private func makeRetrieveResponse(status: PersistedCatchRecordStatus, version: Int) -> RetrieveCatchRecordResponseDTO {
        let json = Data("""
        {
          "schemaVersion": 1, "id": "server-1", "catchRecordReference": "A12345-11112026-100000",
          "ownerUserId": "user-1", "status": "\(status.rawValue)", "version": \(version),
          "numberOfSubmissions": 0, "hasUnsubmittedChanges": false,
          "vessel": { "id": "A12345", "rssSnapshot": "A12345", "nameSnapshot": "ACHILLES", "externalMarkSnapshot": "A12345", "lengthOverallMetresSnapshot": null },
          "trip": { "startedAndFinishedToday": false, "dateStarted": "2026-11-11", "dateEnded": "2026-11-11",
            "departurePort": { "id": "p1", "codeSnapshot": "PLY", "nameSnapshot": "Plymouth" },
            "returnPort": { "id": "p1", "codeSnapshot": "PLY", "nameSnapshot": "Plymouth" } },
          "pairFishing": { "enabled": false, "pairVessel": null, "pairSkipperName": null },
          "gears": [], "speciesNotLanded": [], "artifacts": [],
          "createdAt": "2026-11-11T10:00:00Z", "createdBy": "user-1",
          "updatedAt": "2026-11-11T10:00:00Z", "updatedBy": "user-1",
          "submittedAt": null, "submittedBy": null, "completedAt": null, "completedBy": null,
          "displayStatus": "Draft", "sectionCompletion": { "trip": true, "pairFishing": true, "gears": true },
          "completedSections": [], "incompleteSections": [],
          "progress": { "hasUnsubmittedChanges": false, "numberOfSubmissions": 0, "incompleteGearAssociationIds": [], "currentIncompleteGearAssociationId": null, "allGearsComplete": true },
          "submissionEligible": true
        }
        """.utf8)
        // swiftlint:disable:next force_try
        return try! CatchRecordTransport.makeDecoder().decode(RetrieveCatchRecordResponseDTO.self, from: json)
    }

    /// A draft created in an earlier, incomplete attempt — confirmed against the Catch Recording
    /// Service's own source (`create-draft-catch-record.js`'s `buildNewDraft`) that this is the
    /// service's genuine initial-draft shape (`trip: {}`) before the trip section has ever been
    /// saved, not a malformed response. Used by
    /// `test_submitNow_whenRetrievedRecordHasAnEmptyTripSection_stillReconcilesAndRetries`.
    private func makeRetrieveResponseWithEmptyTripSection(status: PersistedCatchRecordStatus, version: Int) -> RetrieveCatchRecordResponseDTO {
        let json = Data("""
        {
          "schemaVersion": 1, "id": "server-1", "catchRecordReference": "A12345-11112026-100000",
          "ownerUserId": "user-1", "status": "\(status.rawValue)", "version": \(version),
          "numberOfSubmissions": 0, "hasUnsubmittedChanges": false,
          "vessel": { "id": "A12345", "rssSnapshot": "A12345", "nameSnapshot": "ACHILLES", "externalMarkSnapshot": "A12345", "lengthOverallMetresSnapshot": null },
          "trip": {},
          "pairFishing": { "enabled": false, "pairVessel": null, "pairSkipperName": null },
          "gears": [], "speciesNotLanded": [], "artifacts": [],
          "createdAt": "2026-11-11T10:00:00Z", "createdBy": "user-1",
          "updatedAt": "2026-11-11T10:00:00Z", "updatedBy": "user-1",
          "submittedAt": null, "submittedBy": null, "completedAt": null, "completedBy": null,
          "displayStatus": "Draft", "sectionCompletion": { "trip": false, "pairFishing": true, "gears": false },
          "completedSections": [], "incompleteSections": ["trip", "gears"],
          "progress": { "hasUnsubmittedChanges": false, "numberOfSubmissions": 0, "incompleteGearAssociationIds": [], "currentIncompleteGearAssociationId": null, "allGearsComplete": false },
          "submissionEligible": false
        }
        """.utf8)
        // swiftlint:disable:next force_try
        return try! CatchRecordTransport.makeDecoder().decode(RetrieveCatchRecordResponseDTO.self, from: json)
    }

    /// Records every call made to it and lets each call site configure what `createDraft`/
    /// `replaceCatchRecord`/`submit`/`retrieveCatchRecord` return or throw — the real
    /// `CatchRecordServicing` doubles (`StubCatchRecordService`/`FailingCatchRecordService`) can't
    /// vary their response per call, which `flushPending()`'s multi-record tests and the
    /// conflict-retry tests both need.
    private final class SpyCatchRecordService: CatchRecordServicing, @unchecked Sendable {
        var createDraftResult: Result<StandardSaveResponseDTO, Error> = .success(StandardSaveResponseDTO(
            id: "server-1", catchRecordReference: "ref", status: .draft, displayStatus: .draft, version: 1,
            savedSection: nil, sectionCompletion: SectionCompletionDTO(trip: false, pairFishing: false, gears: false),
            progress: CatchRecordProgressDTO(hasUnsubmittedChanges: false, numberOfSubmissions: 0, incompleteGearAssociationIds: [], currentIncompleteGearAssociationId: nil, allGearsComplete: false)
        ))
        var replaceResult: Result<StandardSaveResponseDTO, Error>?
        /// Consumed in order by `submit`, one entry per call; falls back to `submitResult` once
        /// exhausted — lets a conflict-retry test make the *first* `submit` throw `409` and the
        /// *second* (retried) call succeed.
        var submitResults: [Result<SubmissionResponseDTO, Error>] = []
        var submitResult: Result<SubmissionResponseDTO, Error>?
        var retrieveResult: Result<RetrieveCatchRecordResponseDTO, Error>?
        private(set) var createDraftCallCount = 0
        private(set) var replaceCallCount = 0
        private(set) var submitCallCount = 0
        private(set) var retrieveCallCount = 0
        private(set) var abandonDraftCallCount = 0
        private(set) var idempotencyKeysSeen: [String?] = []
        /// The `catchRecordReference` each `createDraft` call was made with, in call order — used
        /// to assert the coordinator never forwards a reference the Catch Recording Service is
        /// guaranteed to reject (see `CatchRecordSubmissionCoordinator.servicePatternCompatibleReference(_:)`).
        private(set) var catchRecordReferencesSeen: [String?] = []
        /// The `expectedVersion` each `submit` call was made with, in call order — used to assert
        /// the queue reuses `replaceCatchRecord`'s own returned version, never a stale one.
        private(set) var submitExpectedVersionsSeen: [Int] = []
        private(set) var replaceExpectedVersionsSeen: [Int] = []
        /// When set, `createDraft` suspends until the test calls `gate.open()` — simulates a
        /// slow/hanging network call so the timeout-race and single-flight tests can deterministically
        /// observe an attempt that is still in progress.
        var createDraftGate: AsyncGate?

        func listCatchRecords(limit _: Int? = nil, status _: PersistedCatchRecordStatus? = nil) async throws -> CatchRecordListResponseDTO {
            CatchRecordListResponseDTO(items: [], limit: 20, count: 0)
        }

        func createDraft(vesselId _: String, catchRecordReference: String?, idempotencyKey: String?) async throws -> StandardSaveResponseDTO {
            if let createDraftGate {
                await createDraftGate.wait()
            }
            createDraftCallCount += 1
            idempotencyKeysSeen.append(idempotencyKey)
            catchRecordReferencesSeen.append(catchRecordReference)
            return try createDraftResult.get()
        }

        func retrieveCatchRecord(catchRecordId _: String) async throws -> RetrieveCatchRecordResponseDTO {
            retrieveCallCount += 1
            guard let retrieveResult else { throw APIError.invalidConfiguration }
            return try retrieveResult.get()
        }

        func replaceCatchRecord(catchRecordId _: String, expectedVersion: Int, payload _: CompleteReplacementPayload) async throws -> StandardSaveResponseDTO {
            replaceCallCount += 1
            replaceExpectedVersionsSeen.append(expectedVersion)
            guard let replaceResult else { return try createDraftResult.get() }
            return try replaceResult.get()
        }

        func saveSection(catchRecordId _: String, expectedVersion _: Int, section _: SectionPatchPayload) async throws -> StandardSaveResponseDTO {
            try createDraftResult.get()
        }

        func abandonDraft(catchRecordId _: String, expectedVersion _: Int) async throws {
            abandonDraftCallCount += 1
        }

        func history(catchRecordId _: String, limit _: Int? = nil) async throws -> CatchRecordHistoryResponseDTO {
            throw APIError.invalidConfiguration
        }

        func submit(catchRecordId _: String, expectedVersion: Int, idempotencyKey: String?) async throws -> SubmissionResponseDTO {
            submitCallCount += 1
            idempotencyKeysSeen.append(idempotencyKey)
            submitExpectedVersionsSeen.append(expectedVersion)
            if !submitResults.isEmpty {
                return try submitResults.removeFirst().get()
            }
            guard let submitResult else { throw APIError.invalidConfiguration }
            return try submitResult.get()
        }

        func listSubmissions(catchRecordId _: String) async throws -> SubmissionsListResponseDTO {
            SubmissionsListResponseDTO(catchRecordId: "cr-1", count: 0, submissions: [])
        }

        func startEdit(catchRecordId _: String, expectedVersion _: Int, idempotencyKey _: String?) async throws -> StandardSaveResponseDTO {
            try createDraftResult.get()
        }

        func downloadSubmissionArtifact(catchRecordId _: String, submissionNumber _: Int, type _: CatchRecordArtifactType) async throws -> SubmissionArtifactDownload {
            .samplePDF
        }
    }

    private func makeSUT(
        service: SpyCatchRecordService = SpyCatchRecordService(),
        draftStore: CatchRecordDraftStoring = InMemoryCatchRecordDraftStore(),
        isOnline: @escaping () -> Bool = { true },
        logSink: NetworkLogSink = RecordingNetworkLogSink()
    ) -> CatchRecordSubmissionCoordinator {
        CatchRecordSubmissionCoordinator(
            service: service, draftStore: draftStore, vesselProvider: StubVesselProvider(),
            statisticalAreaResolver: StubStatisticalAreaReferenceResolver(), gearReferenceResolver: StubGearReferenceResolver(),
            speciesReferenceResolver: StubSpeciesReferenceResolver(),
            isOnline: isOnline, logSink: logSink
        )
    }

    // MARK: - Happy path

    func test_submitNow_whenOnlineAndBackendAccepts_returnsSubmitted_andMarksSucceeded() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let service = SpyCatchRecordService()
        service.createDraftResult = .success(makeSaveResponse())
        service.replaceResult = .success(makeSaveResponse(version: 1))
        service.submitResult = .success(makeSubmissionResponse(version: 2))
        let sut = makeSUT(service: service, draftStore: draftStore)
        let draft = makeDraft()
        await sut.enqueue(draft)

        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(outcome, .submitted(SubmissionReceiptLocator(catchRecordId: "server-1", submissionNumber: 1)))
        XCTAssertEqual(service.createDraftCallCount, 1)
        XCTAssertEqual(service.replaceCallCount, 1)
        XCTAssertEqual(service.submitCallCount, 1)
        let summaries = try await draftStore.allRecords()
        XCTAssertEqual(summaries.first?.displayStatus, .submitted)
    }

    /// Regression test for ADR-0028 addendum "Gear reference id fix, take two": a gear catch
    /// persisted with a **stale/wrong** `GearOption.referenceId` (e.g. a favourite saved before
    /// that fix shipped) must still submit successfully, because the coordinator resolves the
    /// gear's real reference id **fresh** from `gearReferenceResolver` at submission time and never
    /// trusts the persisted snapshot directly.
    func test_submitNow_whenGearHasAStalePersistedReferenceId_stillSucceeds_usingTheFreshlyResolvedId() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let service = SpyCatchRecordService()
        service.createDraftResult = .success(makeSaveResponse())
        service.replaceResult = .success(makeSaveResponse(version: 1))
        service.submitResult = .success(makeSubmissionResponse(version: 2))
        let sut = CatchRecordSubmissionCoordinator(
            service: service, draftStore: draftStore, vesselProvider: StubVesselProvider(),
            statisticalAreaResolver: StubStatisticalAreaReferenceResolver(), gearReferenceResolver: StubGearReferenceResolver(),
            speciesReferenceResolver: StubSpeciesReferenceResolver(),
            isOnline: { true }
        )
        let draft = makeDraft()
        draft.gearCatches[0].gear = GearOption(
            id: "seine-nets", name: "Seine nets", apiMetadata: .init(referenceId: "stale-wrong-id")
        )
        await sut.enqueue(draft)

        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(outcome, .submitted(SubmissionReceiptLocator(catchRecordId: "server-1", submissionNumber: 1)))
    }

    /// Regression test for ADR-0028 addendum "Species reference id fix": a species caught
    /// persisted with a **stale/fabricated** `SpeciesOption.id` (e.g. a favourite saved before the
    /// 2026-12 `AddSpeciesViewModel.selectedSpecies` fix, where `id` was fabricated as a copy of
    /// the display name) must still submit successfully, because the coordinator resolves the
    /// species' real reference id **fresh** from `speciesReferenceResolver` at submission time and
    /// never trusts the persisted snapshot directly. This is exactly the bug that caused a real
    /// `502 UPSTREAM_INVALID_RESPONSE` against the dev backend (see
    /// `docs/dev-handoff/2026-12-species-reference-id-fabrication-502.md`).
    func test_submitNow_whenSpeciesHasAStaleFabricatedId_stillSucceeds_usingTheFreshlyResolvedId() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let service = SpyCatchRecordService()
        service.createDraftResult = .success(makeSaveResponse())
        service.replaceResult = .success(makeSaveResponse(version: 1))
        service.submitResult = .success(makeSubmissionResponse(version: 2))
        let sut = CatchRecordSubmissionCoordinator(
            service: service, draftStore: draftStore, vesselProvider: StubVesselProvider(),
            statisticalAreaResolver: StubStatisticalAreaReferenceResolver(), gearReferenceResolver: StubGearReferenceResolver(),
            speciesReferenceResolver: StubSpeciesReferenceResolver(),
            isOnline: { true }
        )
        let draft = makeDraft()
        // Fabricated id = display name — exactly what `SpeciesOption.init(name:)` produced before
        // `AddSpeciesViewModel.selectedSpecies`'s 2026-12 fix.
        draft.gearCatches[0].speciesCaught = [
            SpeciesOption(id: "Atlantic cod (COD)", name: "Atlantic cod (COD)", weights: .init(aboveMinimumKg: "250"))
        ]
        await sut.enqueue(draft)

        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(outcome, .submitted(SubmissionReceiptLocator(catchRecordId: "server-1", submissionNumber: 1)))
        XCTAssertEqual(service.replaceCallCount, 1)
    }


    /// and persisted **before** the 2026-12 format change — the old `{RSS}-{DDMMYYYY}-{HHMMSS}`
    /// shape, e.g. `A12345-27072026-150815`, with no `GBR` prefix and a 4-digit year — must never
    /// reach `createDraft`, since the service is guaranteed to reject it with
    /// `400 INVALID_REQUEST` (ADR-0026). The service auto-generates its own canonical reference
    /// when the field is omitted (see
    /// `CatchRecordSubmissionCoordinator.servicePatternCompatibleReference(_:)`).
    func test_submitNow_whenLocalReferenceDoesNotMatchServicePattern_omitsItFromCreateDraft() async throws {
        let service = SpyCatchRecordService()
        service.createDraftResult = .success(makeSaveResponse())
        service.replaceResult = .success(makeSaveResponse(version: 1))
        service.submitResult = .success(makeSubmissionResponse(version: 2))
        let sut = makeSUT(service: service)
        let draft = makeDraft()
        draft.catchRecordReference = "A12345-27072026-150815"
        await sut.enqueue(draft)

        _ = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(service.catchRecordReferencesSeen, [nil], "a pre-amendment, non-matching local reference must never reach createDraft")
    }

    /// The standard case since the 2026-12 format change: `CatchRecordReferenceGenerator` always
    /// produces a reference matching the Catch Recording Service's required shape, so `createDraft`
    /// must forward it rather than discarding a perfectly valid, client-chosen reference.
    func test_submitNow_whenLocalReferenceMatchesServicePattern_forwardsItToCreateDraft() async throws {
        let service = SpyCatchRecordService()
        service.createDraftResult = .success(makeSaveResponse())
        service.replaceResult = .success(makeSaveResponse(version: 1))
        service.submitResult = .success(makeSubmissionResponse(version: 2))
        let sut = makeSUT(service: service)
        let draft = makeDraft()
        draft.catchRecordReference = "GBR-A12345-270726-150815"
        await sut.enqueue(draft)

        _ = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(service.catchRecordReferencesSeen, ["GBR-A12345-270726-150815"])
    }

    /// Regression test: `submit` must always carry the version `replaceCatchRecord` itself just
    /// returned (the service bumps the version on every successful write), never the version the
    /// queue happened to already hold before the replace — otherwise a backend that bumps the
    /// version on replace would make every submit a guaranteed `409` (ADR-0028 "Version handling").
    func test_submitNow_usesTheVersionReplaceCatchRecordReturns_forSubmit_notAStaleOne() async throws {
        let service = SpyCatchRecordService()
        service.createDraftResult = .success(makeSaveResponse(version: 1))
        service.replaceResult = .success(makeSaveResponse(version: 7)) // the service bumped it on replace
        service.submitResult = .success(makeSubmissionResponse(version: 8))
        let sut = makeSUT(service: service)
        let draft = makeDraft()
        await sut.enqueue(draft)

        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(outcome, .submitted(SubmissionReceiptLocator(catchRecordId: "server-1", submissionNumber: 1)))
        XCTAssertEqual(service.replaceExpectedVersionsSeen, [1])
        XCTAssertEqual(service.submitExpectedVersionsSeen, [7], "submit must use replace's returned version, not createDraft's")
    }

    /// `createDraft` reuses the stored per-cycle key as-is (the backend scopes draft creation as
    /// its own operation), but `submit`'s own key is **version-suffixed** (`ADR-0028` addendum
    /// "Safe retries against a real backend") — the backend rejects a key reused with a different
    /// `expectedVersion`, so a legitimate retry against a newly-resolved version needs its own key.
    func test_submitNow_derivesASeparateVersionSuffixedKey_forSubmit_fromTheStoredCreateKey() async throws {
        let service = SpyCatchRecordService()
        service.createDraftResult = .success(makeSaveResponse())
        service.replaceResult = .success(makeSaveResponse(version: 5))
        service.submitResult = .success(makeSubmissionResponse())
        let sut = makeSUT(service: service)
        let draft = makeDraft()
        await sut.enqueue(draft)

        _ = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(service.idempotencyKeysSeen.count, 2)
        let createKey = try XCTUnwrap(service.idempotencyKeysSeen[0])
        let submitKey = try XCTUnwrap(service.idempotencyKeysSeen[1])
        XCTAssertNotEqual(createKey, submitKey, "submit must not reuse create's bare key once a version is known")
        XCTAssertEqual(submitKey, "\(createKey):v5", "submit's key must be version-suffixed with the version it actually submits against")
    }

    func test_submitNow_whenAlreadyHasAServerID_doesNotCreateASecondDraft() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let service = SpyCatchRecordService()
        service.createDraftResult = .success(makeSaveResponse())
        service.replaceResult = .success(makeSaveResponse(version: 1))
        service.submitResult = .success(makeSubmissionResponse())
        let sut = makeSUT(service: service, draftStore: draftStore)
        let draft = makeDraft()
        await sut.enqueue(draft)
        _ = await sut.submitNow(localID: draft.localID, timeout: 5) // first attempt creates the server record

        // A second "Accept and submit" (an amendment re-submission) must reuse the existing server
        // record rather than creating a duplicate — and, per ADR-0028 addendum "Safe retries", must
        // first reconcile against the backend's live state rather than trusting the cached version.
        service.retrieveResult = .success(makeRetrieveResponse(status: .draft, version: 9))
        await sut.enqueue(draft)
        _ = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(service.createDraftCallCount, 1)
        XCTAssertEqual(service.retrieveCallCount, 1, "the retry must reconcile against the live server state before replacing")
        XCTAssertEqual(service.replaceCallCount, 2)
        XCTAssertEqual(service.replaceExpectedVersionsSeen.last, 9, "replace must use the live version, never a stale cached one")
        XCTAssertEqual(service.submitCallCount, 2)
        let summaries = try await draftStore.allRecords()
        XCTAssertEqual(summaries.first?.submissionCount, 2)
    }

    /// Regression test: a retry against a server record created by an earlier, incomplete attempt
    /// (trip section never saved) must still reconcile successfully — `resolveConflict`'s decode of
    /// the service's genuine `trip: {}` initial-draft shape must not throw, and the retry must
    /// proceed to replace/submit rather than failing permanently with `unknown_api_error`.
    func test_submitNow_whenRetrievedRecordHasAnEmptyTripSection_stillReconcilesAndRetries() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let service = SpyCatchRecordService()
        service.createDraftResult = .success(makeSaveResponse())
        service.replaceResult = .success(makeSaveResponse(version: 1))
        service.submitResult = .success(makeSubmissionResponse())
        let sut = makeSUT(service: service, draftStore: draftStore)
        let draft = makeDraft()
        await sut.enqueue(draft)
        _ = await sut.submitNow(localID: draft.localID, timeout: 5) // first attempt creates the server record

        service.retrieveResult = .success(makeRetrieveResponseWithEmptyTripSection(status: .draft, version: 9))
        await sut.enqueue(draft)
        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(outcome, .submitted(SubmissionReceiptLocator(catchRecordId: "server-1", submissionNumber: 1)))
        XCTAssertEqual(service.replaceExpectedVersionsSeen.last, 9, "replace must use the live version from the empty-trip retrieve response")
    }

    // MARK: - Vessel resolution (ADR-0024/ADR-0028 — real, API-sourced vessels)

    /// A draft persisted before `CatchRecordDraft.vesselSnapshot` existed only has a vessel
    /// **name** — the queue must resolve it via `vesselProvider` rather than failing the mapping.
    func test_submitNow_whenVesselHasOnlyAName_resolvesItViaTheVesselProvider() async throws {
        let service = SpyCatchRecordService()
        service.createDraftResult = .success(makeSaveResponse())
        service.replaceResult = .success(makeSaveResponse(version: 1))
        service.submitResult = .success(makeSubmissionResponse())
        let provider = StubVesselProvider(vessels: [VesselOption(id: "v-1", name: "ACHILLES", registrationNumber: "A12345")])
        let sut = CatchRecordSubmissionCoordinator(
            service: service, draftStore: InMemoryCatchRecordDraftStore(), vesselProvider: provider,
            statisticalAreaResolver: StubStatisticalAreaReferenceResolver(), gearReferenceResolver: StubGearReferenceResolver(),
            speciesReferenceResolver: StubSpeciesReferenceResolver(), isOnline: { true }
        )
        let draft = makeDraft()
        draft.vesselSnapshot = nil // simulate a pre-ADR-0028 draft: name only
        await sut.enqueue(draft)

        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(outcome, .submitted(SubmissionReceiptLocator(catchRecordId: "server-1", submissionNumber: 1)))
    }

    func test_submitNow_whenVesselCannotBeResolvedAtAll_failsPermanently() async throws {
        let sut = CatchRecordSubmissionCoordinator(
            service: SpyCatchRecordService(), draftStore: InMemoryCatchRecordDraftStore(),
            vesselProvider: StubVesselProvider(vessels: []), statisticalAreaResolver: StubStatisticalAreaReferenceResolver(),
            gearReferenceResolver: StubGearReferenceResolver(),
            speciesReferenceResolver: StubSpeciesReferenceResolver(),
            isOnline: { true }
        )
        let draft = makeDraft()
        draft.vesselSnapshot = nil
        await sut.enqueue(draft)

        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(outcome, .failedPermanently)
    }

    // MARK: - Offline

    func test_submitNow_whenOffline_returnsQueued_withoutCallingTheService() async throws {
        let service = SpyCatchRecordService()
        let sut = makeSUT(service: service, isOnline: { false })
        let draft = makeDraft()
        await sut.enqueue(draft)

        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(outcome, .queued)
        XCTAssertEqual(service.createDraftCallCount, 0)
    }

    // MARK: - Retryable failure stays queued (never surfaces as a permanent error)

    func test_submitNow_whenCreateDraftThrowsARetryableError_returnsQueued_andStaysQueued() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let service = SpyCatchRecordService()
        service.createDraftResult = .failure(APIError.offline)
        let sut = makeSUT(service: service, draftStore: draftStore)
        let draft = makeDraft()
        await sut.enqueue(draft)

        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(outcome, .queued)
        let pendingIDs = try await draftStore.pendingSubmissionLocalIDs()
        XCTAssertEqual(pendingIDs, [draft.localID])
    }

    /// A `403 Forbidden` (authenticated but not entitled — e.g. a missing app role/scope, see
    /// ADR-0024's reference-data token-sharing note) is never retried like a `401`: the token is
    /// valid, so retrying with the same token would fail identically forever. Reverted to Draft
    /// like any other genuine, non-transient permission failure.
    func test_submitNow_whenServiceThrowsForbidden_returnsFailedPermanently() async throws {
        let service = SpyCatchRecordService()
        service.createDraftResult = .failure(APIError.response(status: 403, details: nil))
        let sut = makeSUT(service: service)
        let draft = makeDraft()
        await sut.enqueue(draft)

        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(outcome, .failedPermanently)
    }

    /// Regression test for the bug where submitting always showed "Could not submit your catch
    /// record. Check your connection and try again" regardless of actual connectivity: whenever
    /// `BACKEND_BASE_URL` is not yet configured for a stage/build,
    /// `CatchRecordServicesFactory` substitutes `FailingCatchRecordService`, which throws
    /// `APIError.invalidConfiguration` from every call — a deployment/environment problem the user
    /// cannot fix, and nothing to do with their device's connectivity. This must be queued and
    /// retried automatically (`submissionSaved`, never the inline error), exactly like a genuinely
    /// offline device — never `.failedPermanently`.
    func test_submitNow_whenServiceIsNotConfigured_returnsQueued_neverFailedPermanently() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let service = SpyCatchRecordService()
        service.createDraftResult = .failure(APIError.invalidConfiguration)
        let sut = makeSUT(service: service, draftStore: draftStore, isOnline: { true })
        let draft = makeDraft()
        await sut.enqueue(draft)

        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(outcome, .queued)
        let pendingIDs = try await draftStore.pendingSubmissionLocalIDs()
        XCTAssertEqual(pendingIDs, [draft.localID])
    }

    /// `401 Unauthorized` (an expired/not-yet-ready sign-in session) is nothing the user can fix
    /// from this screen, so it must behave like "genuinely offline" — queued and retried once the
    /// app's normal session refresh restores a valid token — never reverted to Draft.
    func test_submitNow_whenServiceThrowsUnauthorized_returnsQueued_neverFailedPermanently() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let service = SpyCatchRecordService()
        service.createDraftResult = .failure(APIError.response(status: 401, details: nil))
        let sut = makeSUT(service: service, draftStore: draftStore)
        let draft = makeDraft()
        await sut.enqueue(draft)

        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(outcome, .queued)
        let pendingIDs = try await draftStore.pendingSubmissionLocalIDs()
        XCTAssertEqual(pendingIDs, [draft.localID])
    }

    // MARK: - Conflict (409) handling (ADR-0028 "Conflict handling")

    /// A `409` on `submit` is resolved by retrieving the record's current version and retrying
    /// once — succeeding when the retried `submit` is accepted.
    func test_submitNow_whenSubmitConflicts_retrievesCurrentVersion_andRetriesOnce() async throws {
        let service = SpyCatchRecordService()
        service.createDraftResult = .success(makeSaveResponse(version: 1))
        service.replaceResult = .success(makeSaveResponse(version: 2))
        service.submitResults = [
            .failure(APIError.response(status: 409, details: nil)),
            .success(makeSubmissionResponse(version: 4))
        ]
        service.retrieveResult = .success(makeRetrieveResponse(status: .draft, version: 3))
        let sut = makeSUT(service: service)
        let draft = makeDraft()
        await sut.enqueue(draft)

        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(outcome, .submitted(SubmissionReceiptLocator(catchRecordId: "server-1", submissionNumber: 1)))
        XCTAssertEqual(service.retrieveCallCount, 1)
        XCTAssertEqual(service.submitExpectedVersionsSeen, [2, 3], "the retry must use the freshly-retrieved version")
    }

    /// A `409` on `submit`, where the retrieved record already shows `SUBMITTED` (this device's
    /// *own* earlier response was lost in transit, not a genuine conflict with another session),
    /// resolves to `.submitted` without sending a second submit request.
    func test_submitNow_whenSubmitConflicts_andRecordIsAlreadySubmitted_resolvesAsSubmitted_withoutRetrying() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let service = SpyCatchRecordService()
        service.createDraftResult = .success(makeSaveResponse(version: 1))
        service.replaceResult = .success(makeSaveResponse(version: 2))
        service.submitResults = [.failure(APIError.response(status: 409, details: nil))]
        service.retrieveResult = .success(makeRetrieveResponse(status: .submitted, version: 3))
        let sut = makeSUT(service: service, draftStore: draftStore)
        let draft = makeDraft()
        await sut.enqueue(draft)

        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        // The retrieved record's `numberOfSubmissions` is 0 (the fixture's default) and carries no
        // `PDF_RECEIPT` artifact entry either, so no reliable receipt locator can be derived here —
        // the "Download PDF" button is correctly hidden for this edge case (see
        // `CatchRecordSubmissionCoordinator.makeReceiptLocator`).
        XCTAssertEqual(outcome, .submitted(nil))
        XCTAssertEqual(service.submitCallCount, 1, "no second submit once the backend already shows it as submitted")
        let summaries = try await draftStore.allRecords()
        XCTAssertEqual(summaries.first?.displayStatus, .submitted)
    }

    /// A conflict that persists past the single retry fails permanently (back to Draft), rather
    /// than looping forever.
    func test_submitNow_whenConflictPersistsPastTheRetry_failsPermanently() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let service = SpyCatchRecordService()
        service.createDraftResult = .success(makeSaveResponse(version: 1))
        service.replaceResult = .success(makeSaveResponse(version: 2))
        service.submitResults = [
            .failure(APIError.response(status: 409, details: nil)),
            .failure(APIError.response(status: 409, details: nil))
        ]
        service.retrieveResult = .success(makeRetrieveResponse(status: .draft, version: 3))
        let sut = makeSUT(service: service, draftStore: draftStore)
        let draft = makeDraft()
        await sut.enqueue(draft)

        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(outcome, .failedPermanently)
        let pendingIDs = try await draftStore.pendingSubmissionLocalIDs()
        XCTAssertTrue(pendingIDs.isEmpty)
    }

    // MARK: - Permanent failure reverts to Draft, never silently retried

    func test_submitNow_whenMappingFails_returnsFailedPermanently_andNoLongerQueued() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let sut = makeSUT(draftStore: draftStore)
        let draft = makeDraft(vessel: nil) // missing vessel -> CatchRecordMappingError.missingVessel
        await sut.enqueue(draft)

        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(outcome, .failedPermanently)
        let pendingIDs = try await draftStore.pendingSubmissionLocalIDs()
        XCTAssertTrue(pendingIDs.isEmpty)
    }

    func test_submitNow_whenServiceThrowsANonRetryableAPIError_returnsFailedPermanently() async throws {
        let service = SpyCatchRecordService()
        service.createDraftResult = .failure(APIError.invalidRequest(reason: "bad input"))
        let sut = makeSUT(service: service)
        let draft = makeDraft()
        await sut.enqueue(draft)

        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(outcome, .failedPermanently)
    }

    // MARK: - flushPending

    func test_flushPending_whenOffline_doesNothing() async throws {
        let service = SpyCatchRecordService()
        let sut = makeSUT(service: service, isOnline: { false })
        let draft = makeDraft()
        await sut.enqueue(draft)

        await sut.flushPending()

        XCTAssertEqual(service.createDraftCallCount, 0)
    }

    func test_flushPending_sendsEveryPendingRecord() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let service = SpyCatchRecordService()
        service.createDraftResult = .success(makeSaveResponse())
        service.replaceResult = .success(makeSaveResponse(version: 1))
        service.submitResult = .success(makeSubmissionResponse())
        let sut = makeSUT(service: service, draftStore: draftStore)
        let first = makeDraft()
        let second = makeDraft()
        await sut.enqueue(first)
        await sut.enqueue(second)

        await sut.flushPending()

        let pendingIDs = try await draftStore.pendingSubmissionLocalIDs()
        XCTAssertTrue(pendingIDs.isEmpty)
        XCTAssertEqual(service.submitCallCount, 2)
    }

    func test_flushPending_updatesLastFlushCompletedAt() async {
        let sut = makeSUT()
        XCTAssertEqual(sut.lastFlushCompletedAt, .distantPast)

        await sut.flushPending()

        XCTAssertGreaterThan(sut.lastFlushCompletedAt, .distantPast)
    }

    // MARK: - enqueue

    func test_enqueue_persistsTheDraft_asQueuedForSubmission() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let sut = makeSUT(draftStore: draftStore)
        let draft = makeDraft()

        await sut.enqueue(draft)

        let pendingIDs = try await draftStore.pendingSubmissionLocalIDs()
        XCTAssertEqual(pendingIDs, [draft.localID])
    }

    // MARK: - Error paths with no server-side correlate yet (defensive, never leave a record stuck)

    /// `loadDraft` returns `nil` for an id that was never enqueued/saved at all — a defensive path,
    /// since every real caller enqueues the draft (persisting it) before calling `submitNow`.
    func test_submitNow_whenNoLocalDraftExistsForTheID_returnsFailedPermanently() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let sut = makeSUT(draftStore: draftStore)

        let outcome = await sut.submitNow(localID: UUID(), timeout: 5)

        XCTAssertEqual(outcome, .failedPermanently)
    }

    /// `submissionProgress` returns `nil` whenever a draft was persisted via plain `save(_:)` rather
    /// than `enqueueForSubmission(_:)` (no idempotency key yet) — a defensive guard, since every real
    /// caller enqueues before attempting a submission.
    func test_submitNow_whenDraftWasNeverEnqueuedForSubmission_returnsFailedPermanently() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let sut = makeSUT(draftStore: draftStore)
        let draft = makeDraft()
        try await draftStore.save(draft) // persisted, but not enqueued — no idempotency key yet

        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(outcome, .failedPermanently)
    }

    // MARK: - Unexpected (non-`APIError`) submission failure still resolves definitively

    private struct UnexpectedError: Error {}

    func test_submitNow_whenServiceThrowsANonAPIError_returnsFailedPermanently() async throws {
        let service = SpyCatchRecordService()
        service.createDraftResult = .success(makeSaveResponse())
        service.replaceResult = .success(makeSaveResponse(version: 1))
        service.submitResult = .failure(UnexpectedError())
        let sut = makeSUT(service: service)
        let draft = makeDraft()
        await sut.enqueue(draft)

        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(outcome, .failedPermanently)
    }

    // MARK: - flushPending while already flushing (never drops a concurrently-requested flush)

    func test_flushPending_whenCalledWhileAlreadyFlushing_runsAgainOnceTheFirstRunCompletes() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let service = SpyCatchRecordService()
        service.createDraftResult = .success(makeSaveResponse())
        service.replaceResult = .success(makeSaveResponse(version: 1))
        service.submitResult = .success(makeSubmissionResponse())
        let sut = makeSUT(service: service, draftStore: draftStore)
        let first = makeDraft()
        await sut.enqueue(first)

        async let firstFlush: Void = sut.flushPending()
        // Requested while the first flush is still in-flight — must not be dropped on the floor.
        async let secondFlush: Void = sut.flushPending()
        _ = await (firstFlush, secondFlush)

        let pendingIDs = try await draftStore.pendingSubmissionLocalIDs()
        XCTAssertTrue(pendingIDs.isEmpty)
    }

    // MARK: - submitNow's timeout (ADR-0028 addendum "Safe retries against a real backend")

    /// The core timeout-race regression test: the original `withTaskGroup`-based race could not
    /// actually return early, because a task group cannot exit its scope until every child task —
    /// including the one awaiting the slow send — has completed. This asserts `submitNow` returns
    /// `.queued` promptly once its timeout elapses, **without** cancelling the underlying attempt.
    func test_submitNow_whenAttemptExceedsTimeout_returnsQueued_promptly_andTheAttemptLaterCompletes() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let service = SpyCatchRecordService()
        let gate = AsyncGate()
        service.createDraftGate = gate
        service.createDraftResult = .success(makeSaveResponse())
        service.replaceResult = .success(makeSaveResponse(version: 1))
        service.submitResult = .success(makeSubmissionResponse())
        let sut = makeSUT(service: service, draftStore: draftStore)
        let draft = makeDraft()
        await sut.enqueue(draft)

        let startedAt = Date()
        let outcome = await sut.submitNow(localID: draft.localID, timeout: 0.05)
        let elapsed = Date().timeIntervalSince(startedAt)

        XCTAssertEqual(outcome, .queued)
        XCTAssertLessThan(elapsed, 2.0, "submitNow must return once its timeout elapses, never block on the still-running send")

        // Let the blocked attempt finish; `flushPending` must *join* it (never start a duplicate),
        // and it must resolve to Submitted once it does.
        gate.open()
        await sut.flushPending()

        XCTAssertEqual(service.createDraftCallCount, 1, "only one createDraft call total — the timed-out attempt kept running, it was never abandoned or duplicated")
        let summaries = try await draftStore.allRecords()
        XCTAssertEqual(summaries.first?.displayStatus, .submitted)
    }

    // MARK: - Single-flight: never send the same record twice at once (ADR-0028 addendum)

    /// `flushPending` must join an attempt `submitNow` already has in flight for the same record,
    /// never start a second, duplicate one — asserted deterministically via `AsyncGate`'s
    /// `waitUntilEntered()` rather than a `Task.sleep`-based race (testing.instructions.md).
    func test_flushPending_whileSubmitNowIsAlreadySendingTheSameRecord_joinsIt_neverStartsASecondAttempt() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let service = SpyCatchRecordService()
        let gate = AsyncGate()
        service.createDraftGate = gate
        service.createDraftResult = .success(makeSaveResponse())
        service.replaceResult = .success(makeSaveResponse(version: 1))
        service.submitResult = .success(makeSubmissionResponse())
        let sut = makeSUT(service: service, draftStore: draftStore)
        let draft = makeDraft()
        await sut.enqueue(draft)

        async let submitNowOutcome = sut.submitNow(localID: draft.localID, timeout: 5)
        await gate.waitUntilEntered() // the submitNow attempt is now blocked inside createDraft
        async let flushTask: Void = sut.flushPending()

        gate.open()
        let (outcome, _) = await (submitNowOutcome, flushTask)

        XCTAssertEqual(outcome, .submitted(SubmissionReceiptLocator(catchRecordId: "server-1", submissionNumber: 1)))
        XCTAssertEqual(service.createDraftCallCount, 1, "flushPending must join the in-flight attempt, never start a second createDraft")
        XCTAssertEqual(service.submitCallCount, 1)
    }

    /// A record left in the `sending` queue state (e.g. the app was killed mid-attempt) must still
    /// be picked up by the next `flushPending()` — `pendingSubmissionLocalIDs()` already includes it
    /// (ADR-0028), this locks the behaviour in against the single-flight changes above.
    func test_flushPending_recoversARecordLeftInTheSendingState() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let service = SpyCatchRecordService()
        service.createDraftResult = .success(makeSaveResponse())
        service.replaceResult = .success(makeSaveResponse(version: 1))
        service.submitResult = .success(makeSubmissionResponse())
        let sut = makeSUT(service: service, draftStore: draftStore)
        let draft = makeDraft()
        await sut.enqueue(draft)
        try await draftStore.markSending(localID: draft.localID) // simulate the interrupted previous attempt

        await sut.flushPending()

        let summaries = try await draftStore.allRecords()
        XCTAssertEqual(summaries.first?.displayStatus, .submitted)
    }

    // MARK: - Drafts are local-only: a permanently-failed attempt abandons its server DRAFT (ADR-0028 addendum)

    func test_submitNow_whenPermanentFailureFollowsAnEarlierServerCreate_abandonsTheServerDraft_andClearsServerProgress() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let service = SpyCatchRecordService()
        service.createDraftResult = .success(makeSaveResponse(version: 1))
        // The server DRAFT is created successfully, but the attempt then fails permanently (e.g. an
        // unresolvable business-rule/validation failure) — the server-side DRAFT must not be left
        // behind, since drafts are local-only by design.
        service.replaceResult = .failure(APIError.invalidRequest(reason: "oversize payload"))
        let sut = makeSUT(service: service, draftStore: draftStore)
        let draft = makeDraft()
        await sut.enqueue(draft)

        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(outcome, .failedPermanently)
        XCTAssertEqual(service.abandonDraftCallCount, 1, "the server DRAFT this attempt created must be abandoned once reverted to Draft")

        // Re-enqueuing (as a later "Accept and submit" retry would) generates a fresh idempotency
        // key; the server identifiers recorded by the abandoned attempt must already be cleared,
        // so the next real attempt starts a genuinely fresh server DRAFT rather than reusing one
        // that no longer exists.
        await sut.enqueue(draft)
        let progress = try await draftStore.submissionProgress(localID: draft.localID)
        XCTAssertNil(progress?.serverID)
        XCTAssertNil(progress?.serverVersion)
    }

    /// The abandon call failing (e.g. the record was already abandoned, or its version moved) must
    /// never change the outcome the user sees — it is genuinely best-effort.
    func test_submitNow_whenAbandoningTheServerDraftFails_stillResolvesPermanently_withoutThrowing() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let service = SpyCatchRecordService()
        service.createDraftResult = .success(makeSaveResponse(version: 1))
        service.replaceResult = .failure(APIError.invalidRequest(reason: "oversize payload"))
        let sut = makeSUT(service: service, draftStore: draftStore)
        let draft = makeDraft()
        await sut.enqueue(draft)

        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(outcome, .failedPermanently)
        let pendingIDs = try await draftStore.pendingSubmissionLocalIDs()
        XCTAssertTrue(pendingIDs.isEmpty)
    }

    // MARK: - Safe retries against the live server state (ADR-0028 addendum)

    /// A retry of an earlier attempt cycle whose submit response was lost in transit (the backend
    /// actually accepted it) must resolve as submitted from the live-state check alone — never
    /// replaying `replaceCatchRecord` against an already-submitted record.
    func test_submitNow_retryOfAnEarlierCycle_whenBackendAlreadyShowsSubmitted_resolvesAsSubmitted_withoutReplaying() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let service = SpyCatchRecordService()
        service.createDraftResult = .success(makeSaveResponse(version: 1))
        service.replaceResult = .success(makeSaveResponse(version: 1))
        service.submitResult = .failure(APIError.offline) // first attempt: submit fails, stays queued
        let sut = makeSUT(service: service, draftStore: draftStore)
        let draft = makeDraft()
        await sut.enqueue(draft)
        _ = await sut.submitNow(localID: draft.localID, timeout: 5)

        service.retrieveResult = .success(makeRetrieveResponse(status: .submitted, version: 3))
        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(outcome, .submitted(nil))
        XCTAssertEqual(service.replaceCallCount, 1, "no replay of replace on the retry once the live state already shows submitted")
        let summaries = try await draftStore.allRecords()
        XCTAssertEqual(summaries.first?.displayStatus, .submitted)
    }

    // MARK: - IDEMPOTENCY_REQUEST_IN_PROGRESS (ADR-0028 addendum)

    /// A `409` whose decoded error code is `IDEMPOTENCY_REQUEST_IN_PROGRESS` (the backend is still
    /// processing an identical, already-in-flight request) must be treated as retryable — left
    /// queued — never consumed by the conflict-retry path or misclassified as permanent.
    func test_submitNow_whenSubmitReturnsIdempotencyRequestInProgress_returnsQueued_neverFailedPermanently() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let service = SpyCatchRecordService()
        service.createDraftResult = .success(makeSaveResponse(version: 1))
        service.replaceResult = .success(makeSaveResponse(version: 2))
        service.submitResult = .failure(APIError.response(
            status: 409,
            details: APIErrorDetails(code: "IDEMPOTENCY_REQUEST_IN_PROGRESS", traceId: nil, dataset: nil, retryable: nil)
        ))
        let sut = makeSUT(service: service, draftStore: draftStore)
        let draft = makeDraft()
        await sut.enqueue(draft)

        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(outcome, .queued)
        XCTAssertEqual(service.retrieveCallCount, 0, "must not attempt the conflict-retrieve-and-retry path for an in-progress request — simply stay queued")
        let pendingIDs = try await draftStore.pendingSubmissionLocalIDs()
        XCTAssertEqual(pendingIDs, [draft.localID])
    }

    // MARK: - Logging (DEFRA "must log errors" requirement — security.instructions.md)
    //
    // Every failure path in `attemptSubmission` must log a non-sensitive, machine-readable
    // diagnostic via `logSink` — the only way to tell a misconfigured/unreachable backend apart
    // from the device being genuinely offline (both resolve to `.queued`). These mirror the
    // outcome-level tests above one-for-one, asserting the logged `errorCode`/`retry` pair instead
    // of (or alongside) the returned `CatchRecordSubmissionOutcome`.

    func test_submitNow_whenNoLocalDraftExists_logsErrorCode_withRetryFalse() async throws {
        let logSink = RecordingNetworkLogSink()
        let sut = makeSUT(draftStore: InMemoryCatchRecordDraftStore(), logSink: logSink)

        _ = await sut.submitNow(localID: UUID(), timeout: 5)

        XCTAssertEqual(logSink.messages, ["Catch record submission failed: errorCode=missing_local_draft retry=false"])
    }

    func test_submitNow_whenMappingFails_logsTheMappingErrorCode_withRetryFalse() async throws {
        let logSink = RecordingNetworkLogSink()
        let sut = makeSUT(draftStore: InMemoryCatchRecordDraftStore(), logSink: logSink)
        let draft = makeDraft(vessel: nil) // missing vessel -> CatchRecordMappingError.missingVessel
        await sut.enqueue(draft)

        _ = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(logSink.messages.count, 1)
        XCTAssertTrue(logSink.messages[0].hasSuffix("retry=false"))
        XCTAssertFalse(logSink.messages[0].contains("missingVessel"), "the log must never carry the draft's own content")
    }

    /// Mirrors `test_submitNow_whenServiceIsNotConfigured_returnsQueued_neverFailedPermanently`:
    /// a misconfigured backend is logged with `retry=true` (queued, never failed permanently) and
    /// a stable, non-sensitive error code — never the draft's content or the local record id.
    func test_submitNow_whenServiceIsNotConfigured_logsErrorCode_withRetryTrue() async throws {
        let logSink = RecordingNetworkLogSink()
        let service = SpyCatchRecordService()
        service.createDraftResult = .failure(APIError.invalidConfiguration)
        let sut = makeSUT(service: service, logSink: logSink)
        let draft = makeDraft()
        await sut.enqueue(draft)

        _ = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(logSink.messages, ["Catch record submission failed: errorCode=catch_record_service_not_configured retry=true"])
    }

    /// Mirrors `test_submitNow_whenServiceThrowsUnauthorized_returnsQueued_neverFailedPermanently`:
    /// an expired/not-yet-ready session is logged with `retry=true`, exactly like "genuinely
    /// offline" and the not-configured case above.
    func test_submitNow_whenServiceThrowsUnauthorized_logsErrorCode_withRetryTrue() async throws {
        let logSink = RecordingNetworkLogSink()
        let service = SpyCatchRecordService()
        service.createDraftResult = .failure(APIError.response(status: 401, details: nil))
        let sut = makeSUT(service: service, logSink: logSink)
        let draft = makeDraft()
        await sut.enqueue(draft)

        _ = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(logSink.messages, ["Catch record submission failed: errorCode=submission_unauthorized retry=true detail=HTTP 401, no decodable error envelope"])
    }

    /// Mirrors `test_submitNow_whenServiceThrowsForbidden_returnsFailedPermanently`: a `403` is
    /// logged with its own stable error code (`submission_forbidden`, distinct from
    /// `submission_unauthorized`) and `retry=false`, so diagnostics can tell "no valid token" apart
    /// from "valid token, not entitled" (e.g. a missing app role/scope on the Entra side).
    func test_submitNow_whenServiceThrowsForbidden_logsSubmissionForbidden_withRetryFalse() async throws {
        let logSink = RecordingNetworkLogSink()
        let service = SpyCatchRecordService()
        service.createDraftResult = .failure(APIError.response(status: 403, details: nil))
        let sut = makeSUT(service: service, logSink: logSink)
        let draft = makeDraft()
        await sut.enqueue(draft)

        _ = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(logSink.messages, ["Catch record submission failed: errorCode=submission_forbidden retry=false detail=HTTP 403, no decodable error envelope"])
    }

    /// When the failing response carries the backend's own correlation id (see
    /// `CatchRecordErrorEnvelope.decodeDetails`), it must be included in the log line so the id can
    /// be quoted to the backend team — but never when the response had no decodable envelope at all
    /// (a gateway-level rejection, which still produces a useful log line without one).
    func test_submitNow_whenFailureCarriesATraceId_includesItInTheLogLine() async throws {
        let logSink = RecordingNetworkLogSink()
        let service = SpyCatchRecordService()
        service.createDraftResult = .failure(
            APIError.response(status: 403, details: APIErrorDetails(code: "forbidden", traceId: "abc-123", dataset: nil, retryable: false))
        )
        let sut = makeSUT(service: service, logSink: logSink)
        let draft = makeDraft()
        await sut.enqueue(draft)

        _ = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(logSink.messages, ["Catch record submission failed: errorCode=forbidden retry=false traceId=abc-123"])
    }

    /// Mirrors `test_submitNow_whenServiceThrowsANonRetryableAPIError_returnsFailedPermanently`: a
    /// genuinely non-retryable API error is logged with `retry=false`.
    func test_submitNow_whenServiceThrowsANonRetryableAPIError_logsErrorCode_withRetryFalse() async throws {
        let logSink = RecordingNetworkLogSink()
        let service = SpyCatchRecordService()
        service.createDraftResult = .failure(APIError.invalidRequest(reason: "bad input"))
        let sut = makeSUT(service: service, logSink: logSink)
        let draft = makeDraft()
        await sut.enqueue(draft)

        _ = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(logSink.messages, ["Catch record submission failed: errorCode=unknown_api_error retry=false detail=bad input"])
    }

    /// Mirrors `test_submitNow_whenServiceThrowsANonAPIError_returnsFailedPermanently`: a totally
    /// unexpected (non-`APIError`) failure still logs a stable fallback code, never silently.
    func test_submitNow_whenServiceThrowsANonAPIError_logsFallbackErrorCode_withRetryFalse() async throws {
        let logSink = RecordingNetworkLogSink()
        let service = SpyCatchRecordService()
        service.createDraftResult = .success(makeSaveResponse())
        service.replaceResult = .success(makeSaveResponse(version: 1))
        service.submitResult = .failure(UnexpectedError())
        let sut = makeSUT(service: service, logSink: logSink)
        let draft = makeDraft()
        await sut.enqueue(draft)

        _ = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(logSink.messages, ["Catch record submission failed: errorCode=submission_unknown_error retry=false"])
    }

    /// The happy path must never log a failure diagnostic.
    func test_submitNow_whenSubmissionSucceeds_logsNothing() async throws {
        let logSink = RecordingNetworkLogSink()
        let service = SpyCatchRecordService()
        service.createDraftResult = .success(makeSaveResponse())
        service.replaceResult = .success(makeSaveResponse(version: 1))
        service.submitResult = .success(makeSubmissionResponse(version: 2))
        let sut = makeSUT(service: service, logSink: logSink)
        let draft = makeDraft()
        await sut.enqueue(draft)

        _ = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertTrue(logSink.messages.isEmpty)
    }
}

/// Deterministic async gate used by `CatchRecordSubmissionCoordinatorTests` to simulate a
/// slow/hanging network call without a flaky `Task.sleep`-based race (testing.instructions.md
/// "avoid flaky timing"). `wait()` suspends until `open()` is called (or returns immediately if
/// already open); `waitUntilEntered()` lets a test deterministically sequence a second action
/// against a call that is already blocked inside `wait()`.
private final class AsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var hasEntered = false
    private var openContinuation: CheckedContinuation<Void, Never>?
    private var enteredContinuation: CheckedContinuation<Void, Never>?

    func wait() async {
        lock.lock()
        hasEntered = true
        let enteredContinuationToResume = enteredContinuation
        enteredContinuation = nil
        if isOpen {
            lock.unlock()
            enteredContinuationToResume?.resume()
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            openContinuation = continuation
            lock.unlock()
            enteredContinuationToResume?.resume()
        }
    }

    func waitUntilEntered() async {
        lock.lock()
        if hasEntered {
            lock.unlock()
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            enteredContinuation = continuation
            lock.unlock()
        }
    }

    func open() {
        lock.lock()
        isOpen = true
        let continuationToResume = openContinuation
        openContinuation = nil
        lock.unlock()
        continuationToResume?.resume()
    }
}


// MARK: - CatchRecordSubmissionQueuing doubles

/// Covers the always-queue (`StubCatchRecordSubmissionQueue`) and always-succeed
/// (`AlwaysSucceedingCatchRecordSubmissionQueue`) test/preview doubles — the safe fallbacks used
/// wherever no real `CatchRecordSubmissionCoordinator` has been injected (see their doc comments).
@MainActor
final class CatchRecordSubmissionQueueDoublesTests: XCTestCase {

    private func makeDraft() -> CatchRecordDraft {
        let draft = CatchRecordDraft()
        draft.vessel = "ACHILLES"
        return draft
    }

    // MARK: - StubCatchRecordSubmissionQueue

    func test_stubQueue_enqueue_persistsTheDraftAsQueued() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let sut = StubCatchRecordSubmissionQueue(draftStore: draftStore)
        let draft = makeDraft()

        await sut.enqueue(draft)

        let pendingIDs = try await draftStore.pendingSubmissionLocalIDs()
        XCTAssertEqual(pendingIDs, [draft.localID])
    }

    func test_stubQueue_submitNow_alwaysReturnsQueued_withoutMutatingState() async throws {
        let sut = StubCatchRecordSubmissionQueue()
        let outcome = await sut.submitNow(localID: UUID(), timeout: 5)
        XCTAssertEqual(outcome, .queued)
    }

    func test_stubQueue_flushPending_isANoOp() async {
        let sut = StubCatchRecordSubmissionQueue()
        await sut.flushPending() // should not throw or hang
    }

    // MARK: - AlwaysSucceedingCatchRecordSubmissionQueue

    func test_alwaysSucceedingQueue_enqueue_persistsTheDraftAsQueued() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let sut = AlwaysSucceedingCatchRecordSubmissionQueue(draftStore: draftStore)
        let draft = makeDraft()

        await sut.enqueue(draft)

        let pendingIDs = try await draftStore.pendingSubmissionLocalIDs()
        XCTAssertEqual(pendingIDs, [draft.localID])
    }

    func test_alwaysSucceedingQueue_submitNow_returnsSubmitted_andMarksTheDraftSucceeded() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let sut = AlwaysSucceedingCatchRecordSubmissionQueue(draftStore: draftStore)
        let draft = makeDraft()
        await sut.enqueue(draft)

        let outcome = await sut.submitNow(localID: draft.localID, timeout: 5)

        XCTAssertEqual(outcome, .submitted(.uiTestFixture))
        let records = try await draftStore.allRecords()
        XCTAssertEqual(records.first?.displayStatus, .submitted)
    }

    func test_alwaysSucceedingQueue_flushPending_isANoOp() async {
        let sut = AlwaysSucceedingCatchRecordSubmissionQueue()
        await sut.flushPending() // should not throw or hang
    }
}
