import SwiftUI

/// A GDS-style disclosure ("Details" component): a title button that reveals
/// arbitrary help content below it, marked with a left-hand rule.
///
/// Two ways to supply content:
/// - `items:` — the original heading + paragraph pairs (unchanged behaviour
///   for existing call sites, notably `HomeView`'s status-help section).
/// - `content:` — an arbitrary `@ViewBuilder` for richer sections (multiple
///   sub-headings, paragraphs, bullet lists) such as Home's
///   "How to record a catch" section.
struct ExpandableHelpSection<Content: View>: View {
    let title: String
    /// Optional stable accessibility identifier applied to the disclosure
    /// button, so UI tests can address a specific section unambiguously.
    let accessibilityIdentifier: String?
    /// Font used for the title button. Defaults to `bodySmall` to preserve the
    /// original behaviour for existing call sites (e.g. `HomeView`'s status-help
    /// section). Call sites that sit alongside another link of a different size
    /// (e.g. Sign In's "Forgotten your password?") can override this so both
    /// read at the same size.
    let titleFont: Font
    @ViewBuilder let helpContent: () -> Content

    @State private var isExpanded = false

    init(
        title: String,
        accessibilityIdentifier: String? = nil,
        titleFont: Font = AppTypography.bodySmall,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.accessibilityIdentifier = accessibilityIdentifier
        self.titleFont = titleFont
        self.helpContent = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.small) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(alignment: .center, spacing: AppSpacing.small) {
                    // Bold, solid (filled) arrow — not a thin-line chevron — matching the Figma
                    // design's filled-triangle disclosure indicator exactly (previously logged as
                    // a deviation; see docs/design-specs/sign-in.md).
                    Image(systemName: isExpanded ? "arrowtriangle.down.fill" : "arrowtriangle.right.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(AppColors.linkText)

                    Text(title)
                        .font(titleFont)
                        .foregroundStyle(AppColors.linkText)
                        .underline()
                }
                // No trailing `Spacer()`: the tappable area hugs the chevron + title (padded up
                // to the 44×44pt minimum), rather than stretching across the rest of the row's
                // blank trailing space — mirroring the `LinkButton`/`AppLockView` fix for the
                // same issue.
                .frame(minWidth: AppControlSize.minTapTarget, minHeight: AppControlSize.minTapTarget, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(isExpanded ? "Hides additional information" : "Reveals additional information")
            .modifier(OptionalAccessibilityIdentifier(identifier: accessibilityIdentifier))

            if isExpanded {
                helpContent()
                    .padding(.leading, AppSpacing.medium)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(AppColors.borderDefault)
                            .frame(width: 3)
                    }
            }
        }
    }
}

extension ExpandableHelpSection {
    /// Convenience initializer preserving the original heading + paragraph
    /// pairs API used by the status-help section and the component demos.
    init(
        title: String,
        accessibilityIdentifier: String? = nil,
        titleFont: Font = AppTypography.bodySmall,
        items: [HelpItem]
    ) where Content == HelpItemsList {
        self.init(title: title, accessibilityIdentifier: accessibilityIdentifier, titleFont: titleFont) {
            HelpItemsList(items: items)
        }
    }
}

/// Applies `.accessibilityIdentifier` only when a non-nil identifier is supplied.
private struct OptionalAccessibilityIdentifier: ViewModifier {
    let identifier: String?

    func body(content: Content) -> some View {
        if let identifier {
            content.accessibilityIdentifier(identifier)
        } else {
            content
        }
    }
}

struct HelpItem: Identifiable, Equatable {
    let id = UUID()
    let heading: String
    let description: String
}

/// Renders the original heading + paragraph list layout used by the `items:`
/// initializer, extracted so it can be built via the generic `content:` path.
struct HelpItemsList: View {
    let items: [HelpItem]

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.medium) {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: AppSpacing.small) {
                    Text(item.heading)
                        .font(AppTypography.bodySmall)
                        .foregroundStyle(AppColors.textPrimary)

                    ParagraphText(text: item.description)
                }
            }
        }
    }
}

#Preview {
    ExpandableHelpSection(
        title: "Catch record statuses",
        items: [
            HelpItem(heading: "Unsent:", description: "Saved on your device and not yet submitted."),
            HelpItem(heading: "Submitted:", description: "Received by the MMO."),
            HelpItem(heading: "Amended:", description: "This record was changed after it was submitted."),
            HelpItem(heading: "Late:", description: "This record was received by the MMO after the required deadline.")
        ]
    )
    .padding()
}
