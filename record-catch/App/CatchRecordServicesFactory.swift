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
    /// The `MMOCRAppConfig` key the Catch Recording Service's base URL is read from — deliberately
    /// distinct from `API_BASE_URL` (the reference-data service's own address). See
    /// `Config/app-config.schema.json`/ADR-0025.
    private static let baseURLConfigKey = "CATCH_RECORD_API_BASE_URL"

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
    ///   - configuration: Defaults to resolving `CATCH_RECORD_API_BASE_URL` from `Bundle.main`;
    ///     injectable so tests can exercise the real-services branch without an actual configured
    ///     bundle.
    /// - Returns: Real, network-backed services when `CATCH_RECORD_API_BASE_URL` is configured and
    ///   this is not a `-uiTest*` launch; `Stub*` services under `-uiTest*` (so XCUITest never
    ///   depends on live network access — mirrors `ReferenceDataSyncCoordinator.make`); `Failing*`
    ///   services — which throw `APIError.invalidConfiguration` from every method, a safe, visible
    ///   degradation rather than a crash — whenever the base URL is not yet configured for this
    ///   stage (see ADR-0025 "Placeholder base URL").
    @MainActor
    static func make(
        authenticator: @escaping @MainActor () -> any Authenticating,
        isUITesting: Bool = LaunchArguments.current.isUITesting,
        configuration: (() throws -> APIConfiguration) = { try APIConfiguration(key: CatchRecordServicesFactory.baseURLConfigKey) }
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
