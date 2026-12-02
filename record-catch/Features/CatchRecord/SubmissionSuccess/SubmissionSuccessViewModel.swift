import Foundation

/// View model for the final "Your catch record has been submitted" screen.
///
/// Reached once the submission queue accepts the record (see `CheckYourAnswersViewModel.submit
/// (isOnline:)`). Owns two intents: "View your catch records" (returns to Home), and "Download PDF"
/// — downloads this submission's immutable PDF receipt and hands the resulting file URL to the view
/// to present in the system share sheet (ADR-0029).
@MainActor
@Observable
final class SubmissionSuccessViewModel {

    /// The three ways `downloadReceipt(using:isOnline:)` can end other than success — never a
    /// separate "not ready yet" state, because the PDF is generated synchronously during submit
    /// (see ADR-0029 §2/§5): a failure straight after reaching this screen is always genuine.
    enum ReceiptDownloadFailureReason: Equatable {
        /// Checked **before** any network call — never attempts to send while offline.
        case offline
        /// `401`/`403` — an expired/insufficiently-privileged session.
        case session
        /// Every other failure (`5xx`, decoding/content-type/size rejection, a misconfigured
        /// backend, or any non-`APIError` failure writing the file to disk).
        case generic
    }

    /// The download's current state. Every path ends in one of these four — never an indefinite
    /// spinner (swift-swiftui.instructions.md "offline-first": every state is explicit).
    enum ReceiptDownloadState: Equatable {
        case idle
        case downloading
        case ready(URL)
        case failed(ReceiptDownloadFailureReason)
    }

    /// The reference number of the just-submitted catch record, shown in the confirmation panel.
    let referenceNumber: String
    /// Identifies this submission's artifacts on the Catch Recording Service (ADR-0029) — `nil`
    /// only in the defensive case where the submission coordinator could not resolve one, in which
    /// case `canDownloadReceipt` is `false` and the view hides the "Download PDF" button entirely
    /// (never shown disabled — GOV.UK Design System discourages disabled buttons, and a hidden
    /// control never leaves the user stuck looking at something they can't use).
    let receipt: SubmissionReceiptLocator?

    private(set) var downloadState: ReceiptDownloadState = .idle

    private let router: CatchRecordRouter

    init(referenceNumber: String, receipt: SubmissionReceiptLocator? = nil, router: CatchRecordRouter) {
        self.referenceNumber = referenceNumber
        self.receipt = receipt
        self.router = router
    }

    /// Whether the "Download PDF" button should be shown at all.
    var canDownloadReceipt: Bool { receipt != nil }

    /// Returns to Home, clearing the whole journey stack — there is nothing to go "back" to once
    /// a record has been submitted.
    func viewCatchRecords() {
        router.popToRoot()
    }

    /// Downloads the receipt, or retries after a previous failure — the same action re-attempts
    /// the download, so no separate "retry" control is needed.
    ///
    /// - Parameters:
    ///   - downloader: injected so the view supplies the live `\.submissionReceiptDownloader`
    ///     (mirrors how `CheckYourAnswersView` passes `connectivityMonitor?.isOnline` into
    ///     `submit(isOnline:)` rather than storing the environment value at `init`).
    ///   - isOnline: the device's connectivity at the moment "Download PDF" is tapped. `nil`/absent
    ///     is treated as online, matching `OfflineBanner`'s convention.
    func downloadReceipt(using downloader: any SubmissionReceiptDownloading, isOnline: Bool = true) async {
        guard let receipt, downloadState != .downloading else { return }

        guard isOnline else {
            downloadState = .failed(.offline)
            return
        }

        downloadState = .downloading
        do {
            let url = try await downloader.downloadReceipt(locator: receipt, referenceNumber: referenceNumber)
            downloadState = .ready(url)
        } catch let error as APIError where error.isUnauthorized || error.isForbidden {
            downloadState = .failed(.session)
        } catch {
            // Every other failure — offline-mid-flight, timeout, 5xx, a decoding/content-type/size
            // rejection, a misconfigured backend, or a non-`APIError` file-write failure — is
            // `.generic`: none of them are the "you're offline" or "sign in again" cases above, and
            // all share the same "try again" recovery action.
            downloadState = .failed(.generic)
        }
    }

    /// Called once the share sheet presenting a successfully-downloaded receipt has been dismissed
    /// — removes the temporary file (never retained longer than its one presentation needs, see
    /// `ReceiptFileStore`) and resets the state so the button can be used again for a fresh
    /// download.
    func receiptShareSheetDismissed(fileStore: ReceiptFileStore) {
        if case .ready(let url) = downloadState {
            fileStore.removeDownloadFolder(for: url)
        }
        downloadState = .idle
    }
}
