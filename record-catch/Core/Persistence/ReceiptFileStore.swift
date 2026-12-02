//
//  ReceiptFileStore.swift
//  record-catch
//
//  Writes a downloaded submission-receipt PDF (ADR-0029) to a private, per-download temporary
//  folder, protected at rest, and removes it again once the share sheet has been dismissed. Never
//  the app's permanent on-device store — a receipt is re-downloadable, so nothing is lost by
//  deleting it promptly (DEFRA data minimisation, security.instructions.md).
//

import Foundation

/// Writes/removes submission-receipt files under `<rootDirectory>/Receipts/<uuid>/<fileName>`.
///
/// A fresh, randomly-named subfolder per download keeps concurrent/repeated downloads from
/// colliding, and makes "delete everything under this one download's folder" (`removeDownloadFolder
/// (for:)`) safe without touching any other download's file.
nonisolated struct ReceiptFileStore: Sendable {
    private static let receiptsDirectoryName = "Receipts"

    /// Defaults to the system temporary directory; overridable so tests never write into the real
    /// one and so `removeAllReceipts()` at app launch has an injectable root too.
    let rootDirectory: URL

    init(rootDirectory: URL = FileManager.default.temporaryDirectory) {
        self.rootDirectory = rootDirectory
    }

    /// Writes `download`'s bytes to a new per-download folder, protected with
    /// `.completeFileProtection` (readable only once the device has been unlocked since boot — the
    /// same protection level `RecordCatchApp`'s on-device `ModelContainer` uses for catch-record
    /// data, security.instructions.md "data at rest").
    func save(_ download: SubmissionArtifactDownload, suggestedFileName: String) throws -> URL {
        let folder = receiptsRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fileURL = folder.appendingPathComponent(suggestedFileName, isDirectory: false)
        try download.data.write(to: fileURL, options: .completeFileProtection)
        return fileURL
    }

    /// Removes the entire per-download folder a previously-`save`d file lives in — called once the
    /// share sheet presenting it has been dismissed, so a shared/abandoned receipt never lingers on
    /// disk longer than the single presentation that needed it.
    func removeDownloadFolder(for fileURL: URL) {
        try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
    }

    /// Removes every receipt this store has ever written under `rootDirectory` — called once at app
    /// launch (`RecordCatchApp.init()`) as a backstop against a folder left behind by a killed app
    /// (e.g. the user force-quit mid-share, before `removeDownloadFolder(for:)` ran).
    func removeAllReceipts() {
        try? FileManager.default.removeItem(at: receiptsRoot)
    }

    /// A safe, filesystem-friendly file name derived from a catch record reference number — strips
    /// every character other than letters/digits/hyphens so the reference can never inject a path
    /// separator or other unexpected filesystem content.
    static func fileName(forReferenceNumber referenceNumber: String) -> String {
        let sanitised = referenceNumber.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        let safeValue = sanitised.isEmpty ? "receipt" : sanitised
        return "catch-record-\(safeValue).pdf"
    }

    private var receiptsRoot: URL {
        rootDirectory.appendingPathComponent(Self.receiptsDirectoryName, isDirectory: true)
    }
}
