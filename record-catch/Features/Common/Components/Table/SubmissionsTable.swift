import SwiftUI

nonisolated struct SubmissionRow: Identifiable, Equatable {
    let id = UUID()
    let dateText: String
    let vesselName: String
    let status: SubmissionStatus
    let createdBy: String
    /// The persisted draft this row resolves to, when it is a local **Unsent** record (see
    /// ADR-0014/0015). `nil` for server-sourced rows and for rows built before persistence existed
    /// (e.g. hand-built preview/test rows), which stay content-equal to one another as before.
    let localID: UUID?
    /// The Catch Recording Service's own id for this row, set only for a row sourced from
    /// `CatchRecordServicing.listCatchRecords` (see `RecordsMerging.row(for: CatchRecordListingItemDTO)`,
    /// ADR-0015 "real server records" amendment). Used only to de-duplicate a server row against a
    /// local row for the same record (`RecordsMerging.merge(draftRows:serverRows:)`) — never
    /// rendered, and (like `localID`/`sortDate`) deliberately excluded from equality/hashing below.
    let serverID: String?
    /// Used only for ordering the merged Home list (see `RecordsMerging.merge(draftRows:
    /// serverRows:)`); never rendered directly and deliberately excluded from equality/hashing
    /// below. Dated rows sort newest trip-end-date first; see `isDateNotEntered` for how rows
    /// missing a date are ordered relative to these.
    let sortDate: Date
    /// `true` when the trip end date has not been entered yet (e.g. a draft saved before reaching
    /// the trip-date journey screen), so `dateText` holds `RecordsMerging.placeholder` rather than
    /// a real formatted date. `SubmissionTableRow` uses this to render a meaningful, localized link
    /// label ("Not entered") instead of a bare dash — a dash alone is hard to read/announce and
    /// fails WCAG 2.2 AA 2.4.4 "Link Purpose" — and `RecordsMerging.merge` uses it to group every
    /// undated row together ahead of dated rows, rather than ordering by edit time alone.
    /// Deliberately excluded from equality/hashing, consistent with `sortDate`/`localID` above.
    let isDateNotEntered: Bool

    init(
        dateText: String,
        vesselName: String,
        status: SubmissionStatus,
        createdBy: String,
        localID: UUID? = nil,
        serverID: String? = nil,
        sortDate: Date = .distantPast,
        isDateNotEntered: Bool = false
    ) {
        self.dateText = dateText
        self.vesselName = vesselName
        self.status = status
        self.createdBy = createdBy
        self.localID = localID
        self.serverID = serverID
        self.sortDate = sortDate
        self.isDateNotEntered = isDateNotEntered
    }

    /// Content-based equality: two rows with the same content are equal even if
    /// their randomly-generated `id`s differ (the `id` is for `Identifiable`/
    /// `ForEach` identity only, not semantic equality). `localID`/`sortDate` are deliberately
    /// excluded — they identify *where the data came from* and *how to order it*, not what is
    /// shown, so this stays consistent with every existing call site/test that predates them.
    static func == (lhs: SubmissionRow, rhs: SubmissionRow) -> Bool {
        lhs.dateText == rhs.dateText
            && lhs.vesselName == rhs.vesselName
            && lhs.status == rhs.status
            && lhs.createdBy == rhs.createdBy
    }
}

extension SubmissionRow: Hashable {
    /// Hashes on content only (not `id`), to stay consistent with the custom
    /// content-based `Equatable` conformance above. This lets `SubmissionRow`
    /// be carried as an associated value on `CatchRecordRoute` (see ADR-0003).
    func hash(into hasher: inout Hasher) {
        hasher.combine(dateText)
        hasher.combine(vesselName)
        hasher.combine(status)
        hasher.combine(createdBy)
    }
}

/// The four app-managed (UI) catch record statuses shown on Home's "All Records" dashboard — see
/// ADR-0028 and the business rules it implements (AC1–AC8). Only `.submitted` and `.unsent`
/// (Draft) are ever persisted by the backend; `.completePending` and `.amended` are derived
/// entirely on-device by `CatchRecordStatusResolver` and never sent to, or read as, a backend
/// status value (AC7/AC8). `.late` remains a backend-only value with no on-device derivation rule
/// yet (see ADR-0028 "Known gaps").
///
/// `unsent`'s `rawValue`/case name is kept unchanged (rather than renamed to `draft`) to avoid a
/// wide, purely-cosmetic rename across the app and its tests — only its *displayed* label changed
/// to "Draft" (`home.table.status.unsent`'s String Catalog value), matching BR-SUB-010/AC12/AC1.
enum SubmissionStatus: String, CaseIterable {
    case submitted = "Submitted"
    case amended = "Amended"
    /// Displayed as **Draft** (see the type's doc comment) — started but not yet successfully
    /// submitted (AC1).
    case unsent = "Unsent"
    case late = "Late"
    /// Displayed as **Complete/Pending** — completed on-device and queued or currently sending to
    /// the backend, but not yet accepted (AC3). Mobile only; never persisted by the backend
    /// (AC7/AC8).
    case completePending = "CompletePending"

    /// String Catalog key for the localised tag text (see BR-SUB-010/AC12 — the previous
    /// hard-coded `rawValue` was never translated, despite Home's "Catch record statuses" help
    /// section already being fully localised for these same four statuses).
    var statusKey: String {
        switch self {
        case .submitted: return "home.table.status.submitted"
        case .amended: return "home.table.status.amended"
        case .unsent: return "home.table.status.unsent"
        case .late: return "home.table.status.late"
        case .completePending: return "home.table.status.completePending"
        }
    }

    var backgroundColor: Color {
        switch self {
        case .submitted:
            return AppColors.statusSubmittedBackground
        case .amended:
            return AppColors.statusAmendedBackground
        case .unsent:
            return AppColors.statusUnsentBackground
        case .late:
            return AppColors.statusLateBackground
        case .completePending:
            return AppColors.statusPendingBackground
        }
    }

    var textColor: Color {
        switch self {
        case .submitted:
            return AppColors.statusSubmittedText
        case .amended:
            return AppColors.statusAmendedText
        case .unsent:
            return AppColors.statusUnsentText
        case .late:
            return AppColors.statusLateText
        case .completePending:
            return AppColors.statusPendingText
        }
    }
}

struct SubmissionsTable: View {
    let rows: [SubmissionRow]
    let headerEndDate: String
    let headerVessel: String
    let headerStatus: String
    let headerCreatedBy: String
    /// Localised format for the date-link accessibility label, with one
    /// positional `%@` for the date (e.g. "View submission for %@").
    let viewSubmissionFormat: String
    let onDateTapped: (SubmissionRow) -> Void

    init(
        rows: [SubmissionRow],
        headerEndDate: String,
        headerVessel: String,
        headerStatus: String,
        headerCreatedBy: String,
        viewSubmissionFormat: String = "View submission for %@",
        // No-op default: intentionally empty for previews/tests that render the table without
        // wiring row-tap navigation; real call sites (e.g. `HomeView`) always supply a handler.
        // A named static function (rather than an inline closure literal) so it can be invoked
        // directly and deterministically from `SubmissionsTableTests` for coverage purposes.
        onDateTapped: @escaping (SubmissionRow) -> Void = SubmissionsTable.noOpOnDateTapped
    ) {
        self.rows = rows
        self.headerEndDate = headerEndDate
        self.headerVessel = headerVessel
        self.headerStatus = headerStatus
        self.headerCreatedBy = headerCreatedBy
        self.viewSubmissionFormat = viewSubmissionFormat
        self.onDateTapped = onDateTapped
    }

    /// See `onDateTapped`'s default-parameter doc comment above.
    static func noOpOnDateTapped(_: SubmissionRow) { /* no-op default — see doc comment above */ }

    /// The ordered column-header titles rendered above the rows. Pure so the
    /// header composition (4 columns incl. Created by) can be unit tested.
    static func headerTitles(
        endDate: String,
        vessel: String,
        status: String,
        createdBy: String
    ) -> [String] {
        [endDate, vessel, status, createdBy]
    }

    var body: some View {
        VStack(spacing: 0) {
            SubmissionTableHeader(
                endDate: headerEndDate,
                vessel: headerVessel,
                status: headerStatus,
                createdBy: headerCreatedBy
            )

            Rectangle()
                .fill(AppColors.divider)
                .frame(height: 2)

            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                SubmissionTableRow(
                    row: row,
                    index: index,
                    viewSubmissionFormat: viewSubmissionFormat
                ) {
                    onDateTapped(row)
                }

                if index < rows.count - 1 {
                    Divider()
                        .overlay(AppColors.divider)
                }
            }
        }
    }
}

private struct SubmissionTableHeader: View {
    let endDate: String
    let vessel: String
    let status: String
    let createdBy: String

    var body: some View {
        HStack(alignment: .center, spacing: AppSpacing.small) {
            headerCell(endDate, alignment: .leading)
            headerCell(vessel, alignment: .leading)
            headerCell(status, alignment: .leading)
            headerCell(createdBy, alignment: .leading)
        }
        .padding(.vertical, AppSpacing.small)
    }

    private func headerCell(_ text: String, alignment: Alignment) -> some View {
        Text(text)
            .font(AppTypography.bodySmall.weight(.bold))
            .foregroundStyle(AppColors.textPrimary)
            .frame(maxWidth: .infinity, alignment: alignment)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct SubmissionTableRow: View {
    let row: SubmissionRow
    let index: Int
    let viewSubmissionFormat: String
    let onDateTapped: () -> Void

    @Environment(AppLanguageStore.self) private var languageStore

    /// The link's visible/announced text: a real formatted trip end date, or a localized, meaningful
    /// "Not entered" (never the bare `RecordsMerging.placeholder` dash — see `isDateNotEntered`'s
    /// doc comment for why).
    private var dateLinkText: String {
        row.isDateNotEntered ? languageStore.localized("home.table.row.dateNotEntered") : row.dateText
    }

    var body: some View {
        HStack(alignment: .center, spacing: AppSpacing.small) {
            Button(action: onDateTapped) {
                Text(dateLinkText)
                    .font(AppTypography.bodySmall)
                    .foregroundStyle(AppColors.linkText)
                    .underline()
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(format: viewSubmissionFormat, dateLinkText))
            .accessibilityIdentifier("Home.table.row.\(index).date")

            Text(row.vesselName)
                .font(AppTypography.bodySmall)
                .foregroundStyle(AppColors.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)

            SubmissionStatusTag(status: row.status)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text(row.createdBy)
                .font(AppTypography.bodySmall)
                .foregroundStyle(AppColors.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, AppSpacing.medium)
    }
}

private struct SubmissionStatusTag: View {
    let status: SubmissionStatus

    @Environment(AppLanguageStore.self) private var languageStore

    var body: some View {
        Text(languageStore.localized(status.statusKey))
            .font(AppTypography.bodySmall)
            .foregroundStyle(status.textColor)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, AppSpacing.small)
            .padding(.vertical, AppSpacing.xSmall)
            .background(status.backgroundColor)
            // Meaning is never conveyed by colour alone (WCAG 2.2 AA 1.4.1): VoiceOver always
            // announces the status text itself, with an explicit "Status:" prefix so it reads
            // sensibly out of the visual table-row context.
            .accessibilityLabel(
                "\(languageStore.localized("home.table.header.status")): \(languageStore.localized(status.statusKey))"
            )
    }
}

#Preview {
    SubmissionsTable(
        rows: [
            SubmissionRow(dateText: "20 Nov 2020", vesselName: "ACHILLES", status: .submitted, createdBy: "J.Smith"),
            SubmissionRow(dateText: "20 Nov 2020", vesselName: "ACHILLES", status: .amended, createdBy: "J.Smith"),
            SubmissionRow(dateText: "20 Nov 2020", vesselName: "ACHILLES", status: .unsent, createdBy: "J.Smith"),
            SubmissionRow(dateText: "20 Nov 2020", vesselName: "ACHILLES", status: .late, createdBy: "J.Smith")
        ],
        headerEndDate: "Trip end date",
        headerVessel: "Vessel",
        headerStatus: "Status",
        headerCreatedBy: "Created by"
    )
    .padding()
    .environment(AppLanguageStore.preview)
}
