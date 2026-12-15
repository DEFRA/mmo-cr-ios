//
//  CatchRecordServicesFactory.swift
//  record-catch
//
//  Composition-root wiring for the Catch Recording Service connector (ADR-0025), used by the
//  on-device submission queue (`CatchRecordSubmissionCoordinator`, ADR-0028).
//

import Foundation

/// Bundles the three Catch Recording Service connector protocols this app depends on, so a single
/// call site constructs all three consistently (same base URL, same token provider, same HTTP
/// client) rather than three independent call sites drifting apart.
struct CatchRecordServices {
    let catchRecords: any CatchRecordServicing
    let vesselFavourites: any VesselFavouritesServicing
    let platform: any CatchRecordPlatformServicing
}

enum CatchRecordServicesFactory {
    /// Builds the connector's three services.
    ///
    /// - Parameters:
    ///   - authenticator: Resolves the app's single shared `Authenticating` instance (see
    ///     `RootSessionCoordinator.sharedAuthenticator`) — bearer tokens are resolved from the
    ///     *same* signed-in MSAL session every other authenticated request in the app uses, never
    ///     a second, independent sign-in state.
    ///   - isUITesting: Defaults to `LaunchArguments.current.isUITesting`; injectable so tests can
    ///     exercise the `Stub*` branch deterministically without relaunching the process with a
    ///     `-uiTest*` argument (mirrors `ReferenceDataSyncCoordinator`'s own `isUITesting` seam).
    ///   - configuration: Defaults to resolving the Catch Recording Service's base URL (the shared
    ///     `BACKEND_BASE_URL` plus its `catch-recording-service` path prefix — ADR-0030) from
    ///     `Bundle.main`; injectable so tests can exercise the real-services branch without an
    ///     actual configured bundle.
    ///   - logSink: Where the "not configured" diagnostic below is written. Defaults to the
    ///     standard `OSLogNetworkLogSink` (`networking` category); injectable so tests can assert
    ///     the fallback is actually logged, never silent (DEFRA mobile "must log errors"
    ///     requirement — see security.instructions.md).
    /// - Returns: Real, network-backed services when the backend base URL is configured and this
    ///   is not a `-uiTest*` launch; `Stub*` services under `-uiTest*` (so XCUITest never depends
    ///   on live network access — mirrors `ReferenceDataSyncCoordinator.make`); `Failing*`
    ///   services — which throw `APIError.invalidConfiguration` from every method, a safe, visible
    ///   degradation rather than a crash — whenever the base URL is not yet configured for this
    ///   stage (see ADR-0025 "Placeholder base URL"). The fallback is always logged (never
    ///   silent): a misconfigured/unreachable backend must be diagnosable from device logs, not
    ///   just inferred from every submission staying queued (see
    ///   `CatchRecordSubmissionCoordinator`'s own logging of the resulting `invalidConfiguration`
    ///   failures).
    @MainActor
    static func make(
        authenticator: @escaping @MainActor () -> any Authenticating,
        isUITesting: Bool = LaunchArguments.current.isUITesting,
        configuration: (() throws -> APIConfiguration) = { try APIConfiguration(service: .catchRecord) },
        logSink: NetworkLogSink = OSLogNetworkLogSink()
    ) -> CatchRecordServices {
        guard !isUITesting else {
            return CatchRecordServices(
                catchRecords: StubCatchRecordService(
                    artifactDownload: .samplePDF,
                    error: LaunchArguments.current.contains(.catchRecordSubmissionSuccessDownloadFails)
                        ? APIError.response(status: 500, details: nil)
                        : nil
                ),
                vesselFavourites: StubVesselFavouritesService(),
                platform: StubCatchRecordPlatformService()
            )
        }

        guard let resolvedConfiguration = try? configuration() else {
            // Never a silent degradation: every submission/favourite/platform call will fail with
            // `APIError.invalidConfiguration` until this is fixed, and the submission queue treats
            // that identically to "genuinely offline" (ADR-0028) — so without this log line there
            // is no way to tell a misconfigured backend apart from a device that is simply offline.
            logSink.log(
                "Catch Recording Service backend not configured (MMOCRAppConfig.BACKEND_BASE_URL missing/invalid)"
                    + " — using FailingCatchRecordService"
            )
            return CatchRecordServices(
                catchRecords: FailingCatchRecordService(),
                vesselFavourites: FailingVesselFavouritesService(),
                platform: FailingCatchRecordPlatformService()
            )
        }

        let httpClient = URLSessionHTTPClient()
        let tokenProvider = MSALAccessTokenProvider(authenticator: authenticator)
        return CatchRecordServices(
            catchRecords: CatchRecordService(httpClient: httpClient, configuration: resolvedConfiguration, tokenProvider: tokenProvider),
            vesselFavourites: VesselFavouritesService(httpClient: httpClient, configuration: resolvedConfiguration, tokenProvider: tokenProvider),
            platform: CatchRecordPlatformService(httpClient: httpClient, configuration: resolvedConfiguration, tokenProvider: tokenProvider)
        )
    }
}
