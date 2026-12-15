//
//  CatchRecordTransport.swift
//  record-catch
//
//  Shared send/decode/error-mapping logic for the Catch Recording Service connector — composed
//  into `CatchRecordService`/`VesselFavouritesService`/`CatchRecordPlatformService` (ADR-0025)
//  rather than duplicated across them, mirroring `RemoteReferenceDataClient.send(_:fallbackPath:decode:)`.
//

import Foundation
#if DEBUG
import OSLog
#endif

/// The result of a successful `CatchRecordTransport.sendExpectingBinary(_:decoder:accepting:maxBytes:)`
/// call (ADR-0029) — the raw bytes plus the response's (allow-listed, normalised) `Content-Type`,
/// so a caller can act on which artifact type it actually received without re-parsing the header.
nonisolated struct CatchRecordBinaryResponse: Equatable, Sendable {
    let data: Data
    let contentType: String
}

/// Shared transport used by every Catch Recording Service connector type. Resolves the bearer
/// token, sends the request, logs it (method/path/status/duration — never headers, the token, or
/// the body), maps any non-2xx status into `APIError.response`, and decodes the body on success.
nonisolated struct CatchRecordTransport: Sendable {
    let httpClient: HTTPPerforming
    let tokenProvider: AuthTokenProviding
    let logger: NetworkLogger

    #if DEBUG
    /// **DEBUG builds only** — never compiled into a release/TestFlight/App Store build (security
    /// instructions.md: "strip verbose logging from release"). Prints the full outgoing request
    /// body and, on failure, the full raw response body (including the server's `details[]`
    /// field-level validation issues that `CatchRecordErrorEnvelope` otherwise deliberately drops —
    /// see its doc comment) at `.debug` log level, which Console/OSLog hides by default unless the
    /// app's debug logging level is explicitly enabled (DEFRA mobile "support a configurable debug
    /// logging level" requirement). This is a developer diagnostic aid only — never used to decide
    /// app behaviour, and the catch record payload itself is operational fishing data, not a
    /// credential/token/secret.
    private static let debugLogger = Logger(subsystem: "uk.gov.defra.record-catch", category: "networking-debug")
    #endif

    /// Decodes ISO 8601 timestamps the Catch Recording Service may send with or without fractional
    /// seconds (e.g. `2026-11-11T10:00:00Z` or `2026-11-11T10:00:00.000Z`) — `Foundation`'s built-in
    /// `.iso8601` strategy only accepts the former (see ADR-0025 "Open questions").
    static let dateDecodingStrategy: JSONDecoder.DateDecodingStrategy = .custom { decoder in
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        if let date = Self.fractionalSecondsFormatter.date(from: rawValue) {
            return date
        }
        if let date = Self.wholeSecondsFormatter.date(from: rawValue) {
            return date
        }
        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "Expected an ISO 8601 date string, with or without fractional seconds; got \(rawValue)"
        )
    }

    private static let fractionalSecondsFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let wholeSecondsFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = dateDecodingStrategy
        return decoder
    }

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    /// Resolves the bearer token, proceeding with `nil` (i.e. no `Authorization` header) if the
    /// provider throws — matches `RemoteReferenceDataClient.resolvedToken()`.
    func resolvedToken() async -> String? {
        do {
            return try await tokenProvider.bearerToken()
        } catch {
            return nil
        }
    }

    /// Sends `request`, logs it, maps any non-2xx status (or decoded error envelope) into
    /// `APIError.response`, and decodes the body with `decode` on success.
    func send<Item>(
        _ request: URLRequest,
        decoder: JSONDecoder,
        decode: (Data) throws -> Item
    ) async throws -> Item {
        let (data, _) = try await perform(request, decoder: decoder)
        do {
            return try decode(data)
        } catch let decodingError as DecodingError {
            throw APIError.decoding(String(describing: decodingError))
        }
    }

    /// Convenience for a `204 No Content` route (e.g. abandon draft, remove favourite) — discards
    /// the (expected-empty) body and surfaces only success/failure.
    func sendExpectingNoContent(_ request: URLRequest, decoder: JSONDecoder) async throws {
        _ = try await send(request, decoder: decoder) { _ in () }
    }

    /// Sends `request` expecting a **binary** (non-JSON) success body — the one submission-artifact
    /// download route (ADR-0029) rather than every other JSON route above. Validates, in order,
    /// strictly at this boundary before returning anything to the caller (security.instructions.md
    /// "validate input at boundaries"; never trust an unexpected response blindly):
    ///
    /// 1. A 2xx status — otherwise the existing `APIError.response`/error-envelope mapping applies,
    ///    exactly like every JSON route.
    /// 2. The response's `Content-Type` media type (lower-cased, any `;` parameters stripped) is in
    ///    `accepting` — an unexpected type (e.g. an HTML error page slipping through with a 2xx from
    ///    a misbehaving proxy) throws `APIError.decoding`, never silently returned as if it were the
    ///    expected file.
    /// 3. The body is non-empty and at most `maxBytes`, cross-checked against any declared
    ///    `Content-Length` header too (a declared length lying about the real body size is itself
    ///    rejected) — bounds a malicious or corrupt oversized response before it is ever held
    ///    entirely in memory.
    /// 4. For a PDF (`application/pdf`), the body starts with the `%PDF-` magic number — a final,
    ///    cheap content sniff so a byte stream matching none of the above but somehow carrying the
    ///    right `Content-Type` is still rejected rather than written to disk and shared.
    ///
    /// Every failure reason is a fixed, non-sensitive string — never server-supplied text or any of
    /// the response body — matching `CatchRecordErrorEnvelope`'s "server-authored text never becomes
    /// user-facing copy or leaks into diagnostics" rule.
    func sendExpectingBinary(
        _ request: URLRequest,
        decoder: JSONDecoder,
        accepting: Set<String>,
        maxBytes: Int = 10 * 1024 * 1024
    ) async throws -> CatchRecordBinaryResponse {
        let (data, response) = try await perform(request, decoder: decoder)

        let contentType = Self.normalizedMediaType(response.value(forHTTPHeaderField: "Content-Type"))
        guard accepting.contains(contentType) else {
            throw APIError.decoding("unexpected content type")
        }

        guard !data.isEmpty, data.count <= maxBytes else {
            throw APIError.decoding("response body size out of bounds")
        }
        if let declaredLength = response.value(forHTTPHeaderField: "Content-Length").flatMap(Int.init),
           declaredLength > maxBytes {
            throw APIError.decoding("declared content length exceeds the maximum allowed size")
        }

        if contentType == "application/pdf" {
            let pdfMagicNumber = Data("%PDF-".utf8)
            guard data.starts(with: pdfMagicNumber) else {
                throw APIError.decoding("response body is not a valid PDF")
            }
        }

        return CatchRecordBinaryResponse(data: data, contentType: contentType)
    }

    /// Strips any `;`-separated parameters (e.g. `; charset=utf-8`) and lower-cases the remaining
    /// media type, so `"Application/PDF; charset=binary"` and `"application/pdf"` compare equal.
    private static func normalizedMediaType(_ rawValue: String?) -> String {
        (rawValue ?? "")
            .split(separator: ";", maxSplits: 1)[0]
            .trimmingCharacters(in: .whitespaces)
            .lowercased()
    }

    /// The shared request-send/log/error-mapping core both `send(_:decoder:decode:)` and
    /// `sendExpectingBinary(_:decoder:accepting:maxBytes:)` build on — resolves the raw, still-
    /// undecoded success body and its `HTTPURLResponse`, or throws the mapped `APIError` for any
    /// non-2xx status or transport-level failure.
    private func perform(_ request: URLRequest, decoder: JSONDecoder) async throws -> (Data, HTTPURLResponse) {
        let method = request.httpMethod ?? "GET"
        let path = request.url?.path ?? "unknown"
        let startedAt = Date()

        #if DEBUG
        if let body = request.httpBody, let bodyString = String(data: body, encoding: .utf8) {
            Self.debugLogger.debug("\(method, privacy: .public) \(path, privacy: .public) request body: \(bodyString, privacy: .public)")
        }
        #endif

        do {
            let (data, response) = try await httpClient.send(request)
            let duration = Date().timeIntervalSince(startedAt)
            let statusCode = response.statusCode
            let isSuccess = (200..<300).contains(statusCode)
            let details = isSuccess ? nil : CatchRecordErrorEnvelope.decodeDetails(from: data, decoder: decoder)

            #if DEBUG
            if !isSuccess {
                let bodyString = String(data: data, encoding: .utf8) ?? "<non-utf8 body, \(data.count) bytes>"
                Self.debugLogger.debug("\(method, privacy: .public) \(path, privacy: .public) -> \(statusCode, privacy: .public) response body: \(bodyString, privacy: .public)")
            }
            #endif

            logger.log(NetworkLogEntry(
                method: method,
                path: path,
                statusCode: statusCode,
                durationSeconds: duration,
                errorCode: details?.code,
                traceId: details?.traceId
            ))

            guard isSuccess else {
                throw APIError.response(status: statusCode, details: details)
            }

            return (data, response)
        } catch let error as APIError {
            throw error
        } catch let error as URLError {
            let duration = Date().timeIntervalSince(startedAt)
            logger.log(NetworkLogEntry(method: method, path: path, statusCode: nil, durationSeconds: duration))
            throw Self.mapURLError(error)
        }
    }

    /// Maps a transport-level `URLError` (i.e. no HTTP response was ever received) to `APIError`.
    ///
    /// Offline-first (copilot-instructions.md §3): a real device rarely reports a clean
    /// `.notConnectedToInternet` — a flaky signal or an unreachable backend much more commonly
    /// surfaces as `.cannotConnectToHost`, `.cannotFindHost`, `.dnsLookupFailed`,
    /// `.networkConnectionLost`, `.dataNotAllowed`, etc. Treating only the first two codes as
    /// retryable meant every other "couldn't reach the backend" failure was wrongly classified as
    /// permanent (`isRetryable == false`, since a `URLError`'s raw `errorCode` is always negative and
    /// so never matches the `500..<600` range `isRetryable` checks) — surfacing the user-facing
    /// error banner instead of queuing the record for automatic retry (ADR-0028). Every connection-
    /// level failure is therefore retryable here; only genuine TLS/certificate trust failures are
    /// still surfaced as real, non-retryable errors — those are a security signal (see
    /// security.instructions.md — ATS/TLS) that must never be silently treated as "just offline".
    private static func mapURLError(_ error: URLError) -> APIError {
        switch error.code {
        case .timedOut:
            return .timedOut
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
            .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected,
            .clientCertificateRequired, .appTransportSecurityRequiresSecureConnection:
            return .response(status: error.errorCode, details: nil)
        default:
            // Every other transport-level failure — no HTTP response was received at all — is
            // treated as offline/retryable: `.notConnectedToInternet`, `.networkConnectionLost`,
            // `.cannotConnectToHost`, `.cannotFindHost`, `.dnsLookupFailed`, `.dataNotAllowed`,
            // `.internationalRoamingOff`, `.cannotLoadFromNetwork`, `.resourceUnavailable`, etc.
            return .offline
        }
    }
}

// MARK: - Client-side precondition checks (ADR-0025 "Checks before sending")

/// Pure, shared validation for values the Catch Recording Service connector must check **before**
/// sending a request — nothing is sent over the network if one of these fails, so a bad call-site
/// value never reaches the service or wastes a request. Every failure throws
/// `APIError.invalidRequest`, which `isRetryable` reports as `false` (see `APIError.swift`).
nonisolated enum CatchRecordRequestValidation {
    /// `If-Match`/section-save/abandon/submit/edit-start all require a `version` of at least 1 —
    /// the service's own `version` field is documented as `minimum: 1`.
    static func validateVersion(_ version: Int) throws {
        guard version >= 1 else {
            throw APIError.invalidRequest(reason: "version must be at least 1, got \(version)")
        }
    }

    /// `limit` (listing/history) must be within the service's documented `1...100` bound.
    static func validateLimit(_ limit: Int?) throws {
        guard let limit else { return }
        guard (1...100).contains(limit) else {
            throw APIError.invalidRequest(reason: "limit must be between 1 and 100, got \(limit)")
        }
    }

    /// `submissionNumber` must be within the service's documented `1...1000` bound.
    static func validateSubmissionNumber(_ submissionNumber: Int) throws {
        guard (1...1000).contains(submissionNumber) else {
            throw APIError.invalidRequest(reason: "submissionNumber must be between 1 and 1000, got \(submissionNumber)")
        }
    }

    /// `Idempotency-Key`, when supplied, must be `1...200` characters — matches the service's own
    /// documented/enforced limit (`MAX_IDEMPOTENCY_KEY_LENGTH` in its `idempotency-key.js`), not the
    /// app's earlier, looser `256` guess (see ADR-0028 addendum "Safe retries against a real
    /// backend").
    static func validateIdempotencyKey(_ key: String?) throws {
        guard let key else { return }
        guard (1...200).contains(key.count) else {
            throw APIError.invalidRequest(reason: "Idempotency-Key must be 1 to 200 characters, got \(key.count)")
        }
    }

    /// `PUT` (complete replacement) is capped at 1 MiB by the service.
    static func validateReplacementPayloadSize(_ data: Data) throws {
        let oneMebibyte = 1024 * 1024
        guard data.count <= oneMebibyte else {
            throw APIError.invalidRequest(reason: "complete replacement payload exceeds 1 MiB (\(data.count) bytes)")
        }
    }

    /// A path-segment resource id (e.g. `catchRecordId`) must be non-empty and must not be `.`/`..`
    /// — defence in depth against a malformed/malicious value ever reaching a URL path segment,
    /// even though every current caller already sources this value from a trusted server response
    /// (ADR-0029 §3; mirrors the service's own equivalent client-side-boundary discipline).
    static func validateResourceID(_ id: String) throws {
        guard !id.isEmpty, id != ".", id != ".." else {
            throw APIError.invalidRequest(reason: "resource id must be a non-empty, non-relative path segment")
        }
    }
}
