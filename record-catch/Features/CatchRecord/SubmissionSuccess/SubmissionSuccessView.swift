import SwiftUI

/// "Your catch record has been submitted" — the final screen in the "Create a catch record"
/// journey, reached once the submission queue accepts the record.
///
/// Leads with the green `ConfirmationPanel`, then a "What happens next" bullet list, "View your
/// catch records" (returns to Home via `popToRoot()`), and — when a `SubmissionReceiptLocator` is
/// available (ADR-0029) — a secondary "Download PDF" button that downloads this submission's PDF
/// receipt and opens the system share sheet. The button is hidden entirely, never shown disabled,
/// when no locator is available (see `SubmissionSuccessViewModel.canDownloadReceipt`).
struct SubmissionSuccessView: View {

    @Environment(AppLanguageStore.self) private var languageStore
    @Environment(\.connectivityMonitor) private var connectivityMonitor
    @Environment(\.submissionReceiptDownloader) private var receiptDownloader
    @State private var viewModel: SubmissionSuccessViewModel
    @State private var isShowingShareSheet = false

    private let fileStore = ReceiptFileStore()

    init(referenceNumber: String, receipt: SubmissionReceiptLocator? = nil, router: CatchRecordRouter) {
        _viewModel = State(wrappedValue: SubmissionSuccessViewModel(referenceNumber: referenceNumber, receipt: receipt, router: router))
    }

    private let identifierPrefix = "CatchRecord.submissionSuccess"

    var body: some View {
        ViewTemplate(title: "") {
            content
                .environment(\.locale, languageStore.language.locale)
        }
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: AppSpacing.large) {
            ConfirmationPanel(
                headingKey: "catchRecord.submissionSuccess.heading",
                referenceLabelKey: "catchRecord.submissionSuccess.referenceLabel",
                referenceNumber: viewModel.referenceNumber,
                accessibilityIdentifierPrefix: identifierPrefix
            )

            Text(languageStore.localized("catchRecord.submissionSuccess.whatHappensNext"))
                .font(AppTypography.footerHeading)
                .foregroundStyle(AppColors.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("\(identifierPrefix).whatHappensNextHeading")

            bulletList

            if case .failed(let reason) = viewModel.downloadState {
                downloadErrorBanner(for: reason)
            }

            PrimaryButton(title: languageStore.localized("catchRecord.submissionSuccess.viewRecords")) {
                viewModel.viewCatchRecords()
            }
            .accessibilityIdentifier("\(identifierPrefix).viewRecords")

            if viewModel.canDownloadReceipt {
                downloadPDFButton
            }
        }
        .onChange(of: viewModel.downloadState) { _, newState in
            switch newState {
            case .ready:
                isShowingShareSheet = true
                AccessibilityAnnouncer.announce(languageStore.localized("catchRecord.submissionSuccess.downloadPDF.ready"))
            case .downloading:
                AccessibilityAnnouncer.announce(languageStore.localized("catchRecord.submissionSuccess.downloadPDF.loading"))
            case .failed(let reason):
                AccessibilityAnnouncer.announce(
                    "\(languageStore.localized("a11y.errorPrefix")) \(downloadErrorMessage(for: reason))"
                )
            case .idle:
                break
            }
        }
        .sheet(isPresented: $isShowingShareSheet, onDismiss: {
            viewModel.receiptShareSheetDismissed(fileStore: fileStore)
        }) {
            if case .ready(let url) = viewModel.downloadState {
                ActivityShareSheet(activityItems: [url])
            }
        }
    }

    private var downloadPDFButton: some View {
        SecondaryButton(
            title: languageStore.localized("catchRecord.submissionSuccess.downloadPDF"),
            isLoading: viewModel.downloadState == .downloading,
            loadingAccessibilityLabel: languageStore.localized("catchRecord.submissionSuccess.downloadPDF.loading")
        ) {
            // `nil` (no monitor configured, e.g. an unconfigured preview) is treated as online,
            // matching `OfflineBanner`'s/`CheckYourAnswersView`'s convention.
            Task { await viewModel.downloadReceipt(using: receiptDownloader, isOnline: connectivityMonitor?.isOnline ?? true) }
        }
        .accessibilityHint(languageStore.localized("catchRecord.submissionSuccess.downloadPDF.hint"))
        .accessibilityIdentifier("\(identifierPrefix).downloadPDF")
    }

    private func downloadErrorBanner(for reason: SubmissionSuccessViewModel.ReceiptDownloadFailureReason) -> some View {
        HStack(alignment: .top, spacing: AppSpacing.xSmall) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(AppColors.errorRed)
                .accessibilityHidden(true)
            Text(downloadErrorMessage(for: reason))
                .font(AppTypography.error)
                .foregroundStyle(AppColors.errorRed)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(languageStore.localized("a11y.errorPrefix")) \(downloadErrorMessage(for: reason))")
        .accessibilityIdentifier("\(identifierPrefix).downloadPDF.error")
    }

    private func downloadErrorMessage(for reason: SubmissionSuccessViewModel.ReceiptDownloadFailureReason) -> String {
        switch reason {
        case .offline:
            return languageStore.localized("catchRecord.submissionSuccess.downloadPDF.error.offline")
        case .session:
            return languageStore.localized("catchRecord.submissionSuccess.downloadPDF.error.session")
        case .generic:
            return languageStore.localized("catchRecord.submissionSuccess.downloadPDF.error.generic")
        }
    }

    /// The four bullet points explaining what happens next.
    private var bulletList: some View {
        VStack(alignment: .leading, spacing: AppSpacing.small) {
            bulletRow(languageStore.localized("catchRecord.submissionSuccess.bullet.received"))
            bulletRow(languageStore.localized("catchRecord.submissionSuccess.bullet.email"))
            bulletRow(languageStore.localized("catchRecord.submissionSuccess.bullet.view"))
            bulletRow(languageStore.localized("catchRecord.submissionSuccess.bullet.save"))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(identifierPrefix).bulletList")
    }

    private func bulletRow(_ text: String) -> some View {
        HStack(alignment: .top, spacing: AppSpacing.xSmall) {
            Text("•")
                .font(AppTypography.body)
                .foregroundStyle(AppColors.textPrimary)
                .accessibilityHidden(true)
            Text(text)
                .font(AppTypography.body)
                .foregroundStyle(AppColors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

#Preview("English") {
    SubmissionSuccessView(referenceNumber: "A1234520260727150815", receipt: .uiTestFixture, router: CatchRecordRouter())
        .environment(AppLanguageStore.preview)
}

#Preview("Welsh") {
    SubmissionSuccessView(referenceNumber: "A1234520260727150815", receipt: .uiTestFixture, router: CatchRecordRouter())
        .environment({
            let store = AppLanguageStore.preview
            store.language = .welsh
            return store
        }())
}

#Preview("Max Dynamic Type") {
    SubmissionSuccessView(referenceNumber: "A1234520260727150815", receipt: .uiTestFixture, router: CatchRecordRouter())
        .environment(AppLanguageStore.preview)
        .environment(\.dynamicTypeSize, .accessibility5)
}

#Preview("No receipt available (button hidden)") {
    SubmissionSuccessView(referenceNumber: "A1234520260727150815", router: CatchRecordRouter())
        .environment(AppLanguageStore.preview)
}
