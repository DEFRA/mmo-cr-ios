import XCTest
@testable import record_catch

/// Used by the resume tests below that assert against `SelectVesselViewModel.placeholderReferenceNumber`
/// — has no vessels at all, so `DraftActionViewModel.resumeDraft()`'s
/// `generateReference(forVesselNamed:)` falls back to the placeholder rather than generating a
/// real, wall-clock-dependent reference (ADR-0026), keeping these assertions deterministic.
private struct NoRSSVesselProvider: VesselProviding {
    func vessels() async -> [VesselOption] { [] }
}

@MainActor
final class DraftActionViewModelTests: XCTestCase {

    private let row = record_catch.SubmissionRow(dateText: "20 Nov 2020", vesselName: "ACHILLES", status: .unsent, createdBy: "J.Smith")

    func test_initialState_hasNoSelectionAndNoError() {
        let sut = DraftActionViewModel(row: row, router: CatchRecordRouter())
        XCTAssertNil(sut.selection)
        XCTAssertNil(sut.errorKey)
        XCTAssertFalse(sut.showDeleteConfirmation)
    }

    func test_submit_withNoSelection_setsError_andDoesNotRoute() {
        let router = CatchRecordRouter()
        let sut = DraftActionViewModel(row: row, router: router)

        sut.submit()

        XCTAssertEqual(sut.errorKey, "catchRecord.draftAction.validation.none")
        XCTAssertTrue(router.path.isEmpty)
    }

    func test_submit_withDeleteSelected_showsConfirmation_doesNotRouteYet() {
        let router = CatchRecordRouter()
        let sut = DraftActionViewModel(row: row, router: router)
        sut.selection = .delete

        sut.submit()

        XCTAssertTrue(sut.showDeleteConfirmation)
        XCTAssertTrue(router.path.isEmpty)
    }

    func test_confirmDelete_dismissesDialog_andPopsToRoot() {
        let router = CatchRecordRouter()
        router.push(.selectVessel) // simulate non-empty stack
        let sut = DraftActionViewModel(row: row, router: router)
        sut.selection = .delete
        sut.submit()

        sut.confirmDelete()

        XCTAssertFalse(sut.showDeleteConfirmation)
        XCTAssertTrue(router.path.isEmpty)
    }

    func test_cancelDelete_dismissesDialog_selectionUnchanged_noRouting() {
        let router = CatchRecordRouter()
        let sut = DraftActionViewModel(row: row, router: router)
        sut.selection = .delete
        sut.submit()

        sut.cancelDelete()

        XCTAssertFalse(sut.showDeleteConfirmation)
        XCTAssertEqual(sut.selection, .delete)
        XCTAssertTrue(router.path.isEmpty)
    }

    func test_errorKey_beforeSubmit_isNilEvenWithoutSelection() {
        let sut = DraftActionViewModel(row: row, router: CatchRecordRouter())
        XCTAssertNil(sut.errorKey)
    }

    // MARK: - Resume (see ADR-0014 decision #5, amended — "Complete" resumes at the last
    // completed section, pre-filled)

    func test_resumeDraft_withNoLocalID_pushesSelectVessel_leavesDraftUntouched() async {
        let router = CatchRecordRouter()
        let draft = CatchRecordDraft()
        let sut = DraftActionViewModel(row: row, router: router, draft: draft) // row.localID is nil

        await sut.resumeDraft()

        XCTAssertEqual(router.path, [.selectVessel])
        XCTAssertNil(draft.vessel)
    }

    func test_resumeDraft_withPersistedDraft_atVesselCheckpoint_skipsStraightToTripStartedToday() async {
        let localID = UUID()
        let rowWithLocalID = record_catch.SubmissionRow(
            dateText: "—", vesselName: "—", status: .unsent, createdBy: "You", localID: localID
        )
        let seededDraft = CatchRecordDraft(localID: localID)
        seededDraft.vessel = "ACHILLES"
        seededDraft.departurePort = PortOption(name: "Hastings")
        let store = InMemoryCatchRecordDraftStore(seed: [localID: seededDraft.payload])

        let router = CatchRecordRouter()
        let sharedDraft = CatchRecordDraft()
        let sut = DraftActionViewModel(row: rowWithLocalID, router: router, draft: sharedDraft, draftStore: store, referenceGeneration: DraftReferenceGeneration(vesselProvider: NoRSSVesselProvider()))

        await sut.resumeDraft()

        XCTAssertEqual(sharedDraft.vessel, "ACHILLES")
        XCTAssertEqual(sharedDraft.departurePort, PortOption(name: "Hastings"))
        // The vessel is already captured, so vessel selection (a one-time step — see ADR-0013
        // amendment) is never re-shown; the journey resumes at the next screen instead.
        XCTAssertEqual(
            router.path,
            [.tripStartedToday(vessel: "ACHILLES", referenceNumber: SelectVesselViewModel.placeholderReferenceNumber)]
        )
    }

    /// Covers `generateReference(forVesselNamed:)`'s snapshot branch: a draft persisted with
    /// `vesselSnapshot` (ADR-0028) generates its reference directly from the snapshot's RSS
    /// number, never consulting `vesselProvider` at all — so even a provider with no matching
    /// vessel by name still produces a real (non-placeholder) reference.
    func test_resumeDraft_withVesselSnapshot_generatesReferenceFromSnapshot_withoutConsultingProvider() async {
        let localID = UUID()
        let rowWithLocalID = record_catch.SubmissionRow(
            dateText: "—", vesselName: "—", status: .unsent, createdBy: "You", localID: localID
        )
        let seededDraft = CatchRecordDraft(localID: localID)
        seededDraft.vessel = "ACHILLES"
        seededDraft.vesselSnapshot = VesselOption(id: "v-1", name: "ACHILLES", registrationNumber: "A12345")
        let store = InMemoryCatchRecordDraftStore(seed: [localID: seededDraft.payload])

        let router = CatchRecordRouter()
        let sharedDraft = CatchRecordDraft()
        // NoRSSVesselProvider has no vessels at all — if the snapshot were ignored, resolution
        // would fall back to a name lookup that fails, and the reference would stay nil.
        let sut = DraftActionViewModel(
            row: rowWithLocalID, router: router, draft: sharedDraft, draftStore: store,
            referenceGeneration: DraftReferenceGeneration(vesselProvider: NoRSSVesselProvider())
        )

        await sut.resumeDraft()

        XCTAssertNotNil(sharedDraft.catchRecordReference)
        XCTAssertNotEqual(sharedDraft.catchRecordReference, SelectVesselViewModel.placeholderReferenceNumber)
        XCTAssertTrue(sharedDraft.catchRecordReference?.hasPrefix("GBR-A12345-") ?? false)
    }

    func test_resumeDraft_withUnknownLocalID_startsBlank_stillPushesSelectVessel() async {
        let rowWithLocalID = record_catch.SubmissionRow(
            dateText: "—", vesselName: "—", status: .unsent, createdBy: "You", localID: UUID()
        )
        let router = CatchRecordRouter()
        let draft = CatchRecordDraft()
        let sut = DraftActionViewModel(row: rowWithLocalID, router: router, draft: draft, draftStore: InMemoryCatchRecordDraftStore())

        await sut.resumeDraft()

        XCTAssertNil(draft.vessel)
        XCTAssertEqual(router.path, [.selectVessel])
    }

    func test_resumeDraft_atTripDatesCheckpoint_withFavouritePorts_pushesSelectDeparturePort() async {
        let localID = UUID()
        let rowWithLocalID = record_catch.SubmissionRow(
            dateText: "—", vesselName: "—", status: .unsent, createdBy: "You", localID: localID
        )
        let seededDraft = CatchRecordDraft(localID: localID)
        seededDraft.vessel = "ACHILLES"
        seededDraft.advance(to: .tripDates)
        let store = InMemoryCatchRecordDraftStore(seed: [localID: seededDraft.payload])

        let router = CatchRecordRouter()
        let sut = DraftActionViewModel(
            row: rowWithLocalID,
            router: router,
            draft: CatchRecordDraft(),
            draftStore: store,
            resumeRouteProviders: DraftResumeRouteProviders(favouritePorts: StubFavouritePortsProvider(initialFavourites: [PortOption(name: "Hastings")])),
            referenceGeneration: DraftReferenceGeneration(vesselProvider: NoRSSVesselProvider())
        )

        await sut.resumeDraft()

        XCTAssertEqual(
            router.path,
            [.selectPort(phase: .departure, vessel: "ACHILLES", referenceNumber: SelectVesselViewModel.placeholderReferenceNumber)]
        )
    }

    func test_resumeDraft_atTripDatesCheckpoint_withNoFavouritePorts_pushesAddPort() async {
        let localID = UUID()
        let rowWithLocalID = record_catch.SubmissionRow(
            dateText: "—", vesselName: "—", status: .unsent, createdBy: "You", localID: localID
        )
        let seededDraft = CatchRecordDraft(localID: localID)
        seededDraft.vessel = "ACHILLES"
        seededDraft.advance(to: .tripDates)
        let store = InMemoryCatchRecordDraftStore(seed: [localID: seededDraft.payload])

        let router = CatchRecordRouter()
        let sut = DraftActionViewModel(
            row: rowWithLocalID,
            router: router,
            draft: CatchRecordDraft(),
            draftStore: store,
            resumeRouteProviders: DraftResumeRouteProviders(favouritePorts: StubFavouritePortsProvider(initialFavourites: [])),
            referenceGeneration: DraftReferenceGeneration(vesselProvider: NoRSSVesselProvider())
        )

        await sut.resumeDraft()

        XCTAssertEqual(
            router.path,
            [.addPort(vessel: "ACHILLES", referenceNumber: SelectVesselViewModel.placeholderReferenceNumber, returnPhase: nil)]
        )
    }

    func test_resumeDraft_atPortsCheckpoint_withFavouriteGears_pushesSelectGear() async {
        let localID = UUID()
        let rowWithLocalID = record_catch.SubmissionRow(
            dateText: "—", vesselName: "—", status: .unsent, createdBy: "You", localID: localID
        )
        let seededDraft = CatchRecordDraft(localID: localID)
        seededDraft.vessel = "ACHILLES"
        seededDraft.advance(to: .ports)
        let store = InMemoryCatchRecordDraftStore(seed: [localID: seededDraft.payload])

        let router = CatchRecordRouter()
        let sut = DraftActionViewModel(
            row: rowWithLocalID,
            router: router,
            draft: CatchRecordDraft(),
            draftStore: store,
            resumeRouteProviders: DraftResumeRouteProviders(favouriteGears: StubFavouriteGearProvider(initialFavourites: [.seineNets])),
            referenceGeneration: DraftReferenceGeneration(vesselProvider: NoRSSVesselProvider())
        )

        await sut.resumeDraft()

        XCTAssertEqual(
            router.path,
            [.selectGear(vessel: "ACHILLES", referenceNumber: SelectVesselViewModel.placeholderReferenceNumber)]
        )
    }

    func test_resumeDraft_atGearCheckpoint_pushesLandingStorage() async {
        let localID = UUID()
        let rowWithLocalID = record_catch.SubmissionRow(
            dateText: "—", vesselName: "—", status: .unsent, createdBy: "You", localID: localID
        )
        let seededDraft = CatchRecordDraft(localID: localID)
        seededDraft.vessel = "ACHILLES"
        seededDraft.advance(to: .gear)
        let store = InMemoryCatchRecordDraftStore(seed: [localID: seededDraft.payload])

        let router = CatchRecordRouter()
        let sut = DraftActionViewModel(row: rowWithLocalID, router: router, draft: CatchRecordDraft(), draftStore: store, referenceGeneration: DraftReferenceGeneration(vesselProvider: NoRSSVesselProvider()))

        await sut.resumeDraft()

        XCTAssertEqual(router.path, [.landingStorage(referenceNumber: SelectVesselViewModel.placeholderReferenceNumber)])
    }

    func test_resumeDraft_atLandingStorageCheckpoint_pushesCheckYourAnswers() async {
        let localID = UUID()
        let rowWithLocalID = record_catch.SubmissionRow(
            dateText: "—", vesselName: "—", status: .unsent, createdBy: "You", localID: localID
        )
        let seededDraft = CatchRecordDraft(localID: localID)
        seededDraft.vessel = "ACHILLES"
        seededDraft.advance(to: .landingStorage)
        let store = InMemoryCatchRecordDraftStore(seed: [localID: seededDraft.payload])

        let router = CatchRecordRouter()
        let sut = DraftActionViewModel(row: rowWithLocalID, router: router, draft: CatchRecordDraft(), draftStore: store, referenceGeneration: DraftReferenceGeneration(vesselProvider: NoRSSVesselProvider()))

        await sut.resumeDraft()

        XCTAssertEqual(router.path, [.checkYourAnswers(referenceNumber: SelectVesselViewModel.placeholderReferenceNumber)])
    }

    func test_resumeDraft_atCheckYourAnswersCheckpoint_pushesCheckYourAnswers() async {
        let localID = UUID()
        let rowWithLocalID = record_catch.SubmissionRow(
            dateText: "—", vesselName: "—", status: .unsent, createdBy: "You", localID: localID
        )
        let seededDraft = CatchRecordDraft(localID: localID)
        seededDraft.vessel = "ACHILLES"
        seededDraft.advance(to: .checkYourAnswers)
        let store = InMemoryCatchRecordDraftStore(seed: [localID: seededDraft.payload])

        let router = CatchRecordRouter()
        let sut = DraftActionViewModel(row: rowWithLocalID, router: router, draft: CatchRecordDraft(), draftStore: store, referenceGeneration: DraftReferenceGeneration(vesselProvider: NoRSSVesselProvider()))

        await sut.resumeDraft()

        XCTAssertEqual(router.path, [.checkYourAnswers(referenceNumber: SelectVesselViewModel.placeholderReferenceNumber)])
    }

    // MARK: - Delete removes the persisted draft (see ADR-0014)

    func test_confirmDelete_withLocalID_removesPersistedDraft() async {
        let localID = UUID()
        let rowWithLocalID = record_catch.SubmissionRow(
            dateText: "—", vesselName: "—", status: .unsent, createdBy: "You", localID: localID
        )
        let store = InMemoryCatchRecordDraftStore(seed: [localID: CatchRecordDraft(localID: localID).payload])
        let router = CatchRecordRouter()
        let sut = DraftActionViewModel(row: rowWithLocalID, router: router, draftStore: store)
        sut.selection = .delete
        sut.submit()

        sut.confirmDelete()
        // Allow the fire-and-forget deletion Task to run.
        try? await Task.sleep(nanoseconds: 10_000_000)

        let remaining = try? await store.loadDraft(localID: localID)
        XCTAssertNil(remaining)
    }
}
