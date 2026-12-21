import SwiftUI

/// GDS-pattern pagination control: Previous · showing-range · page numbers · Next.
///
/// Presentation-only. All derivable logic lives in the pure `PaginationState`.
/// Copy is routed through `AppLanguageStore` so it carries the correct language.
struct PaginationControls: View {

    let state: PaginationState
    /// No-op default: previews and any caller that only renders (no interaction wired up) can
    /// omit this entirely; real call sites always supply their own handler.
    var onSelectPage: (Int) -> Void = { _ in /* no-op default — see doc comment above */ }
    /// No-op default: see `onSelectPage` above.
    var onPrevious: () -> Void = { /* no-op default — see doc comment above */ }
    /// No-op default: see `onSelectPage` above.
    var onNext: () -> Void = { /* no-op default — see doc comment above */ }

    @Environment(AppLanguageStore.self) private var languageStore

    private var minTarget: CGFloat { 44 }

    var body: some View {
        // Stacked layout — the "Showing X to Y of Z" results text sits on its own row so it
        // always keeps its full natural width, with Previous · page numbers · Next on the row
        // below. Previously all of these shared a single `HStack` alongside two `Spacer`s; once
        // that row's content (results text + up to 7 page-number slots + Previous/Next) exceeded
        // the available width — e.g. deep into a long list, such as page 19 of 20 — SwiftUI
        // compressed every `Text` down towards zero width, and `Text` responds to that by
        // wrapping, which at near-zero width wraps letter-by-letter into an unreadable vertical
        // column instead of clipping or scrolling. The page-number strip now lives in its own
        // horizontal `ScrollView` so a long run of pages scrolls in place rather than squeezing
        // its siblings, and `showingText` reserves its own row so it is never one of the
        // compressed siblings. Fixed to the tap-target height so it never inflates.
        VStack(alignment: .leading, spacing: AppSpacing.small) {
            showingText

            HStack(spacing: AppSpacing.small) {
                if state.canGoPrevious {
                    previousButton
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: AppSpacing.small) {
                        ForEach(Array(state.pageItems.enumerated()), id: \.offset) { _, item in
                            switch item {
                            case let .page(number):
                                pageButton(number)
                            case .ellipsis:
                                Text("…")
                                    .font(AppTypography.bodySmall)
                                    .foregroundStyle(AppColors.textPrimary)
                                    .fixedSize()
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                }

                if state.canGoNext {
                    nextButton
                }
            }
            .frame(minHeight: minTarget)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(languageStore.localized("home.pagination.a11y.container"))
    }

    private var previousButton: some View {
        Button(action: onPrevious) {
            HStack(spacing: AppSpacing.xSmall) {
                Image(systemName: "chevron.left")
                    .accessibilityHidden(true)
                Text(languageStore.localized("home.pagination.previous"))
                    .lineLimit(1)
            }
            .font(AppTypography.bodySmall)
            .foregroundStyle(AppColors.linkText)
            .underline()
            .fixedSize()
            .frame(minWidth: minTarget, minHeight: minTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(languageStore.localized("home.pagination.a11y.previous"))
        .accessibilityIdentifier("Home.pagination.previous")
    }

    private var nextButton: some View {
        Button(action: onNext) {
            HStack(spacing: AppSpacing.xSmall) {
                Text(languageStore.localized("home.pagination.next"))
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .accessibilityHidden(true)
            }
            .font(AppTypography.bodySmall)
            .foregroundStyle(AppColors.linkText)
            .underline()
            .fixedSize()
            .frame(minWidth: minTarget, minHeight: minTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(languageStore.localized("home.pagination.a11y.next"))
        .accessibilityIdentifier("Home.pagination.next")
    }

    private func pageButton(_ number: Int) -> some View {
        let isCurrent = number == state.currentPage
        return Button {
            onSelectPage(number)
        } label: {
            Text(String(number))
                .lineLimit(1)
                .font(AppTypography.bodySmall)
                .fontWeight(isCurrent ? .bold : .regular)
                .foregroundStyle(isCurrent ? AppColors.background : AppColors.linkText)
                .fixedSize()
                .frame(minWidth: minTarget, minHeight: minTarget)
                .background(
                    RoundedRectangle(cornerRadius: 2)
                        .fill(isCurrent ? AppColors.govBlue : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(pageLabel(number))
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("Home.pagination.page.\(number)")
    }

    private var showingText: some View {
        Text(state.showingText(format: languageStore.localized("home.pagination.showing")))
            .font(AppTypography.bodySmall)
            .foregroundStyle(AppColors.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("Home.pagination.showing")
    }

    private func pageLabel(_ number: Int) -> String {
        String(format: languageStore.localized("home.pagination.page"), String(number))
    }
}

#Preview("Multiple pages") {
    PaginationControls(
        state: PaginationState(currentPage: 2, totalPages: 5, pageSize: 4, totalItems: 20)
    )
    .padding()
    .environment(AppLanguageStore.preview)
}

#Preview("Single page") {
    PaginationControls(
        state: PaginationState(currentPage: 1, totalPages: 1, pageSize: 4, totalItems: 4)
    )
    .padding()
    .environment(AppLanguageStore.preview)
}

#Preview("Deep page, narrow width (regression check)") {
    PaginationControls(
        state: PaginationState(currentPage: 19, totalPages: 20, pageSize: 4, totalItems: 77)
    )
    .padding()
    .frame(width: 320)
    .environment(AppLanguageStore.preview)
}
