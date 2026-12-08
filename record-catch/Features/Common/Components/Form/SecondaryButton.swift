import SwiftUI

/// A secondary call-to-action button (GOV.UK Design System `govuk-button--secondary`).
///
/// Grey background with dark text for secondary actions such as "Add another port", used alongside
/// the green `PrimaryButton`. Full-width and 44pt tall to meet the WCAG 2.2 target-size minimum;
/// the grey-on-black pairing exceeds the 4.5:1 contrast requirement.
struct SecondaryButton: View {
    let title: String
    var isDisabled: Bool = false
    /// `true` while an async action triggered by this button is in flight — mirrors
    /// `PrimaryButton.isLoading` exactly (inline `ProgressView`, disabled, `accessibilityLabel`
    /// overridden with `loadingAccessibilityLabel`). Added for the submission-success screen's
    /// "Download PDF" button (ADR-0029) rather than introducing a second button component.
    var isLoading: Bool = false
    /// Announced to VoiceOver while `isLoading` is `true`. Ignored otherwise.
    var loadingAccessibilityLabel: String = ""
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if isLoading {
                    ProgressView()
                        .tint(AppColors.textPrimary)
                } else {
                    Text(title)
                        .font(AppTypography.button)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: AppControlSize.buttonHeight)
            .foregroundStyle(AppColors.textPrimary)
            .background(AppColors.surfaceMuted)
            .overlay(
                Rectangle().stroke(AppColors.borderDefault, lineWidth: 1)
            )
            .opacity(isDisabled ? 0.5 : 1)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled || isLoading)
        .accessibilityLabel(isLoading ? loadingAccessibilityLabel : title)
    }
}

#Preview {
    VStack(spacing: AppSpacing.small) {
        PrimaryButton(title: "Save and continue") {}
        SecondaryButton(title: "Add another port") {}
    }
    .padding()
}
