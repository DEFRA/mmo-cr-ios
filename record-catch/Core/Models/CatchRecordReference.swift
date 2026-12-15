//
//  CatchRecordReference.swift
//  record-catch
//
//  Client-generated catch record reference (ADR-0026, amended 2026-12): created once, locally, the
//  moment a user confirms their vessel on the Select vessel screen — not server-assigned. Format:
//  `GBR-{RSS}-{DDMMYY}-{HHMMSS}`, e.g. `GBR-A12345-270726-150815` — matching the Catch Recording
//  Service's own required `catchRecordReference` validation pattern
//  `^GBR-[A-Z0-9]+-\d{6}-\d{6}$` (confirmed in
//  `docs/api/catch-recording-service-openapi.yaml`), so a client-generated reference is accepted by
//  `POST /v1/catch-records` rather than rejected with `400 INVALID_REQUEST`. This generator
//  originally produced a 4-digit-year, no-prefix format that never matched the service's pattern
//  (ADR-0026's original decision); that decision is superseded by the 2026-12 amendment below,
//  which generates the service's own shape directly instead.
//

import Foundation

/// Builds the client-generated catch record reference for a newly-selected vessel.
///
/// A pure function of its inputs (RSS number + a point in time) so it is trivially unit-testable
/// without constructing a `Date`/timezone by hand at every call site, and so the exact format can
/// change in one place if the backend's accepted pattern changes later (see the file-level
/// warning above).
nonisolated struct CatchRecordReferenceGenerator: Sendable {
    /// Errors generating a reference. Typed rather than returning `nil`/an empty string, so a
    /// caller can distinguish "no RSS number captured yet" from a successful result (see
    /// swift-swiftui.instructions.md's "no force operations" rule).
    enum GenerationError: Error, Sendable, Equatable {
        /// The vessel's RSS number was empty, or contained characters other than `A–Z`/`0–9`
        /// (after uppercasing) — the service's own `catchRecordReference` shape only ever allows
        /// that character set for the non-fixed segments (see the file-level warning above).
        case invalidRSSNumber(String)
    }

    /// Fixed Gregorian/POSIX calendar so the date/time components below are computed the same way
    /// regardless of the user's own calendar/locale preference (e.g. a non-Gregorian calendar
    /// selected in iOS Settings) — matches the reference-data connector's own `.iso8601` wire-date
    /// convention of never depending on locale/calendar state.
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        // UK time: fishers read trip/catch times on local UK clocks (GMT/BST), not UTC — see
        // ADR-0026 "Time zone".
        calendar.timeZone = TimeZone(identifier: "Europe/London") ?? TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    /// Supplies "now" — injected so tests are deterministic (mirrors `TripDateViewModel`'s own
    /// `now: () -> Date` seam) rather than depending on the wall clock.
    private let now: () -> Date

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    /// Generates `GBR-{RSS}-{DDMMYY}-{HHMMSS}` for `rssNumber` at the current instant (`now()`) —
    /// matching the Catch Recording Service's own required `catchRecordReference` validation
    /// pattern (see the file-level comment above), so a submission sends a client-chosen reference
    /// the service actually accepts.
    ///
    /// - Parameter rssNumber: The vessel's RSS/registration number (see `VesselOption.rssNumber`).
    ///   Uppercased before validation/use, so a lowercase source value is accepted.
    /// - Throws: `GenerationError.invalidRSSNumber` if, once trimmed and uppercased, `rssNumber` is
    ///   empty or contains any character outside `A–Z0–9`.
    /// - Returns: The generated reference, e.g. `"GBR-A12345-270726-150815"`.
    func generate(rssNumber: String) throws -> String {
        let normalised = rssNumber.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard Self.isValidRSSNumber(normalised) else {
            throw GenerationError.invalidRSSNumber(rssNumber)
        }

        let components = Self.calendar.dateComponents(
            [.day, .month, .year, .hour, .minute, .second],
            from: now()
        )
        guard
            let day = components.day,
            let month = components.month,
            let year = components.year,
            let hour = components.hour,
            let minute = components.minute,
            let second = components.second
        else {
            // Practically unreachable — `Calendar.dateComponents` always populates every
            // requested component for a valid `Date` — but handled explicitly rather than force-
            // unwrapped (no force operations in production code).
            throw GenerationError.invalidRSSNumber(rssNumber)
        }

        // Two-digit year (`year % 100`), matching the service's own `\d{6}` date segment — the
        // service's documented format uses a 2-digit year, unlike this generator's pre-amendment
        // 4-digit-year output (see the file-level comment above).
        let datePart = String(format: "%02d%02d%02d", day, month, year % 100)
        let timePart = String(format: "%02d%02d%02d", hour, minute, second)
        return "GBR-\(normalised)-\(datePart)-\(timePart)"
    }

    /// Non-empty, `A–Z`/`0–9` only (after uppercasing) — the only shape this generator ever
    /// produces for the RSS segment of a reference.
    static func isValidRSSNumber(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy { $0.isASCII && ($0.isNumber || ($0.isLetter && $0.isUppercase)) }
    }

    /// Whether `reference` matches the Catch Recording Service's own required shape for a
    /// client-supplied `catchRecordReference` — `^GBR-[A-Z0-9]+-\d{6}-\d{6}$` (see the file-level
    /// comment above). `generate(rssNumber:)` always produces a reference matching this pattern;
    /// this predicate exists as a defensive guard for `CatchRecordSubmissionCoordinator`, which
    /// uses it before forwarding a reference to `createDraft` — in particular so a draft whose
    /// `catchRecordReference` was generated and persisted **before** the 2026-12 format change
    /// (the old `{RSS}-{DDMMYYYY}-{HHMMSS}` shape, no `GBR` prefix, 4-digit year) never reaches the
    /// service with a reference it is guaranteed to reject; the service auto-generates its own
    /// canonical reference instead for that one case (documented as optional,
    /// "auto-generated when omitted", in the service's OpenAPI spec).
    static func matchesServicePattern(_ reference: String) -> Bool {
        reference.range(of: #"^GBR-[A-Z0-9]+-\d{6}-\d{6}$"#, options: .regularExpression) != nil
    }
}
