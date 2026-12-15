//
//  APIConfigurationTests.swift
//  record-catchTests
//
//  Covers APIConfiguration's Info.plist resolution and scheme validation (see ADR-0020 §2,
//  consolidated by ADR-0030). 100% coverage target — this is a security-relevant / error-handling
//  path.
//

import XCTest
@testable import record_catch

final class APIConfigurationTests: XCTestCase {

    /// In-memory `InfoDictionaryProviding` double so tests don't depend on any real bundle's
    /// Info.plist (avoids subclassing `Bundle`, which Foundation does not support reliably).
    private struct FakeInfoDictionary: InfoDictionaryProviding {
        var values: [String: Any] = [:]
        func object(forInfoDictionaryKey key: String) -> Any? {
            values[key]
        }
    }

    private func makeBundle(backendBaseURL: Any?) -> FakeInfoDictionary {
        var bundle = FakeInfoDictionary()
        if let backendBaseURL {
            bundle.values["MMOCRAppConfig"] = ["BACKEND_BASE_URL": backendBaseURL]
        }
        return bundle
    }

    func test_init_succeeds_withValidHTTPSURL() throws {
        let bundle = makeBundle(backendBaseURL: "https://api.example.com")

        let configuration = try APIConfiguration(bundle: bundle, allowsInsecureHTTP: false)

        XCTAssertEqual(configuration.baseURL.absoluteString, "https://api.example.com")
    }

    func test_init_succeeds_withHTTPURL_whenInsecureHTTPAllowed() throws {
        let bundle = makeBundle(backendBaseURL: "http://localhost:3002")

        let configuration = try APIConfiguration(bundle: bundle, allowsInsecureHTTP: true)

        XCTAssertEqual(configuration.baseURL.absoluteString, "http://localhost:3002")
    }

    func test_init_throwsInvalidConfiguration_whenKeyMissing() {
        let bundle = makeBundle(backendBaseURL: nil)

        XCTAssertThrowsError(try APIConfiguration(bundle: bundle, allowsInsecureHTTP: true)) {
            XCTAssertEqual($0 as? APIError, .invalidConfiguration)
        }
    }

    func test_init_throwsInvalidConfiguration_whenValueBlank() {
        let bundle = makeBundle(backendBaseURL: "   ")

        XCTAssertThrowsError(try APIConfiguration(bundle: bundle, allowsInsecureHTTP: true)) {
            XCTAssertEqual($0 as? APIError, .invalidConfiguration)
        }
    }

    func test_init_throwsInvalidConfiguration_whenValueMalformed() {
        // A string with only whitespace/control characters fails `URL(string:)`.
        let bundle = makeBundle(backendBaseURL: "\n\t")

        XCTAssertThrowsError(try APIConfiguration(bundle: bundle, allowsInsecureHTTP: true)) {
            XCTAssertEqual($0 as? APIError, .invalidConfiguration)
        }
    }

    func test_init_throwsInvalidConfiguration_forHTTPURL_whenInsecureHTTPNotAllowed() {
        // Simulates a non-DEBUG (Release) build encountering a plain-HTTP base URL.
        let bundle = makeBundle(backendBaseURL: "http://localhost:3002")

        XCTAssertThrowsError(try APIConfiguration(bundle: bundle, allowsInsecureHTTP: false)) {
            XCTAssertEqual($0 as? APIError, .invalidConfiguration)
        }
    }

    func test_init_throwsInvalidConfiguration_whenConfigDictionaryMissing() {
        let bundle = FakeInfoDictionary()

        XCTAssertThrowsError(try APIConfiguration(bundle: bundle, allowsInsecureHTTP: true)) {
            XCTAssertEqual($0 as? APIError, .invalidConfiguration)
        }
    }

    func test_init_throwsInvalidConfiguration_whenConfigDictionaryWrongType() {
        var bundle = FakeInfoDictionary()
        bundle.values["MMOCRAppConfig"] = "not-a-dictionary"

        XCTAssertThrowsError(try APIConfiguration(bundle: bundle, allowsInsecureHTTP: true)) {
            XCTAssertEqual($0 as? APIError, .invalidConfiguration)
        }
    }

    func test_init_throwsInvalidConfiguration_whenBaseURLKeyMissingFromConfig() {
        var bundle = FakeInfoDictionary()
        bundle.values["MMOCRAppConfig"] = ["OTHER_KEY": "value"]

        XCTAssertThrowsError(try APIConfiguration(bundle: bundle, allowsInsecureHTTP: true)) {
            XCTAssertEqual($0 as? APIError, .invalidConfiguration)
        }
    }

    func test_init_throwsInvalidConfiguration_whenBaseURLEmpty() {
        // The build phase writes an empty string for a schema key with no local value.
        let bundle = makeBundle(backendBaseURL: "")

        XCTAssertThrowsError(try APIConfiguration(bundle: bundle, allowsInsecureHTTP: true)) {
            XCTAssertEqual($0 as? APIError, .invalidConfiguration)
        }
    }

    func test_init_throwsInvalidConfiguration_whenOnlyLegacyKeyPresent() {
        // The retired `API_BASE_URL`/flat `APIBaseURL` keys must never be read.
        var bundle = FakeInfoDictionary()
        bundle.values["MMOCRAppConfig"] = ["API_BASE_URL": "https://api.example.com"]
        bundle.values["APIBaseURL"] = "https://api.example.com"

        XCTAssertThrowsError(try APIConfiguration(bundle: bundle, allowsInsecureHTTP: true)) {
            XCTAssertEqual($0 as? APIError, .invalidConfiguration)
        }
    }

    func test_isAcceptableScheme_alwaysAcceptsHTTPS() {
        XCTAssertTrue(APIConfiguration.isAcceptableScheme("https", allowsInsecureHTTP: false))
        XCTAssertTrue(APIConfiguration.isAcceptableScheme("https", allowsInsecureHTTP: true))
        XCTAssertTrue(APIConfiguration.isAcceptableScheme("HTTPS", allowsInsecureHTTP: false))
    }

    func test_isAcceptableScheme_rejectsHTTP_whenInsecureHTTPNotAllowed() {
        XCTAssertFalse(APIConfiguration.isAcceptableScheme("http", allowsInsecureHTTP: false))
    }

    func test_isAcceptableScheme_acceptsHTTP_whenInsecureHTTPAllowed() {
        XCTAssertTrue(APIConfiguration.isAcceptableScheme("http", allowsInsecureHTTP: true))
    }

    // MARK: init(bundle:) convenience initialiser — resolves `allowsInsecureHTTP` from `#if DEBUG`.
    // The test target itself always compiles DEBUG, so `allowsInsecureHTTP` resolves `true` here;
    // this still exercises the convenience initialiser's forwarding to the designated one (see
    // `init(bundle:allowsInsecureHTTP:)` above), which is otherwise never called in this suite.

    func test_init_bundleOnly_succeeds_withHTTPURL() throws {
        let bundle = makeBundle(backendBaseURL: "http://localhost:3002")

        let configuration = try APIConfiguration(bundle: bundle)

        XCTAssertEqual(configuration.baseURL.absoluteString, "http://localhost:3002")
    }

    func test_init_bundleOnly_throwsInvalidConfiguration_whenKeyMissing() {
        let bundle = makeBundle(backendBaseURL: nil)

        XCTAssertThrowsError(try APIConfiguration(bundle: bundle)) {
            XCTAssertEqual($0 as? APIError, .invalidConfiguration)
        }
    }

    // MARK: Trailing-slash stripping (defensive — every route builder appends its own leading `/`)

    /// A pasted config value carrying a trailing slash (e.g. `.../catch-record-service/`) must not
    /// survive into `baseURL` — every route builder (`CatchRecordEndpoint`/`ReferenceDataEndpoint`)
    /// appends its own leading-`/`-prefixed path segments, so a trailing slash left in would produce
    /// a doubled `//` in every assembled request URL.
    func test_init_stripsASingleTrailingSlash_fromTheBaseURL() throws {
        let bundle = makeBundle(backendBaseURL: "https://api.example.com/catch-record-service/")

        let configuration = try APIConfiguration(bundle: bundle, allowsInsecureHTTP: false)

        XCTAssertEqual(configuration.baseURL.absoluteString, "https://api.example.com/catch-record-service")
    }

    /// Defensive: strips *every* trailing slash, not just one, in case of a doubled paste.
    func test_init_stripsMultipleTrailingSlashes_fromTheBaseURL() throws {
        let bundle = makeBundle(backendBaseURL: "https://api.example.com/catch-record-service///")

        let configuration = try APIConfiguration(bundle: bundle, allowsInsecureHTTP: false)

        XCTAssertEqual(configuration.baseURL.absoluteString, "https://api.example.com/catch-record-service")
    }

    /// A base URL with no path at all (bare host) is left unchanged — there is no trailing slash to
    /// strip, and the result must still be usable as a base for route assembly.
    func test_init_leavesABareHostURL_unchanged() throws {
        let bundle = makeBundle(backendBaseURL: "https://api.example.com")

        let configuration = try APIConfiguration(bundle: bundle, allowsInsecureHTTP: false)

        XCTAssertEqual(configuration.baseURL.absoluteString, "https://api.example.com")
    }

    /// End-to-end: a catch-record route built against a trailing-slash base URL assembles to the
    /// same single-slash path as one built against the already-clean equivalent (see
    /// `CatchRecordEndpointTests` for the route-builder's own coverage of this join).
    func test_init_trailingSlashBaseURL_assemblesTheSameCatchRecordRoute_asACleanOne() throws {
        let trailingSlashBundle = makeBundle(backendBaseURL: "https://api.example.com/catch-record-service/")
        let cleanBundle = makeBundle(backendBaseURL: "https://api.example.com/catch-record-service")

        let trailingSlashConfiguration = try APIConfiguration(bundle: trailingSlashBundle, allowsInsecureHTTP: false)
        let cleanConfiguration = try APIConfiguration(bundle: cleanBundle, allowsInsecureHTTP: false)

        let trailingSlashRequest = makeCatchRecordRequest(route: .listCatchRecords(limit: nil, status: nil), baseURL: trailingSlashConfiguration.baseURL, bearerToken: nil)
        let cleanRequest = makeCatchRecordRequest(route: .listCatchRecords(limit: nil, status: nil), baseURL: cleanConfiguration.baseURL, bearerToken: nil)

        XCTAssertEqual(trailingSlashRequest.url, cleanRequest.url)
        XCTAssertEqual(trailingSlashRequest.url?.absoluteString, "https://api.example.com/catch-record-service/v1/catch-records")
    }

    /// Same end-to-end check for a reference-data route, confirming the stripping fix benefits both
    /// connectors that share `APIConfiguration` (ADR-0018/ADR-0025).
    func test_init_trailingSlashBaseURL_assemblesTheSameReferenceDataRoute_asACleanOne() throws {
        let trailingSlashBundle = makeBundle(backendBaseURL: "https://api.example.com/reference-data-service/")
        let cleanBundle = makeBundle(backendBaseURL: "https://api.example.com/reference-data-service")

        let trailingSlashConfiguration = try APIConfiguration(bundle: trailingSlashBundle, allowsInsecureHTTP: false)
        let cleanConfiguration = try APIConfiguration(bundle: cleanBundle, allowsInsecureHTTP: false)

        let trailingSlashRequest = makeReferenceDataRequest(baseURL: trailingSlashConfiguration.baseURL, dataset: .vessels, bearerToken: nil)
        let cleanRequest = makeReferenceDataRequest(baseURL: cleanConfiguration.baseURL, dataset: .vessels, bearerToken: nil)

        XCTAssertEqual(trailingSlashRequest.url, cleanRequest.url)
        XCTAssertEqual(trailingSlashRequest.url?.absoluteString, "https://api.example.com/reference-data-service/api/v1/reference-data/vessels")
    }

    // MARK: init(bundle:service:) — appends each service's fixed path prefix (ADR-0030).

    func test_init_service_referenceData_appendsFixedPathPrefix() throws {
        let bundle = makeBundle(backendBaseURL: "https://gateway.example.gov.uk")

        let configuration = try APIConfiguration(bundle: bundle, service: .referenceData, allowsInsecureHTTP: false)

        XCTAssertEqual(configuration.baseURL.absoluteString, "https://gateway.example.gov.uk/reference-data-service")
    }

    func test_init_service_catchRecord_appendsFixedPathPrefix() throws {
        let bundle = makeBundle(backendBaseURL: "https://gateway.example.gov.uk")

        let configuration = try APIConfiguration(bundle: bundle, service: .catchRecord, allowsInsecureHTTP: false)

        XCTAssertEqual(configuration.baseURL.absoluteString, "https://gateway.example.gov.uk/catch-recording-service")
    }

    func test_init_service_bundleOnly_appendsFixedPathPrefix() throws {
        // The test target always compiles DEBUG — exercises the convenience initialiser's
        // forwarding to `init(bundle:service:allowsInsecureHTTP:)`.
        let bundle = makeBundle(backendBaseURL: "http://localhost:3002")

        let configuration = try APIConfiguration(bundle: bundle, service: .catchRecord)

        XCTAssertEqual(configuration.baseURL.absoluteString, "http://localhost:3002/catch-recording-service")
    }

    func test_init_service_throwsInvalidConfiguration_whenBaseURLNotConfigured() {
        let bundle = makeBundle(backendBaseURL: nil)

        XCTAssertThrowsError(try APIConfiguration(bundle: bundle, service: .referenceData, allowsInsecureHTTP: true)) {
            XCTAssertEqual($0 as? APIError, .invalidConfiguration)
        }
    }

    func test_init_service_throwsInvalidConfiguration_forHTTPURL_whenInsecureHTTPNotAllowed() {
        let bundle = makeBundle(backendBaseURL: "http://localhost:3002")

        XCTAssertThrowsError(try APIConfiguration(bundle: bundle, service: .catchRecord, allowsInsecureHTTP: false)) {
            XCTAssertEqual($0 as? APIError, .invalidConfiguration)
        }
    }
}
