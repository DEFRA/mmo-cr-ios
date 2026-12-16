import SwiftUI

/// "What gear did you use?" — tick one or more of the user's favourite gears (multi-select).
///
/// Shown when the user already has favourite gears. Ticking a gear reveals its per-trip **variable**
/// measurement field(s) (e.g. "Number of times gear was shot on trip") beneath the checkbox, using
/// the GOV.UK conditional-reveal pattern. "Save and continue" validates that at least one gear is
/// selected and that each ticked gear's variable measurements are whole numbers; "Add another gear"
/// opens the search screen. Mirrors `SelectPortView` but uses checkboxes for many-of-many selection.
struct SelectGearView: View {

    @Environment(AppLanguageStore.self) private var languageStore
    @State private var viewModel: SelectGearViewModel

    init(
        vessel: String,
        referenceNumber: String,
        router: CatchRecordRouter,
        favouriteGears: FavouriteGearProviding,
        draft: CatchRecordDraft = CatchRecordDraft()
    ) {
        _viewModel = State(wrappedValue: SelectGearViewModel(
            vessel: vessel,
            referenceNumber: referenceNumber,
            router: router,
            favouriteGears: favouriteGears,
            draft: draft
        ))
    }

    private let identifierPrefix = "CatchRecord.selectGear"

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

            TitleText(text: languageStore.localized("catchRecord.selectGear.heading"))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("\(identifierPrefix).heading")

            ParagraphText(text: languageStore.localized("catchRecord.selectGear.hint"))

            CheckboxGroup(
                options: viewModel.favourites.map { gear in
                    CheckboxGroupOption(
                        id: gear.id,
                        title: gear.name,
                        subtitle: gear.checklistSubtitle(localize: languageStore.localized),
                        accessibilityIdentifier: "\(identifierPrefix).option.\(gear.id.lowercased())"
                    )
                },
                selectedIDs: Binding(get: { viewModel.selection }, set: { viewModel.selection = $0 }),
                errorKey: viewModel.errorKey,
                groupAccessibilityIdentifier: "\(identifierPrefix).checkboxGroup",
                errorAccessibilityIdentifier: "\(identifierPrefix).error",
                revealedContent: { option in variableMeasurementFields(forGearID: option.id) }
            )

            LinkButton(title: languageStore.localized("catchRecord.selectGear.removeGear")) {
                viewModel.removeGear()
            }
            .accessibilityIdentifier("\(identifierPrefix).removeGear")

            VStack(spacing: AppSpacing.small) {
                PrimaryButton(title: languageStore.localized("catchRecord.saveContinue")) {
                    viewModel.submit()
                }
                .accessibilityIdentifier("\(identifierPrefix).saveContinue")

                SecondaryButton(title: languageStore.localized("catchRecord.selectGear.addAnother")) {
                    viewModel.addAnotherGear()
                }
                .accessibilityIdentifier("\(identifierPrefix).addAnother")
            }
        }
    }

    /// The per-trip variable-measurement input fields revealed under a ticked gear.
    @ViewBuilder
    private func variableMeasurementFields(forGearID gearID: String) -> some View {
        if let gear = viewModel.favourites.first(where: { $0.id == gearID }) {
            VStack(alignment: .leading, spacing: AppSpacing.medium) {
                ForEach(gear.variableMeasurements) { measurement in
                    TextInputField(
                        label: languageStore.localized(measurement.labelKey),
                        // The view model is the single source of truth for this field's error copy
                        // (`variableErrorKey`), so the field's own generic required-field fallback
                        // ("Enter <label>") must not compete with it.
                        isRequired: false,
                        keyboardType: .numberPad,
                        text: Binding(
                            get: { viewModel.variableEntries["\(gearID).\(measurement.id)"] ?? "" },
                            set: { viewModel.variableEntries["\(gearID).\(measurement.id)"] = $0 }
                        ),
                        // Was hard-coded `false`, which meant a blank measurement under a ticked
                        // gear never surfaced an error on "Save and continue" — the only way one
                        // appeared was the blur fallback, so a user who never focused the box saw
                        // nothing happen at all.
                        didAttemptSubmit: viewModel.didAttemptSubmit,
                        errorMessage: viewModel
                            .variableErrorKey(gearID: gearID, measurementID: measurement.id)
                            .map { languageStore.localized($0) }
                    )
                    .accessibilityIdentifier(
                        "\(identifierPrefix).variable.\(gearID.lowercased()).\(measurement.id)"
                    )
                }
            }
        }
    }
}
#Preview("English") {
    SelectGearView(
        vessel: "ACHILLES",
        referenceNumber: "A1234520260727150815",
        router: CatchRecordRouter(),
        favouriteGears: StubFavouriteGearProvider(
            initialFavourites: [GearOption.seineNets.withRequiredMeasurements([
                GearMeasurement(id: "meshSize", labelKey: "catchRecord.gear.measurement.meshSize", value: 100)
            ])]
        )
    )
    .environment(AppLanguageStore.preview)
}

#Preview("Max Dynamic Type") {
    SelectGearView(
        vessel: "ACHILLES",
        referenceNumber: "A1234520260727150815",
        router: CatchRecordRouter(),
        favouriteGears: StubFavouriteGearProvider(initialFavourites: [.seineNets])
    )
    .environment(AppLanguageStore.preview)
    .environment(\.dynamicTypeSize, .accessibility5)
}

// Two favourite gears, each with its own captured required measurement — verifies that the
// saved required-measurement subtitle (e.g. "100mm mesh") shows independently per gear, matching
// the approved Figma "Gear selection (2 gears selection)" design.
#Preview("Two gears selected") {
    SelectGearView(
        vessel: "ACHILLES",
        referenceNumber: "A1234520260727150815",
        router: CatchRecordRouter(),
        favouriteGears: StubFavouriteGearProvider(
            initialFavourites: [
                GearOption.seineNets.withRequiredMeasurements([
                    GearMeasurement(id: "meshSize", labelKey: "catchRecord.gear.measurement.meshSize", value: 100)
                ]),
                GearOption(id: "DRB", name: "Dredge", variableMeasurements: [.timesShot])
                    .withRequiredMeasurements([
                        GearMeasurement(id: "numberOfDredges", labelKey: "catchRecord.gear.measurement.numberOfDredges", value: 2)
                    ])
            ]
        )
    )
    .environment(AppLanguageStore.preview)
}
