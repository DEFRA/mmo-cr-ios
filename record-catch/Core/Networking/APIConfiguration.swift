//
//  APIConfiguration.swift
//  record-catch
//
//  Build-time API base URL resolution (ADR-0020 §2, consolidated by ADR-0030): reads Info.plist
//  MMOCRAppConfig.BACKEND_BASE_URL, written by the Debug build phase locally and by the release
//  pipeline for shipped builds — then appends the calling service's own fixed path suffix.
//

import Foundation

/// Minimal seam over "read a value out of an Info.plist-shaped dictionary", satisfied by `Bundle`
/// itself (see the `Bundle` conformance below) and by a lightweight test double — avoids
/// subclassing `Bundle`, which Foundation does not support reliably.
nonisolated protocol InfoDictionaryProviding: Sendable {
    func object(forInfoDictionaryKey key: String) -> Any?
}

extension Bundle: InfoDictionaryProviding {}

/// Resolves and validates the app's backend API base URL from `Bundle.main`'s Info.plist using the
/// `MMOCRAppConfig` dictionary defined in ADR-0020 §2.
///
/// The reference-data API and the Catch Recording Service (ADR-0025) are two separate backends
/// hosted behind the **same** gateway host, each under its own fixed path prefix. Rather than
/// configuring each service's full URL independently (two near-identical `CR_APP_CFG_*` values per
/// stage), the app configures **one** shared host (`BACKEND_BASE_URL`) and appends each service's
/// own path suffix in code — see `BackendService` and ADR-0030.
nonisolated struct APIConfiguration: Sendable {
    let baseURL: URL

    private static let configKey = "MMOCRAppConfig"
    /// The single `MMOCRAppConfig` key every backend service's base URL is resolved from (ADR-0030).
    /// Replaces the former `API_BASE_URL`/`CATCH_RECORD_API_BASE_URL` pair.
    private static let backendBaseURLKey = "BACKEND_BASE_URL"

    /// A backend service hosted behind the shared `BACKEND_BASE_URL` gateway host, identified by
    /// its own fixed path prefix (confirmed against the live CDP gateway — see ADR-0018's
    /// "gateway path prefix" note and ADR-0025 §7).
    ///
    /// `.catchRecord`'s prefix is `"catch-recording-service"` — **not** `"catch-record-service"`.
    /// The latter was this app's path prefix for a long time and silently routed every Catch
    /// Recording Service request to a non-existent CDP gateway resource, which manifests as an
    /// opaque `403` (`MissingAuthenticationTokenException`/`IncompleteSignatureException` from AWS
    /// API Gateway itself, never reaching the service) rather than a 404 — see
    /// `docs/dev-handoff/2026-12-catch-recording-service-403-gateway-misconfiguration.md` for the
    /// full investigation and how the wrong prefix was found (confirmed live against the dev CDP
    /// gateway: `/catch-recording-service/health` → `200`, `/catch-record-service/health` → `403`).
    enum BackendService: Sendable {
        case referenceData
        case catchRecord

        var pathPrefix: String {
            switch self {
            case .referenceData: return "reference-data-service"
            case .catchRecord: return "catch-recording-service"
            }
        }
    }

    /// - Parameters:
    ///   - bundle: Defaults to `Bundle.main`; overridable in tests via any `InfoDictionaryProviding`.
    ///   - service: Which backend's fixed path prefix to append to the resolved `BACKEND_BASE_URL`.
    /// - Throws: `APIError.invalidConfiguration` if `MMOCRAppConfig.BACKEND_BASE_URL` is missing,
    ///   blank, unparseable, or not `https` outside `DEBUG` (defence-in-depth, ADR-0020 §2).
    init(bundle: InfoDictionaryProviding = Bundle.main, service: BackendService) throws {
        #if DEBUG
        let allowsInsecureHTTP = true
        #else
        let allowsInsecureHTTP = false
        #endif
        try self.init(bundle: bundle, service: service, allowsInsecureHTTP: allowsInsecureHTTP)
    }

    /// As above, with the insecure-HTTP allowance supplied explicitly so the Release-configuration
    /// rejection path is unit-testable without needing an actual non-DEBUG build.
    init(bundle: InfoDictionaryProviding, service: BackendService, allowsInsecureHTTP: Bool) throws {
        let resolved = try Self.resolveBaseURL(bundle: bundle, allowsInsecureHTTP: allowsInsecureHTTP)
        self.baseURL = Self.appendingPathPrefix(service.pathPrefix, to: resolved)
    }

    /// Resolves the shared `BACKEND_BASE_URL` with **no** service path suffix appended — used where
    /// a caller supplies/compares a complete base URL directly (e.g. unit tests exercising a
    /// service's own request-building logic against an arbitrary configured host).
    /// - Parameter bundle: Defaults to `Bundle.main`; overridable in tests.
    /// - Throws: As above.
    init(bundle: InfoDictionaryProviding = Bundle.main) throws {
        #if DEBUG
        let allowsInsecureHTTP = true
        #else
        let allowsInsecureHTTP = false
        #endif
        try self.init(bundle: bundle, allowsInsecureHTTP: allowsInsecureHTTP)
    }

    /// Designated initialiser taking the insecure-HTTP allowance explicitly, with no service path
    /// suffix appended — see `init(bundle:)` above.
    init(bundle: InfoDictionaryProviding, allowsInsecureHTTP: Bool) throws {
        self.baseURL = try Self.resolveBaseURL(bundle: bundle, allowsInsecureHTTP: allowsInsecureHTTP)
    }

    /// Shared `BACKEND_BASE_URL` resolution/validation, used by every initialiser above.
    private static func resolveBaseURL(bundle: InfoDictionaryProviding, allowsInsecureHTTP: Bool) throws -> URL {
        guard
            let config = bundle.object(forInfoDictionaryKey: Self.configKey) as? [String: Any],
            let rawValue = config[Self.backendBaseURLKey] as? String,
            !rawValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let url = URL(string: rawValue),
            let scheme = url.scheme,
            Self.isAcceptableScheme(scheme, allowsInsecureHTTP: allowsInsecureHTTP)
        else {
            throw APIError.invalidConfiguration
        }
        return Self.strippingTrailingSlash(from: url)
    }

    /// Strips any trailing `/` characters from `url`'s path (e.g. a pasted
    /// `.../catch-record-service/` config value) so every route builder in this app — which always
    /// appends its own leading-`/`-prefixed path segments onto `baseURL` (see
    /// `CatchRecordEndpoint.swift`/`ReferenceDataEndpoint.swift`) — can never produce a doubled `//`
    /// in an assembled request URL. A no-op for a base URL with no trailing slash, and falls back to
    /// `url` unchanged in the (practically unreachable, since `url` is already known-valid at the
    /// call site above) case `URLComponents` cannot re-assemble the stripped path.
    private static func strippingTrailingSlash(from url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var path = components.path
        guard path.hasSuffix("/") else { return url }
        while path.hasSuffix("/") {
            path.removeLast()
        }
        components.path = path
        return components.url ?? url
    }

    /// Appends a fixed path prefix to an already-resolved base URL, mirroring
    /// `makeReferenceDataURL`/`makeCatchRecordURL`'s own path-appending convention
    /// (`URLComponents`, never string concatenation) so behaviour matches exactly.
    private static func appendingPathPrefix(_ prefix: String, to baseURL: URL) -> URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path += "/\(prefix)"
        return components?.url ?? baseURL
    }

    /// Pure scheme check: `https` is always acceptable; plain `http` is only acceptable when
    /// `allowsInsecureHTTP` is `true` (i.e. a DEBUG build — see ADR-0020 §2).
    static func isAcceptableScheme(_ scheme: String, allowsInsecureHTTP: Bool) -> Bool {
        if scheme.caseInsensitiveCompare("https") == .orderedSame {
            return true
        }
        return allowsInsecureHTTP && scheme.caseInsensitiveCompare("http") == .orderedSame
    }
}
