import SwiftUI

/// "Remove a species caught with <gear>?" — tick one or more of the user's favourite species and
/// remove them from favourites. Mirrors `RemoveGearView` exactly.
///
/// Reached from "Remove species" on `RecordSpeciesWeightsView`, which always shows the link (that
/// screen only appears once the user has at least one favourite species — see
/// `RecordSpeciesWeightsViewModel.removeSpecies()`). A single "Save and continue" button (mirrors
/// `RemoveGearView`'s "Continue") validates a selection was made, then asks for destructive
/// confirmation (mirrors `DraftActionView`'s delete-draft confirmation) before removing the ticked
/// species from the on-device favourites store. When that empties this gear's recorded species
/// list, the journey continues on the Add-species screen instead of the now-empty weights screen;
/// otherwise it returns to the weights screen. There is no separate "Cancel" — the navigation
/// bar's back button returns with no changes, same as `RemoveGearView`.
struct RemoveSpeciesView: View {

    @Environment(AppLanguageStore.self) private var languageStore
    @State private var viewModel: RemoveSpeciesViewModel

    init(
        gear: GearOption,
        vessel: String,
        referenceNumber: String,
        router: CatchRecordRouter,
        favouriteSpecies: FavouriteSpeciesProviding,
        draft: CatchRecordDraft
    ) {
        _viewModel = State(wrappedValue: RemoveSpeciesViewModel(
            gear: gear,
            vessel: vessel,
            referenceNumber: referenceNumber,
            router: router,
            favouriteSpecies: favouriteSpecies,
            draft: draft
        ))
    }

    private let identifierPrefix = "CatchRecord.removeSpecies"

    var body: some View {
        ViewTemplate(title: "") {
            content
                .environment(\.locale, languageStore.language.locale)
        }
        .task { await viewModel.loadFavourites() }
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: AppSpacing.large) {
            Text(viewModel.referenceNumber)
                .font(AppTypography.bodySmall)
                .foregroundStyle(AppColors.textSecondary)
                .accessibilityIdentifier("\(identifierPrefix).referenceNumber")

            TitleText(text: heading)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("\(identifierPrefix).heading")

            ParagraphText(text: languageStore.localized("catchRecord.species.remove.body"))

            CheckboxGroup(
                options: viewModel.species.map {
                    CheckboxGroupOption(
                        id: $0.id,
                        title: $0.name,
                        accessibilityIdentifier: "\(identifierPrefix).option.\($0.id.lowercased())"
                    )
                },
                selectedIDs: Binding(
                    get: { viewModel.selectedIDs },
                    set: { newValue in
                        // `CheckboxGroup` owns per-option toggling internally via `toggle(_:)`;
                        // mirror that back into the view model so validation-error clearing runs.
                        let toggled = newValue.symmetricDifference(viewModel.selectedIDs)
                        toggled.forEach { viewModel.toggleSelection($0) }
                    }
                ),
                errorKey: viewModel.errorKey,
                groupAccessibilityIdentifier: "\(identifierPrefix).options",
                errorAccessibilityIdentifier: "\(identifierPrefix).error"
            )

            if viewModel.removeFailed {
                errorBanner
            }

            // Single primary button, mirroring `RemoveGearView`'s "Continue" — matches the
            // supplied reference design (no separate "Cancel"; the system back button on the
            // navigation bar already returns to the weights screen with no changes, same as
            // `RemoveGearView`).
            // The confirmation dialog is attached directly to "Save and continue" (rather than
            // to the screen's `ViewTemplate` wrapper) so its anchor rect is the button itself: on
            // regular-width layouts the system presents it as a popover pointing at the button,
            // not floating in the middle of the screen (mirrors `DraftActionView`).
            PrimaryButton(
                title: languageStore.localized("catchRecord.saveContinue"),
                isDisabled: viewModel.isRemoving
            ) {
                viewModel.delete()
            }
            .accessibilityIdentifier("\(identifierPrefix).saveContinue")
            .confirmationDialog(
                languageStore.localized("catchRecord.species.remove.confirm.title"),
                isPresented: Binding(
                    get: { viewModel.showDeleteConfirmation },
                    set: { if !$0 { viewModel.cancelDelete() } }
                ),
                titleVisibility: .visible
            ) {
                Button(languageStore.localized("catchRecord.species.remove.confirm.confirm"), role: .destructive) {
                    Task { await viewModel.confirmDelete() }
                }
                .accessibilityIdentifier("\(identifierPrefix).confirmDelete")

                Button(languageStore.localized("catchRecord.species.remove.confirm.cancel"), role: .cancel) {
                    viewModel.cancelDelete()
                }
                .accessibilityIdentifier("\(identifierPrefix).cancelDeleteConfirm")
            } message: {
                Text(languageStore.localized("catchRecord.species.remove.confirm.message"))
            }
        }
    }

    private var heading: String {
        String(
            format: languageStore.localized("catchRecord.species.remove.heading"),
            viewModel.gear.name
        )
    }

    private var errorBanner: some View {
        let message = languageStore.localized("catchRecord.species.remove.removeFailed")
        return HStack(alignment: .top, spacing: AppSpacing.xSmall) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(AppColors.errorRed)
                .accessibilityHidden(true)
            Text(message)
                .font(AppTypography.error)
                .foregroundStyle(AppColors.errorRed)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(languageStore.localized("a11y.errorPrefix")) \(message)")
        .accessibilityIdentifier("\(identifierPrefix).removeError")
    }
}

#Preview("English") {
    RemoveSpeciesView(
        gear: .seineNets,
        vessel: "ACHILLES",
        referenceNumber: "A1234520260727150815",
        router: CatchRecordRouter(),
        favouriteSpecies: StubFavouriteSpeciesProvider(initialFavourites: [.atlanticCod]),
        draft: CatchRecordDraft()
    )
    .environment(AppLanguageStore.preview)
}

#Preview("Welsh") {
    RemoveSpeciesView(
        gear: .seineNets,
        vessel: "ACHILLES",
        referenceNumber: "A1234520260727150815",
        router: CatchRecordRouter(),
        favouriteSpecies: StubFavouriteSpeciesProvider(initialFavourites: [.atlanticCod]),
        draft: CatchRecordDraft()
    )
    .environment({
        let store = AppLanguageStore.preview
        store.language = .welsh
        return store
    }())
}

#Preview("Max Dynamic Type") {
    RemoveSpeciesView(
        gear: .seineNets,
        vessel: "ACHILLES",
        referenceNumber: "A1234520260727150815",
        router: CatchRecordRouter(),
        favouriteSpecies: StubFavouriteSpeciesProvider(initialFavourites: [.atlanticCod]),
        draft: CatchRecordDraft()
    )
    .environment(AppLanguageStore.preview)
    .environment(\.dynamicTypeSize, .accessibility5)
}
