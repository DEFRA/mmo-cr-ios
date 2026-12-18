import XCTest
@testable import record_catch

@MainActor
final class RecordsRepositoryTests: XCTestCase {

    private let now = Date()

    // MARK: - Pure merge/ordering

    func test_merge_ordersEveryRowNewestFirstBySortDate() {
        let older = record_catch.SubmissionRow(dateText: "1 Jan 2020", vesselName: "ACHILLES", status: .submitted, createdBy: "J.Smith", sortDate: now.addingTimeInterval(-1_000))
        let newer = record_catch.SubmissionRow(dateText: "2 Jan 2020", vesselName: "ACHILLES", status: .unsent, createdBy: "You", sortDate: now)

        let merged = RecordsMerging.merge(draftRows: [older], serverRows: [newer])

        XCTAssertEqual(merged.map(\.dateText), ["2 Jan 2020", "1 Jan 2020"])
    }

    func test_merge_withNoRows_returnsEmpty() {
        XCTAssertTrue(RecordsMerging.merge(draftRows: [], serverRows: []).isEmpty)
    }

    // MARK: - Tiered ordering for undated rows (bug fix: an undated draft must not jump above
    // older *dated* records just because it was edited most recently — see
    // `RecordsMerging.merge(draftRows:serverRows:)`'s doc comment).

    func test_merge_sortsEveryUndatedRow_beforeEveryDatedRow_regardlessOfEditOrEntryOrder() {
        let datedOld = record_catch.SubmissionRow(dateText: "1 Jan 2020", vesselName: "ACHILLES", status: .submitted, createdBy: "You", sortDate: now.addingTimeInterval(-1_000_000))
        let datedNew = record_catch.SubmissionRow(dateText: "2 Jan 2026", vesselName: "ACHILLES", status: .unsent, createdBy: "You", sortDate: now)
        // Undated row's sortDate (lastEditedAt) is *older* than both dated rows above — if the
        // bug were still present, this would sort last, not first.
        let undated = record_catch.SubmissionRow(
            dateText: RecordsMerging.placeholder,
            vesselName: "SEA SPRAY",
            status: .unsent,
            createdBy: "You",
            sortDate: now.addingTimeInterval(-2_000_000),
            isDateNotEntered: true
        )

        let merged = RecordsMerging.merge(draftRows: [datedOld, undated], serverRows: [datedNew])

        XCTAssertEqual(merged.map(\.vesselName), ["SEA SPRAY", "ACHILLES", "ACHILLES"])
        XCTAssertEqual(merged.map(\.dateText), [RecordsMerging.placeholder, "2 Jan 2026", "1 Jan 2020"])
    }

    func test_merge_ordersMultipleUndatedRows_newestEditedFirst_withinTheUndatedGroup() {
        let olderUndated = record_catch.SubmissionRow(dateText: RecordsMerging.placeholder, vesselName: "OLDER", status: .unsent, createdBy: "You", sortDate: now.addingTimeInterval(-1_000), isDateNotEntered: true)
        let newerUndated = record_catch.SubmissionRow(dateText: RecordsMerging.placeholder, vesselName: "NEWER", status: .unsent, createdBy: "You", sortDate: now, isDateNotEntered: true)

        let merged = RecordsMerging.merge(draftRows: [olderUndated, newerUndated], serverRows: [])

        XCTAssertEqual(merged.map(\.vesselName), ["NEWER", "OLDER"])
    }

    // MARK: - Row factory (placeholders for uncaptured fields — ADR-0015 decision #6)

    func test_row_forSummaryWithEveryFieldCaptured_rendersRealValues() {
        let localID = UUID()
        let tripEndDate = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2020, month: 11, day: 20))!
        let summary = UnsentDraftSummary(localID: localID, vessel: "ACHILLES", tripEndDate: tripEndDate, lastEditedAt: now)

        let row = RecordsMerging.row(for: summary)

        XCTAssertEqual(row.vesselName, "ACHILLES")
        XCTAssertEqual(row.dateText, "20 Nov 2020")
        XCTAssertEqual(row.status, .unsent)
        XCTAssertEqual(row.localID, localID)
        XCTAssertFalse(row.isDateNotEntered)
    }

    func test_row_forSummaryWithNoCapturedFields_rendersPlaceholders() {
        let summary = UnsentDraftSummary(localID: UUID(), vessel: nil, tripEndDate: nil, lastEditedAt: now)

        let row = RecordsMerging.row(for: summary)

        XCTAssertEqual(row.vesselName, RecordsMerging.placeholder)
        XCTAssertEqual(row.dateText, RecordsMerging.placeholder)
        XCTAssertEqual(row.createdBy, RecordsMerging.localCreatedByPlaceholder)
        // The Trip end date link must not render this bare dash directly (see
        // `SubmissionTableRow.dateLinkText`) — `isDateNotEntered` is how the view layer knows to
        // substitute a meaningful, localized "Not entered" label instead.
        XCTAssertTrue(row.isDateNotEntered)
    }

    // A submitted local draft is retained (not deleted — see `CheckYourAnswersViewModel` and
    // ADR-0014/0015 amendment) and must keep showing on Home, now as `.submitted` with its
    // already-captured date, and with no `localID` (it is no longer resumable/deletable via
    // `DraftActionView` — see `CatchRecordRouting.entryRoute(for:)`).
    func test_row_forASubmittedSummary_rendersSubmittedStatus_withNoResumableLocalID() {
        let localID = UUID()
        let tripEndDate = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 7, day: 27))!
        let summary = UnsentDraftSummary(
            localID: localID,
            vessel: "ACHILLES",
            tripEndDate: tripEndDate,
            lastEditedAt: now,
            isSubmitted: true
        )

        let row = RecordsMerging.row(for: summary)

        XCTAssertEqual(row.vesselName, "ACHILLES")
        XCTAssertEqual(row.dateText, "27 Jul 2026")
        XCTAssertEqual(row.status, .submitted)
        XCTAssertNil(row.localID)
    }

    // MARK: - End-to-end via the repository

    func test_records_mergesLocalDraftsAndServerRecords() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let draft = CatchRecordDraft()
        draft.vessel = "ACHILLES"
        try await draftStore.save(draft)

        let repository = MergingRecordsRepository(draftStore: draftStore, serverRecords: StubServerRecordsProvider())

        let rows = try await repository.records()

        // `StubServerRecordsProvider` returns no fixtures (there is no real backend yet — see
        // ADR-0015), so the merged list is exactly the real local Unsent draft: no placeholder
        // submitted/amended/late rows.
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows.contains { $0.status == .unsent && $0.vesselName == "ACHILLES" })
    }

    func test_records_withNoLocalDrafts_returnsOnlyServerRecords() async throws {
        let repository = MergingRecordsRepository(draftStore: InMemoryCatchRecordDraftStore(), serverRecords: StubServerRecordsProvider())

        let rows = try await repository.records()

        // No local drafts and no server records yet (stub returns none) → empty list, which
        // `HomeViewModel` surfaces as its explicit Empty state.
        XCTAssertTrue(rows.isEmpty)
    }

    // Regression test for the bug where a completed/submitted catch record vanished from Home: it
    // was deleted locally on successful submission and the (stub) server never returns it either
    // (see ADR-0014/0015 amendment, `CheckYourAnswersViewModel.submit(isOnline:)`).
    func test_records_includesASubmittedLocalDraft_withSubmittedStatus_soItDoesNotVanishFromHome() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let draft = CatchRecordDraft()
        draft.vessel = "ACHILLES"
        draft.returnDate = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 7, day: 27))!
        try await draftStore.save(draft)
        try await draftStore.markSubmitted(localID: draft.localID)

        let repository = MergingRecordsRepository(draftStore: draftStore, serverRecords: StubServerRecordsProvider())

        let rows = try await repository.records()

        XCTAssertEqual(rows.count, 1)
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.status, .submitted)
        XCTAssertEqual(row.vesselName, "ACHILLES")
        XCTAssertEqual(row.dateText, "27 Jul 2026")
    }

    // MARK: - Server-origin row (ADR-0015 "real server records" amendment) — AC2/AC5

    private func makeListingItem(
        id: String = "server-1",
        status: PersistedCatchRecordStatus = .submitted,
        displayStatus: DisplayCatchRecordStatus = .submitted,
        vesselName: String? = "ACHILLES",
        dateEnded: String? = "2026-07-27",
        updatedAt: Date = Date()
    ) -> CatchRecordListingItemDTO {
        CatchRecordListingItemDTO(
            id: id,
            catchRecordReference: "CR-1",
            status: status,
            displayStatus: displayStatus,
            version: 1,
            vessel: CatchRecordListingVesselDTO(nameSnapshot: vesselName, rssSnapshot: nil),
            trip: CatchRecordListingTripDTO(dateStarted: "2026-07-20", dateEnded: dateEnded),
            createdAt: updatedAt,
            updatedAt: updatedAt,
            submittedAt: updatedAt,
            completedAt: nil,
            progress: CatchRecordListingProgressDTO(allGearsComplete: true)
        )
    }

    // AC2: a record that exists only on the backend (never created/queued from this device) must
    // still surface as Submitted on Home, not vanish just because no local SwiftData row exists.
    func test_row_forListingItem_submitted_rendersSubmittedStatus_withNoLocalID() {
        let item = makeListingItem(displayStatus: .submitted)

        let row = RecordsMerging.row(for: item)

        XCTAssertEqual(row.status, .submitted)
        XCTAssertEqual(row.vesselName, "ACHILLES")
        XCTAssertEqual(row.dateText, "27 Jul 2026")
        XCTAssertEqual(row.createdBy, RecordsMerging.localCreatedByPlaceholder)
        XCTAssertEqual(row.serverID, "server-1")
        XCTAssertNil(row.localID)
        XCTAssertFalse(row.isDateNotEntered)
    }

    // AC5: the backend's own computed `displayStatus` already reflects Amended — trust it
    // directly, since a server-origin row has no local `submissionCount` to re-derive it from.
    func test_row_forListingItem_amended_rendersAmendedStatus() {
        let item = makeListingItem(displayStatus: .amended)

        let row = RecordsMerging.row(for: item)

        XCTAssertEqual(row.status, .amended)
    }

    func test_row_forListingItem_withMissingVesselAndDate_rendersPlaceholders() {
        let item = makeListingItem(vesselName: nil, dateEnded: nil)

        let row = RecordsMerging.row(for: item)

        XCTAssertEqual(row.vesselName, RecordsMerging.placeholder)
        XCTAssertEqual(row.dateText, RecordsMerging.placeholder)
        XCTAssertTrue(row.isDateNotEntered)
    }

    // "No duplicate IDs shown": a record submitted from *this* device is both a local row (with
    // live queue state) and, once accepted, an entry in the backend's own listing — the server
    // row must be dropped, not rendered twice.
    func test_merge_dropsServerRow_whenALocalRowAlreadyReportsTheSameServerID() {
        let localRow = record_catch.SubmissionRow(dateText: "27 Jul 2026", vesselName: "ACHILLES", status: .submitted, createdBy: "You", serverID: "server-1")
        let serverRow = record_catch.SubmissionRow(dateText: "27 Jul 2026", vesselName: "ACHILLES", status: .submitted, createdBy: "You", serverID: "server-1")

        let merged = RecordsMerging.merge(draftRows: [localRow], serverRows: [serverRow])

        XCTAssertEqual(merged.count, 1)
    }

    // A server-only record (no local counterpart) must still appear.
    func test_merge_keepsServerRow_whenNoLocalRowSharesItsServerID() {
        let serverRow = record_catch.SubmissionRow(dateText: "27 Jul 2026", vesselName: "ACHILLES", status: .submitted, createdBy: "You", serverID: "server-1")

        let merged = RecordsMerging.merge(draftRows: [], serverRows: [serverRow])

        XCTAssertEqual(merged.count, 1)
    }

    // MARK: - RemoteServerRecordsProvider

    func test_remoteServerRecordsProvider_mapsEveryListingItemToARow() async throws {
        let response = CatchRecordListResponseDTO(items: [makeListingItem(id: "server-1"), makeListingItem(id: "server-2")], limit: 100, count: 2)
        let service = StubCatchRecordService(listResponse: response)
        let provider = RemoteServerRecordsProvider(service: service)

        let rows = try await provider.serverRecords()

        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(Set(rows.compactMap(\.serverID)), ["server-1", "server-2"])
    }

    // `listCatchRecords` must be called unfiltered (every status), per "fetch all" — a `DRAFT`
    // the backend holds but this device has no local copy of must still surface, never be hidden
    // by an over-eager `status` filter.
    func test_remoteServerRecordsProvider_requestsEveryStatus_withNoFilter() async throws {
        var capturedStatus: PersistedCatchRecordStatus??
        let service = CapturingCatchRecordService { _, status in
            capturedStatus = status
            return CatchRecordListResponseDTO(items: [], limit: 100, count: 0)
        }
        let provider = RemoteServerRecordsProvider(service: service)

        _ = try await provider.serverRecords()

        XCTAssertEqual(capturedStatus, .some(.none))
    }

    // Offline-first: a failed backend listing must never prevent local drafts from showing — the
    // repository already swallows this via `try?`, so the provider itself is free to simply
    // propagate `APIError` and let the repository degrade it to an empty contribution.
    func test_remoteServerRecordsProvider_propagatesFailure_forTheRepositoryToSwallow() async {
        let service = StubCatchRecordService(error: .response(status: 503, details: nil))
        let provider = RemoteServerRecordsProvider(service: service)

        await XCTAssertThrowsErrorAsync(try await provider.serverRecords())
    }

    // End-to-end: a record only known to the backend (e.g. a reinstalled app, or a different
    // device) still appears on Home via the real provider, merged with local drafts.
    func test_records_mergesRealServerRecords_withLocalDrafts() async throws {
        let draftStore = InMemoryCatchRecordDraftStore()
        let draft = CatchRecordDraft()
        draft.vessel = "MARY ROSE"
        try await draftStore.save(draft)

        let response = CatchRecordListResponseDTO(items: [makeListingItem(id: "server-1", displayStatus: .amended)], limit: 100, count: 1)
        let repository = MergingRecordsRepository(
            draftStore: draftStore,
            serverRecords: RemoteServerRecordsProvider(service: StubCatchRecordService(listResponse: response))
        )

        let rows = try await repository.records()

        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.contains { $0.status == .unsent && $0.vesselName == "MARY ROSE" })
        XCTAssertTrue(rows.contains { $0.status == .amended && $0.serverID == "server-1" })
    }
}

/// Minimal `CatchRecordServicing` test double that captures `listCatchRecords`'s arguments —
/// `StubCatchRecordService` only configures its *response*, not an assertion hook on the request
/// itself, so this lives alongside it purely for `test_remoteServerRecordsProvider_requestsEveryStatus_withNoFilter`.
nonisolated struct CapturingCatchRecordService: CatchRecordServicing {
    let onListCatchRecords: @Sendable (Int?, PersistedCatchRecordStatus?) -> CatchRecordListResponseDTO

    func listCatchRecords(limit: Int?, status: PersistedCatchRecordStatus?) async throws -> CatchRecordListResponseDTO {
        onListCatchRecords(limit, status)
    }

    func createDraft(vesselId: String, catchRecordReference: String?, idempotencyKey: String?) async throws -> StandardSaveResponseDTO {
        fatalError("not used by this test")
    }

    func retrieveCatchRecord(catchRecordId: String) async throws -> RetrieveCatchRecordResponseDTO {
        fatalError("not used by this test")
    }

    func replaceCatchRecord(catchRecordId: String, expectedVersion: Int, payload: CompleteReplacementPayload) async throws -> StandardSaveResponseDTO {
        fatalError("not used by this test")
    }

    func saveSection(catchRecordId: String, expectedVersion: Int, section: SectionPatchPayload) async throws -> StandardSaveResponseDTO {
        fatalError("not used by this test")
    }

    func abandonDraft(catchRecordId: String, expectedVersion: Int) async throws {
        fatalError("not used by this test")
    }

    func history(catchRecordId: String, limit: Int?) async throws -> CatchRecordHistoryResponseDTO {
        fatalError("not used by this test")
    }

    func submit(catchRecordId: String, expectedVersion: Int, idempotencyKey: String?) async throws -> SubmissionResponseDTO {
        fatalError("not used by this test")
    }

    func listSubmissions(catchRecordId: String) async throws -> SubmissionsListResponseDTO {
        fatalError("not used by this test")
    }

    func startEdit(catchRecordId: String, expectedVersion: Int, idempotencyKey: String?) async throws -> StandardSaveResponseDTO {
        fatalError("not used by this test")
    }

    func downloadSubmissionArtifact(catchRecordId: String, submissionNumber: Int, type: CatchRecordArtifactType) async throws -> SubmissionArtifactDownload {
        fatalError("not used by this test")
    }
}
