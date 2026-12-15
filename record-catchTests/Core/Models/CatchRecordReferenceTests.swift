//
//  CatchRecordReferenceTests.swift
//  record-catchTests
//
//  Covers `CatchRecordReferenceGenerator` — the app's own `GBR-{RSS}-{DDMMYY}-{HHMMSS}`
//  catch-record-reference generator (ADR-0026, amended 2026-12 to match the Catch Recording
//  Service's own required `catchRecordReference` validation pattern), plus
//  `matchesServicePattern(_:)`, the defensive predicate `CatchRecordSubmissionCoordinator` uses to
//  decide whether a reference is safe to forward to `createDraft` — see
//  `CatchRecordSubmissionCoordinatorTests` for the coordinator-level regression tests.
//

import XCTest
@testable import record_catch

final class CatchRecordReferenceTests: XCTestCase {

    // MARK: - generate(rssNumber:)

    func test_generate_buildsExpectedFormat_fromRSSAndFixedDate() throws {
        let fixedDate = Date(timeIntervalSince1970: 1_793_200_815) // 2026-11-11T10:00:00Z UK time
        let sut = CatchRecordReferenceGenerator(now: { fixedDate })

        let reference = try sut.generate(rssNumber: "a12345")

        XCTAssertTrue(reference.hasPrefix("GBR-A12345-"), "must carry the service's required GBR prefix and an uppercased RSS segment")
        XCTAssertEqual(reference.components(separatedBy: "-").count, 4)
        XCTAssertTrue(CatchRecordReferenceGenerator.matchesServicePattern(reference), "generator output must always satisfy the service's own validation pattern")
    }

    func test_generate_throwsInvalidRSSNumber_forEmptyRSS() {
        let sut = CatchRecordReferenceGenerator()
        XCTAssertThrowsError(try sut.generate(rssNumber: "   ")) { error in
            XCTAssertEqual(error as? CatchRecordReferenceGenerator.GenerationError, .invalidRSSNumber("   "))
        }
    }

    func test_generate_throwsInvalidRSSNumber_forNonAlphanumericCharacters() {
        let sut = CatchRecordReferenceGenerator()
        XCTAssertThrowsError(try sut.generate(rssNumber: "A-12345")) { error in
            XCTAssertEqual(error as? CatchRecordReferenceGenerator.GenerationError, .invalidRSSNumber("A-12345"))
        }
    }

    // MARK: - isValidRSSNumber(_:)

    func test_isValidRSSNumber_acceptsUppercaseAlphanumeric() {
        XCTAssertTrue(CatchRecordReferenceGenerator.isValidRSSNumber("A12345"))
    }

    func test_isValidRSSNumber_rejectsEmpty() {
        XCTAssertFalse(CatchRecordReferenceGenerator.isValidRSSNumber(""))
    }

    func test_isValidRSSNumber_rejectsLowercase() {
        XCTAssertFalse(CatchRecordReferenceGenerator.isValidRSSNumber("a12345"))
    }

    func test_isValidRSSNumber_rejectsPunctuation() {
        XCTAssertFalse(CatchRecordReferenceGenerator.isValidRSSNumber("A-12345"))
    }

    // MARK: - matchesServicePattern(_:) — ADR-0026 amendment

    /// Since the 2026-12 format change, the app's own generator output always matches the
    /// service's required shape — this is the exact fix for the live `400 INVALID_REQUEST`
    /// regression this predicate exists to guard against.
    func test_matchesServicePattern_acceptsTheAppsOwnGeneratedFormat() throws {
        let generator = CatchRecordReferenceGenerator(now: { Date(timeIntervalSince1970: 1_793_200_815) })
        let generated = try generator.generate(rssNumber: "A12345")

        XCTAssertTrue(CatchRecordReferenceGenerator.matchesServicePattern(generated))
    }

    /// A draft whose `catchRecordReference` was generated and persisted **before** the 2026-12
    /// format change (the old `{RSS}-{DDMMYYYY}-{HHMMSS}` shape, no `GBR` prefix, 4-digit year)
    /// must still be recognised as non-matching, so `CatchRecordSubmissionCoordinator` keeps
    /// omitting it rather than ever sending it to the service.
    func test_matchesServicePattern_rejectsThePreAmendmentFormat() {
        XCTAssertFalse(CatchRecordReferenceGenerator.matchesServicePattern("A12345-27072026-150815"))
    }

    func test_matchesServicePattern_acceptsTheServicesOwnFormat() {
        XCTAssertTrue(CatchRecordReferenceGenerator.matchesServicePattern("GBR-A12345-270726-150815"))
    }

    func test_matchesServicePattern_acceptsDigitsOnlyRSSSegment() {
        XCTAssertTrue(CatchRecordReferenceGenerator.matchesServicePattern("GBR-123-270726-150815"))
    }

    func test_matchesServicePattern_rejectsMissingGBRPrefix() {
        XCTAssertFalse(CatchRecordReferenceGenerator.matchesServicePattern("A12345-270726-150815"))
    }

    func test_matchesServicePattern_rejectsFourDigitYear() {
        XCTAssertFalse(CatchRecordReferenceGenerator.matchesServicePattern("GBR-A12345-27072026-150815"))
    }

    func test_matchesServicePattern_rejectsLowercaseRSSSegment() {
        XCTAssertFalse(CatchRecordReferenceGenerator.matchesServicePattern("GBR-a12345-270726-150815"))
    }

    func test_matchesServicePattern_rejectsEmptyString() {
        XCTAssertFalse(CatchRecordReferenceGenerator.matchesServicePattern(""))
    }

    func test_matchesServicePattern_rejectsTrailingGarbage() {
        XCTAssertFalse(CatchRecordReferenceGenerator.matchesServicePattern("GBR-A12345-270726-150815x"))
    }
}
