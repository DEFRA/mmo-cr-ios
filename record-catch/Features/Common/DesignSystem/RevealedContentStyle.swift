import SwiftUI

extension View {
    /// Indents conditionally-revealed content and marks it with a left vertical rule, matching the
    /// GOV.UK "conditionally revealing a related question" styling used beneath a ticked checkbox or
    /// radio option (e.g. `CheckboxGroup`'s `revealedContent`, and the per-species weight fields in
    /// `RecordSpeciesWeightsView` / `LandingStorageSpeciesView`).
    func revealedQuestionStyle() -> some View {
        self
            .padding(.leading, AppSpacing.medium)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(AppColors.borderStrong)
                    .frame(width: 4)
                    .accessibilityHidden(true)
            }
    }
}
