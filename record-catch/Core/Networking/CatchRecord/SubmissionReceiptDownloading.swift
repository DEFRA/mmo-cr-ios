//
//  SubmissionReceiptDownloading.swift
//  record-catch
//
//  Seam for downloading one submission's PDF receipt to a local file (ADR-0029), composing
//  `CatchRecordServicing.downloadSubmissionArtifact(catchRecordId:submissionNumber:type:)` with
//  `ReceiptFileStore`. Defined as a protocol — rather than depending on the concrete
//  `CatchRecordReceiptDownloader` everywhere — so `SubmissionSuccessView` can be previewed/UI-tested
//  without a real network, mirroring `CatchRecordSubmissionQueuing`/`ConnectivityMonitoring`.
//

import SwiftUI

/// Downloads the PDF receipt identified by `locator` and returns the local file URL it was written
/// to. `referenceNumber` is used only to name the saved file (`ReceiptFileStore.fileName
/// (forReferenceNumber:)`) — it plays no part in resolving *which* receipt is downloaded, that is
/// entirely `locator`'s job.
nonisolated protocol SubmissionReceiptDownloading: Sendable {
    func downloadReceipt(locator: SubmissionReceiptLocator, referenceNumber: String) async throws -> URL
}

/// Real implementation: downloads via the injected `CatchRecordServicing` and writes the result
/// through `ReceiptFileStore`. Under a `-uiTest*` launch, `CatchRecordServicesFactory` already
/// substitutes a `StubCatchRecordService` seeded with `SubmissionArtifactDownload.samplePDF` (see
/// its doc comment), so this same real downloader type writes a genuine, shareable file in UI tests
/// too — no separate UI-test-only downloader type is needed.
nonisolated struct CatchRecordReceiptDownloader: SubmissionReceiptDownloading {
    let service: any CatchRecordServicing
    var fileStore: ReceiptFileStore = ReceiptFileStore()

    func downloadReceipt(locator: SubmissionReceiptLocator, referenceNumber: String) async throws -> URL {
        let download = try await service.downloadSubmissionArtifact(
            catchRecordId: locator.catchRecordId,
            submissionNumber: locator.submissionNumber,
            type: .pdf
        )
        return try fileStore.save(download, suggestedFileName: ReceiptFileStore.fileName(forReferenceNumber: referenceNumber))
    }
}

/// Fixture-backed double for previews/tests — succeeds with a configured `SubmissionArtifactDownload`
/// (`.samplePDF` by default), written to disk via a real `ReceiptFileStore` so callers get a genuine,
/// presentable file URL without any network dependency.
nonisolated struct StubSubmissionReceiptDownloading: SubmissionReceiptDownloading {
    var download: SubmissionArtifactDownload = .samplePDF
    var fileStore: ReceiptFileStore = ReceiptFileStore()

    func downloadReceipt(locator _: SubmissionReceiptLocator, referenceNumber: String) async throws -> URL {
        try fileStore.save(download, suggestedFileName: ReceiptFileStore.fileName(forReferenceNumber: referenceNumber))
    }
}

/// Always-fails double — mirrors every other `Failing*` connector double in this app.
nonisolated struct FailingSubmissionReceiptDownloading: SubmissionReceiptDownloading {
    var error: APIError = .invalidConfiguration

    func downloadReceipt(locator _: SubmissionReceiptLocator, referenceNumber _: String) async throws -> URL {
        throw error
    }
}

private struct SubmissionReceiptDownloaderKey: EnvironmentKey {
    /// A safe, never-network-calling default (mirrors `CatchRecordSubmissionQueueKey`'s
    /// `StubCatchRecordSubmissionQueue` fallback) — an unconfigured preview/test context downloads a
    /// deterministic sample PDF rather than crashing or silently doing nothing.
    static let defaultValue: any SubmissionReceiptDownloading = StubSubmissionReceiptDownloading()
}

extension EnvironmentValues {
    /// The app-wide submission-receipt downloader, seeded from `CatchRecordReceiptDownloader` in
    /// `RecordCatchApp` (see ADR-0029).
    var submissionReceiptDownloader: any SubmissionReceiptDownloading {
        get { self[SubmissionReceiptDownloaderKey.self] }
        set { self[SubmissionReceiptDownloaderKey.self] = newValue }
    }
}
