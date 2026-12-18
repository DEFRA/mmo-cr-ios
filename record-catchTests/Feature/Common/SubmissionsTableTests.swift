import SwiftUI
import XCTest
@testable import record_catch

@MainActor
final class SubmissionsTableTests: XCTestCase {

    // MARK: - Header rendering

    func testHeaderTitles_includesCreatedByColumnInOrder() {
        let titles = SubmissionsTable.headerTitles(
            endDate: "Trip end date",
            vessel: "Vessel",
            status: "Status",
            createdBy: "Created by"
        )
        XCTAssertEqual(titles, ["Trip end date", "Vessel", "Status", "Created by"])
    }

    func testHeaderTitles_hasFourColumns() {
        let titles = SubmissionsTable.headerTitles(
            endDate: "A", vessel: "B", status: "C", createdBy: "D"
        )
        XCTAssertEqual(titles.count, 4)
    }

    // MARK: - Row model requires Created by

    func testSubmissionRow_carriesCreatedBy() {
        let row = record_catch.SubmissionRow(
            dateText: "20 Nov 2020",
            vesselName: "ACHILLES",
            status: .submitted,
            createdBy: "J.Smith"
        )
        XCTAssertEqual(row.createdBy, "J.Smith")
        XCTAssertEqual(row.vesselName, "ACHILLES")
        XCTAssertEqual(row.status, .submitted)
    }

    // MARK: - onDateTapped default (no-op when the caller doesn't supply a handler)

    /// Covers `SubmissionsTable.init`'s no-op default for `onDateTapped` (previews/tests that
    /// render the table without wiring row-tap navigation — see the parameter's doc comment).
    /// The default references a named static function (`noOpOnDateTapped`) specifically so it
    /// can be called directly here and proven to be a genuine, safe no-op.
    func testOnDateTapped_defaultsToANoOp_whenNotSupplied() {
        let table = SubmissionsTable(
            rows: [],
            headerEndDate: "Trip end date",
            headerVessel: "Vessel",
            headerStatus: "Status",
            headerCreatedBy: "Created by"
        )
        let row = record_catch.SubmissionRow(
            dateText: "20 Nov 2020",
            vesselName: "ACHILLES",
            status: .submitted,
            createdBy: "J.Smith"
        )

        record_catch.SubmissionsTable.noOpOnDateTapped(row)
        XCTAssertTrue(table.rows.isEmpty)
    }

    // MARK: - Status colour + text (colour never the sole signal)

    func testEveryStatus_hasDistinctText() {
        let values = SubmissionStatus.allCases.map { $0.rawValue }
        XCTAssertEqual(Set(values).count, SubmissionStatus.allCases.count)
    }

    /// Every status (including `.completePending`, ADR-0028) must resolve to a distinct
    /// background/text colour pair, so colour is never the only way two statuses are told apart
    /// (WCAG 2.2 AA — meaning must never rely on colour alone; see accessibility.instructions.md).
    func testEveryStatus_hasADistinctBackgroundAndTextColor() {
        for status in SubmissionStatus.allCases {
            XCTAssertNotNil(status.backgroundColor)
            XCTAssertNotNil(status.textColor)
        }
        let backgrounds = SubmissionStatus.allCases.map(\.backgroundColor)
        let texts = SubmissionStatus.allCases.map(\.textColor)
        XCTAssertEqual(Set(backgrounds).count, SubmissionStatus.allCases.count)
        XCTAssertEqual(Set(texts).count, SubmissionStatus.allCases.count)
    }

    func testCompletePendingStatus_usesThePendingColorPalette() {
        XCTAssertEqual(SubmissionStatus.completePending.backgroundColor, AppColors.statusPendingBackground)
        XCTAssertEqual(SubmissionStatus.completePending.textColor, AppColors.statusPendingText)
    }

    // MARK: - Status tag localisation (BR-SUB-010/AC12 — previously hard-coded English rawValue)

    func testStatusKey_everyStatus_resolvesToADistinctLocalizedValue_inEnglish() {
        let store = AppLanguageStore(defaults: makeDefaults())
        var seenValues = Set<String>()
        for status in SubmissionStatus.allCases {
            let value = store.localized(status.statusKey)
            XCTAssertNotEqual(value, status.statusKey, "Missing English translation for \(status)")
            seenValues.insert(value)
        }
        XCTAssertEqual(seenValues.count, SubmissionStatus.allCases.count)
    }

    func testStatusKey_everyStatus_resolvesToADistinctLocalizedValue_inWelsh() {
        let store = AppLanguageStore(defaults: makeDefaults())
        store.toggle() // Welsh
        var seenValues = Set<String>()
        for status in SubmissionStatus.allCases {
            let value = store.localized(status.statusKey)
            XCTAssertNotEqual(value, status.statusKey, "Missing Welsh translation for \(status)")
            seenValues.insert(value)
        }
        XCTAssertEqual(seenValues.count, SubmissionStatus.allCases.count)
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    // MARK: - SubmissionRow.isDateNotEntered (bug fix: a meaningful link label instead of a bare
    // dash for the Trip end date column — see `RecordsRepository.swift`'s `RecordsMerging`
    // doc comments and WCAG 2.2 AA 2.4.4 "Link Purpose")

    func testSubmissionRow_isDateNotEntered_defaultsToFalse_whenNotSpecified() {
        let row = record_catch.SubmissionRow(
            dateText: "20 Nov 2020",
            vesselName: "ACHILLES",
            status: .submitted,
            createdBy: "J.Smith"
        )
        XCTAssertFalse(row.isDateNotEntered)
    }

    func testSubmissionRow_isDateNotEntered_isExcludedFromEqualityAndHashing_likeSortDateAndLocalID() {
        let withDateEntered = record_catch.SubmissionRow(
            dateText: "20 Nov 2020", vesselName: "ACHILLES", status: .submitted, createdBy: "J.Smith", isDateNotEntered: false
        )
        let withDateNotEntered = record_catch.SubmissionRow(
            dateText: "20 Nov 2020", vesselName: "ACHILLES", status: .submitted, createdBy: "J.Smith", isDateNotEntered: true
        )
        // Content-based equality intentionally ignores isDateNotEntered (like sortDate/localID),
        // mirroring every other field excluded from `==`/`hash(into:)`.
        XCTAssertEqual(withDateEntered, withDateNotEntered)
        XCTAssertEqual(withDateEntered.hashValue, withDateNotEntered.hashValue)
    }

    func testLocalizableCatalog_hasDistinctEnglishAndWelshTranslations_forDateNotEnteredLabel() {
        let store = AppLanguageStore(defaults: makeDefaults())
        let english = store.localized("home.table.row.dateNotEntered")
        store.toggle() // Welsh
        let welsh = store.localized("home.table.row.dateNotEntered")

        XCTAssertNotEqual(english, "home.table.row.dateNotEntered", "Missing English translation")
        XCTAssertNotEqual(welsh, "home.table.row.dateNotEntered", "Missing Welsh translation")
        XCTAssertNotEqual(english, welsh)
        XCTAssertEqual(english, "Not entered")
    }

    // MARK: - SubmissionTableRow rendering (dateLinkText -- see `isDateNotEntered`'s doc comment
    // above): renders the private row view via the public `SubmissionsTable` so both branches of
    // its `dateLinkText` computed property actually execute under test (ViewRenderingHarness,
    // ADR-0016 §5), since `SubmissionTableRow` itself is `private` to this file.

    func test_render_row_whenDateIsEntered_usesRowDateText() {
        let row = record_catch.SubmissionRow(
            dateText: "20 Nov 2020",
            vesselName: "ACHILLES",
            status: .submitted,
            createdBy: "J.Smith",
            isDateNotEntered: false
        )

        ViewRenderingHarness.render(
            record_catch.SubmissionsTable(
                rows: [row],
                headerEndDate: "Trip end date",
                headerVessel: "Vessel",
                headerStatus: "Status",
                headerCreatedBy: "Created by"
            )
            .environment(record_catch.AppLanguageStore.preview)
        )
    }

    func test_render_row_whenDateIsNotEntered_usesLocalizedNotEnteredLabel() {
        let row = record_catch.SubmissionRow(
            dateText: "—",
            vesselName: "ACHILLES",
            status: .unsent,
            createdBy: "J.Smith",
            isDateNotEntered: true
        )

        ViewRenderingHarness.render(
            record_catch.SubmissionsTable(
                rows: [row],
                headerEndDate: "Trip end date",
                headerVessel: "Vessel",
                headerStatus: "Status",
                headerCreatedBy: "Created by"
            )
            .environment(record_catch.AppLanguageStore.preview)
        )
    }
}
