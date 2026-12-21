import SwiftUI

/// Screen 1 of "Create a catch record": what to do with an existing draft (unsent) record.
struct DraftActionView: View {

    @Environment(AppLanguageStore.self) private var languageStore
    @State private var viewModel: DraftActionViewModel

    init(
        row: SubmissionRow,
        router: CatchRecordRouter,
        draft: CatchRecordDraft = CatchRecordDraft(),
        draftStore: CatchRecordDraftStoring = InMemoryCatchRecordDraftStore(),
        favouritePorts: FavouritePortsProviding = StubFavouritePortsProvider(),
        favouriteGears: FavouriteGearProviding = StubFavouriteGearProvider(),
        vesselProvider: VesselProviding = SyncedVesselSearchProvider()
    ) {
        _viewModel = State(wrappedValue: DraftActionViewModel(
            row: row,
            router: router,
            draft: draft,
            draftStore: draftStore,
            resumeRouteProviders: DraftResumeRouteProviders(
                favouritePorts: favouritePorts,
                favouriteGears: favouriteGears
            ),
            referenceGeneration: DraftReferenceGeneration(vesselProvider: vesselProvider)
        ))
    }

    var body: some View {
        ViewTemplate(title: "") {
            content
                .environment(\.locale, languageStore.language.locale)
        }
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: AppSpacing.large) {
            TitleText(text: languageStore.localized("catchRecord.draftAction.heading"))
                .accessibilityAddTraits(.isHeader)

            RadioGroup(
                options: [
                    RadioGroupOption(
                        id: DraftActionOption.complete.id,
                        title: languageStore.localized("catchRecord.draftAction.option.complete"),
                        accessibilityIdentifier: "CatchRecord.draftAction.option.complete"
                    ),
                    RadioGroupOption(
                        id: DraftActionOption.delete.id,
                        title: languageStore.localized("catchRecord.draftAction.option.delete"),
                        accessibilityIdentifier: "CatchRecord.draftAction.option.delete"
                    )
                ],
                selectedID: selectionBinding,
                errorKey: viewModel.errorKey,
                groupAccessibilityIdentifier: "CatchRecord.draftAction.radioGroup",
                errorAccessibilityIdentifier: "CatchRecord.draftAction.error"
            )

            // The confirmation dialog is attached directly to "Save and continue" (rather than to
            // the screen's `ViewTemplate` wrapper) so its anchor rect is the button itself: on
            // regular-width layouts the system presents it as a popover pointing at the button,
            // not floating in the middle of the screen.
            PrimaryButton(title: languageStore.localized("catchRecord.saveContinue")) {
                viewModel.submit()
            }
            .accessibilityIdentifier("CatchRecord.draftAction.saveContinue")
            .confirmationDialog(
                languageStore.localized("catchRecord.draftAction.delete.title"),
                isPresented: Binding(
                    get: { viewModel.showDeleteConfirmation },
                    set: { if !$0 { viewModel.cancelDelete() } }
                ),
                titleVisibility: .visible
            ) {
                Button(languageStore.localized("catchRecord.draftAction.delete.confirm"), role: .destructive) {
                    viewModel.confirmDelete()
                }
                .accessibilityIdentifier("CatchRecord.draftAction.deleteConfirm")

                Button(languageStore.localized("catchRecord.draftAction.delete.cancel"), role: .cancel) {
                    viewModel.cancelDelete()
                }
                .accessibilityIdentifier("CatchRecord.draftAction.deleteCancel")
            } message: {
                Text(languageStore.localized("catchRecord.draftAction.delete.message"))
            }
        }
    }

    private var selectionBinding: Binding<String?> {
        Binding(
            get: { viewModel.selection?.id },
            set: { viewModel.selection = $0.flatMap(DraftActionOption.init(rawValue:)) }
        )
    }
}

#Preview("English") {
    DraftActionView(
        row: SubmissionRow(dateText: "20 Nov 2020", vesselName: "ACHILLES", status: .unsent, createdBy: "J.Smith"),
        router: CatchRecordRouter()
    )
    .environment(AppLanguageStore.preview)
}

#Preview("Welsh") {
    DraftActionView(
        row: SubmissionRow(dateText: "20 Nov 2020", vesselName: "ACHILLES", status: .unsent, createdBy: "J.Smith"),
        router: CatchRecordRouter()
    )
    .environment({
        let store = AppLanguageStore.preview
        store.language = .welsh
        return store
    }())
}

#Preview("Max Dynamic Type") {
    DraftActionView(
        row: SubmissionRow(dateText: "20 Nov 2020", vesselName: "ACHILLES", status: .unsent, createdBy: "J.Smith"),
        router: CatchRecordRouter()
    )
    .environment(AppLanguageStore.preview)
    .environment(\.dynamicTypeSize, .accessibility5)
}
