import Foundation

/// Supplies the signed-in user's own backend-held records (Draft/Submitted/Amended — see
/// `CatchRecordServicing.listCatchRecords`) for Home's "All Records" dashboard.
///
/// API-shaped seam, mirroring `FavouritePortsProviding`/`CatchRecordSubmissionServicing` (see
/// ADR-0004/0015): `RemoteServerRecordsProvider` is the real, network-backed implementation
/// (ADR-0015 "real server records" amendment); `StubServerRecordsProvider` remains the safe,
/// always-succeeding default for previews and `-uiTest*` launches, which never depend on live
/// network access.
nonisolated protocol ServerRecordsProviding: Sendable {
    /// Every server-held record (Draft/Submitted/Amended) visible to the current user.
    func serverRecords() async throws -> [SubmissionRow]
}

/// Always-succeeding stand-in for the real Records API (see ADR-0015) — returns no rows. Used by
/// previews and `-uiTest*` launches so Home never depends on live network access; the production
/// composition root (`CatchRecordHostView`) wires `RemoteServerRecordsProvider` instead.
nonisolated struct StubServerRecordsProvider: ServerRecordsProviding {
    func serverRecords() async throws -> [SubmissionRow] {
        []
    }
}

/// The real, network-backed `ServerRecordsProviding`, backed by
/// `CatchRecordServicing.listCatchRecords` (ADR-0015 "real server records" amendment, closing the
/// gap flagged in that ADR's original "Scope" section). Fetches **every** status (no `status`
/// filter — AC2/AC5/AC8 require Submitted *and* Amended to both be visible, and a `DRAFT` the
/// backend holds but this device has no local copy of should still surface rather than vanish),
/// bounded by the Catch Recording Service's own maximum page size (`maxLimit` — 100, confirmed
/// against the service's own OpenAPI spec's `ListLimit` parameter).
///
/// Each listing item's own `displayStatus` (computed and returned by the backend — AC8's "UI
/// determines status using the backend status together with UI business rules" is satisfied here
/// by simply trusting that pre-computed field, since a server-origin row has no on-device queue
/// state of its own to apply `CatchRecordStatusResolver.status(queueState:backendStatus:
/// submissionCount:)` against) is mapped via `CatchRecordStatusResolver.status
/// (backendDisplayStatus:)`.
nonisolated struct RemoteServerRecordsProvider: ServerRecordsProviding {
    /// The Catch Recording Service's documented maximum `limit` (see `docs/api/catch-recording-
    /// service-openapi.yaml`'s `ListLimit` parameter, `maximum: 100`). There is no cursor/offset
    /// parameter in the current API contract, so a user with more than this many records would not
    /// see the remainder on Home — a known limitation, flagged rather than silently truncated
    /// without record (see ADR-0015's amendment).
    static let maxLimit = 100

    private let service: any CatchRecordServicing

    init(service: any CatchRecordServicing) {
        self.service = service
    }

    func serverRecords() async throws -> [SubmissionRow] {
        let response = try await service.listCatchRecords(limit: Self.maxLimit, status: nil)
        return response.items.map(RecordsMerging.row(for:))
    }
}

/// Supplies the merged, ordered list of rows for Home's trips table: local Unsent drafts (from
/// `CatchRecordDraftStoring`) plus server records (from `ServerRecordsProviding`) — see ADR—0015.
///
/// Explicitly `nonisolated` (mirroring `FavouritePortsProviding`, etc.) so any conformer, in this
/// module or a test target, satisfies the same, unambiguous isolation for `records()` regardless
/// of where it is declared; every production conformer (`MergingRecordsRepository`) still runs on
/// the main actor via its own `@MainActor` class annotation, and every call site already runs on
/// the main actor.
nonisolated protocol RecordsProviding {
    func records() async throws -> [SubmissionRow]
}

/// Errors that can occur loading the merged Home records list.
nonisolated enum RecordsLoadError: Error, Equatable {
    /// The server records could not be reached (offline, timeout, server error, ...). Local Unsent
    /// drafts are always available regardless (offline-first — see ADR-0015), so this is only
    /// raised when even the local draft store itself fails, which should not normally happen.
    case unavailable
}

/// Pure helpers for building and ordering Home rows from persisted local drafts — kept as a
/// free-standing, non-actor-isolated namespace (mirroring `CatchRecordRouting`) so they are
/// trivially unit-testable from any context, with no dependency on `MergingRecordsRepository`'s
/// own `@MainActor` isolation.
enum RecordsMerging {

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM yyyy"
        formatter.locale = Locale(identifier: "en_GB")
        return formatter
    }()

    /// Parses the Catch Recording Service's plain `"yyyy-MM-dd"` trip-date strings (see
    /// `CatchRecordListingTripDTO.dateEnded`), mirroring the exact format
    /// `CatchRecordPayloadMapper` uses when *sending* the same field, so round-tripping a date
    /// through the backend and back never drifts.
    private static let serverTripDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter
    }()

    /// Placeholder text shown for a draft field not yet captured (e.g. vessel before the vessel
    /// journey screen is reached, or trip end date as the underlying fallback value) — see
    /// ADR-0015. The Trip end date column's *link* label no longer reuses this bare dash directly:
    /// a dash alone is hard to read/announce and fails WCAG 2.2 AA 2.4.4 "Link Purpose", so
    /// `SubmissionTableRow` renders a localized "Not entered" instead whenever
    /// `SubmissionRow.isDateNotEntered` is set (see the two `row(for:)` factories below). This
    /// placeholder remains correct, unchanged, for the separate Vessel column.
    static let placeholder = "—"
    /// Placeholder "Created by" for every row on Home: there is no real multi-user visibility yet,
    /// and `listCatchRecords` is explicitly "the caller's own Catch Records" (owner-scoped per its
    /// OpenAPI description), so a server row belongs to the signed-in user exactly like a local
    /// draft — the same placeholder is correct for both.
    static let localCreatedByPlaceholder = "You"

    /// Builds the Home row for a persisted local draft, using placeholder text for any field not
    /// yet captured. The status is resolved via `CatchRecordStatusResolver` (ADR-0028 — AC1–AC8),
    /// from the summary's queue/backend-status fields, falling back to the legacy
    /// `isSubmitted`-only behaviour for any row persisted before the queue existed (see
    /// `UnsentDraftSummary.displayStatus`). Only a record resolving to **Draft**
    /// (`.unsent`) keeps a resume/delete `localID` — every other status (including
    /// `.completePending`, while a send is in flight) is not resumable/deletable via
    /// `DraftActionView` (see `CatchRecordRouting.entryRoute(for:)`).
    static func row(for summary: UnsentDraftSummary) -> SubmissionRow {
        let status = summary.displayStatus
        return SubmissionRow(
            dateText: summary.tripEndDate.map { dateFormatter.string(from: $0) } ?? placeholder,
            vesselName: summary.vessel ?? placeholder,
            status: status,
            createdBy: localCreatedByPlaceholder,
            localID: status == .unsent ? summary.localID : nil,
            serverID: summary.serverID,
            sortDate: summary.tripEndDate ?? summary.lastEditedAt,
            isDateNotEntered: summary.tripEndDate == nil
        )
    }

    /// Builds the Home row for a real backend-held record (`CatchRecordListingItemDTO`, fetched by
    /// `RemoteServerRecordsProvider` — ADR-0015 "real server records" amendment). Unlike
    /// `row(for: UnsentDraftSummary)`, this row's status comes straight from the backend's own
    /// computed `displayStatus` (via `CatchRecordStatusResolver.status(backendDisplayStatus:)`) —
    /// a server-origin row has no on-device queue state to resolve against. Never resumable/
    /// deletable (`localID` is always `nil`); carries `serverID` purely so
    /// `merge(draftRows:serverRows:)` can de-duplicate it against a local row for the same record.
    static func row(for item: CatchRecordListingItemDTO) -> SubmissionRow {
        let tripEndDate = item.trip.dateEnded.flatMap(serverTripDateFormatter.date(from:))
        return SubmissionRow(
            dateText: tripEndDate.map { dateFormatter.string(from: $0) } ?? placeholder,
            vesselName: item.vessel.nameSnapshot ?? placeholder,
            status: CatchRecordStatusResolver.status(backendDisplayStatus: item.displayStatus),
            createdBy: localCreatedByPlaceholder,
            serverID: item.id,
            sortDate: tripEndDate ?? item.updatedAt,
            isDateNotEntered: tripEndDate == nil
        )
    }

    /// Pure merge/ordering, with a server row dropped whenever a local row already reports the same
    /// `serverID` — a record submitted from *this* device is both a local row (which carries live
    /// queue state — `CatchRecordStatusResolver`'s Complete/Pending/Amended signals) and, once the
    /// backend has accepted it, a row in `listCatchRecords`'s own response; without this, it would
    /// render twice (ADR-0015 "real server records" amendment — "no duplicate IDs shown").
    ///
    /// Ordering is **tiered**, not a single sort by `sortDate`: every row missing a trip end date
    /// (`isDateNotEntered`) sorts as a group *before* every dated row, newest-edited first within
    /// that group, so an undated draft (which still needs the user's attention) is always
    /// prominent at the top rather than its position depending on `lastEditedAt`/`updatedAt`
    /// happening to be more recent than an older dated record. Dated rows then follow, newest
    /// trip-end-date first, exactly as before.
    static func merge(draftRows: [SubmissionRow], serverRows: [SubmissionRow]) -> [SubmissionRow] {
        let localServerIDs = Set(draftRows.compactMap(\.serverID))
        let dedupedServerRows = serverRows.filter { row in
            guard let serverID = row.serverID else { return true }
            return !localServerIDs.contains(serverID)
        }
        return (draftRows + dedupedServerRows).sorted { lhs, rhs in
            if lhs.isDateNotEntered != rhs.isDateNotEntered {
                // Undated rows (true) always sort before dated rows (false).
                return lhs.isDateNotEntered && !rhs.isDateNotEntered
            }
            return lhs.sortDate > rhs.sortDate
        }
    }
}

/// Configurable `RecordsProviding` test double. Lives here (alongside `StubServerRecordsProvider`,
/// mirroring `StubFavouritePortsProvider` et al. — see ADR-0004) rather than in the test target:
/// an async protocol witness declared in a *different module* than the protocol has been observed
/// to trip a Swift concurrency inference mismatch on this toolchain, so every test double for an
/// app-module async protocol is kept in-module by convention.
nonisolated struct StubRecordsProvider: RecordsProviding {
    let rows: [SubmissionRow]
    let shouldThrow: Bool

    init(rows: [SubmissionRow] = [], shouldThrow: Bool = false) {
        self.rows = rows
        self.shouldThrow = shouldThrow
    }

    func records() async throws -> [SubmissionRow] {
        if shouldThrow { throw RecordsLoadError.unavailable }
        return rows
    }
}

/// A `RecordsProviding` test double whose `rows` can be mutated between `records()` calls, used by
/// `HomeViewModelTests` to simulate the list shrinking (e.g. a draft deleted) while the view model
/// is paged past the new end — unlike `StubRecordsProvider`, which fixes its rows at construction.
/// Lives here, in-module, for the same reason as `StubRecordsProvider` above: an async protocol
/// witness declared in a *different module* than the protocol has been observed to trip a Swift
/// concurrency inference mismatch on this toolchain.
@MainActor
final class MutableStubRecordsProvider: RecordsProviding {
    var rows: [SubmissionRow]

    init(rows: [SubmissionRow]) {
        self.rows = rows
    }

    @MainActor
    func records() async throws -> [SubmissionRow] {
        rows
    }
}

/// The production `RecordsProviding`: every local draft (Unsent and locally-submitted, always
/// available offline-first) merged with real server records, newest first, de-duplicated by
/// `serverID` (see `RecordsMerging.merge(draftRows:serverRows:)`). `@unchecked
/// Sendable` because it is confined to the main actor (`@MainActor`) even though one of its stored
/// properties (`CatchRecordDraftStoring`, itself `@MainActor`-isolated) is not itself `Sendable` —
/// safe because every access is already serialised through the main actor.
@MainActor
final class MergingRecordsRepository: RecordsProviding {

    private let draftStore: CatchRecordDraftStoring
    private let serverRecords: ServerRecordsProviding

    init(
        draftStore: CatchRecordDraftStoring,
        serverRecords: ServerRecordsProviding = StubServerRecordsProvider()
    ) {
        self.draftStore = draftStore
        self.serverRecords = serverRecords
    }

    /// Loads local drafts and server records independently and merges them — a failed server fetch
    /// (offline, misconfigured, unauthorised — see `RemoteServerRecordsProvider`) never prevents
    /// local Unsent drafts from showing (offline-first — see ADR-0015 §4); it degrades to an empty
    /// server contribution instead of throwing `RecordsLoadError.unavailable`, which is reserved
    /// for the local draft store itself failing (not expected in normal operation).
    func records() async throws -> [SubmissionRow] {
        let summaries = (try? await draftStore.allRecords()) ?? []
        let draftRows = summaries.map { RecordsMerging.row(for: $0) }
        let serverRows = (try? await serverRecords.serverRecords()) ?? []
        return RecordsMerging.merge(draftRows: draftRows, serverRows: serverRows)
    }
}
