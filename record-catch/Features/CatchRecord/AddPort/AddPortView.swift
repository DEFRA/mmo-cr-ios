import SwiftUI

/// "Enter the port or closest port you set off from" — type-to-search a port and save it to
/// favourites.
///
/// Shown when the user has no favourite ports yet, and reached via a select screen's "Add port"
/// button. On save the chosen port is added to favourites and the journey returns to the
/// appropriate select screen (see `AddPortViewModel.completionRoute`).
struct AddPortView: View {

    @Environment(AppLanguageStore.self) private var languageStore
    @State private var viewModel: AddPortViewModel

    init(
        vessel: String,
        referenceNumber: String,
        returnPhase: SelectPortPhase?,
        router: CatchRecordRouter,
        portSearch: PortSearchProviding = BundledPortSearchProvider(),
        favouritePorts: FavouritePortsProviding
    ) {
        _viewModel = State(wrappedValue: AddPortViewModel(
            vessel: vessel,
            referenceNumber: referenceNumber,
            returnPhase: returnPhase,
            router: router,
            portSearch: portSearch,
            favouritePorts: favouritePorts
        ))
    }

    var body: some View {
        ViewTemplate(title: "") {
            content
                .environment(\.locale, languageStore.language.locale)
        }
        .task { await viewModel.loadPorts() }
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: AppSpacing.large) {
            Text(viewModel.referenceNumber)
                .font(AppTypography.bodySmall)
                .foregroundStyle(AppColors.textSecondary)
                .accessibilityIdentifier("CatchRecord.addPort.referenceNumber")

            TitleText(text: heading)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("CatchRecord.addPort.heading")

            SearchDropdownField(
                label: heading,
                // The heading above already states the question (see `AddSpeciesView`'s identical
                // pattern), so the field's own visible label would just repeat it — hidden here,
                // but still exposed to VoiceOver/Voice Control via the field's accessibility label.
                showsLabel: false,
                placeholder: languageStore.localized("catchRecord.addPort.search.placeholder"),
                options: viewModel.portNames,
                query: Binding(get: { viewModel.query }, set: { viewModel.query = $0 }),
                selectedOption: Binding(get: { viewModel.selectedName }, set: { viewModel.selectedName = $0 }),
                didAttemptSubmit: viewModel.didAttemptSubmit,
                submitAttempt: viewModel.submitAttempt,
                errorMessage: viewModel.validationMessage.map(languageStore.localized) ?? "",
                errorPrefix: languageStore.localized("a11y.errorPrefix"),
                errorAccessibilityIdentifier: "CatchRecord.addPort.error",
                resultsAnnouncement: { count in
                    count == 0
                        ? languageStore.localized("catchRecord.addPort.search.noResults")
                        : String(format: languageStore.localized("catchRecord.addPort.search.resultCount"), count)
                }
            )
            // No container-level `.accessibilityIdentifier` here: applying one to the whole
            // `SearchDropdownField` overrides each result row's own explicit identifier (see
            // `SearchDropdownField.resultIdentifier(for:)`), breaking UI-test lookup by row
            // identifier — diagnosed while building `CatchLocationManualEntryView`'s equivalent
            // screen (see its UI test for the root-cause detail).

            if viewModel.saveFailed {
                errorBanner
            }

            PrimaryButton(
                title: languageStore.localized("catchRecord.saveContinue"),
                isDisabled: viewModel.isSaving
            ) {
                Task { await viewModel.submit() }
            }
            .accessibilityIdentifier("CatchRecord.addPort.saveContinue")
        }
    }

    private var heading: String {
        languageStore.localized(viewModel.headingKey)
    }

    private var errorBanner: some View {
        HStack(alignment: .top, spacing: AppSpacing.xSmall) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(AppColors.errorRed)
                .accessibilityHidden(true)
            Text(languageStore.localized("catchRecord.addPort.saveFailed"))
                .font(AppTypography.error)
                .foregroundStyle(AppColors.errorRed)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(languageStore.localized("a11y.errorPrefix")) \(languageStore.localized("catchRecord.addPort.saveFailed"))"
        )
        .accessibilityIdentifier("CatchRecord.addPort.saveError")
    }
}

#Preview("English — no favourites") {
    AddPortView(vessel: "ACHILLES", referenceNumber: "A1234520260727150815", returnPhase: nil, router: CatchRecordRouter(), favouritePorts: StubFavouritePortsProvider())
        .environment(AppLanguageStore.preview)
}

#Preview("English — returning to add the return port") {
    AddPortView(vessel: "ACHILLES", referenceNumber: "A1234520260727150815", returnPhase: .return, router: CatchRecordRouter(), favouritePorts: StubFavouritePortsProvider())
        .environment(AppLanguageStore.preview)
}

#Preview("Welsh") {
    AddPortView(vessel: "ACHILLES", referenceNumber: "A1234520260727150815", returnPhase: nil, router: CatchRecordRouter(), favouritePorts: StubFavouritePortsProvider())
        .environment({
            let store = AppLanguageStore.preview
            store.language = .welsh
            return store
        }())
}

#Preview("Max Dynamic Type") {
    AddPortView(vessel: "ACHILLES", referenceNumber: "A1234520260727150815", returnPhase: nil, router: CatchRecordRouter(), favouritePorts: StubFavouritePortsProvider())
        .environment(AppLanguageStore.preview)
        .environment(\.dynamicTypeSize, .accessibility5)
}
