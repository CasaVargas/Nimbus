import SwiftUI

/// Wraps a group of preference-form rows. Same visual language as Home's
/// groups: a sentence-case heading, a subtle filled container with a hairline
/// edge, and a divider between adjacent rows.
///
/// Use FormRow for individual labeled rows inside the section.
struct FormSection<Content: View>: View {
    let title: LocalizedStringResource?
    let footer: LocalizedStringKey?
    @ViewBuilder let content: () -> Content

    @Environment(\.stratosphere) private var palette
    @Environment(\.isOnStratosphereSheet) private var isOnSheet

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.s) {
            if let title {
                Text(title)
                    .font(DesignSystem.Typography.headline)
                    .foregroundStyle(.themeText(.primary))
                    .padding(.leading, DesignSystem.Spacing.xs)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0) {
                Group(subviews: content()) { rows in
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                        if index > 0 {
                            Divider().padding(.vertical, DesignSystem.Spacing.xs)
                        }
                        row
                    }
                }
            }
            .padding(DesignSystem.Spacing.m)
            .background(
                RoundedRectangle(cornerRadius: isOnSheet ? 16 : DesignSystem.Radius.card, style: .continuous)
                    .fill(fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: isOnSheet ? 16 : DesignSystem.Radius.card, style: .continuous)
                    .strokeBorder(isOnSheet ? palette.glassBorder.color
                                            : DesignSystem.Color.semantic.separator.opacity(0.6),
                                  lineWidth: isOnSheet ? 1 : 0.5)
            )
            if let footer {
                Text(footer)
                    .font(DesignSystem.Stratosphere.Typography.detail)
                    .foregroundStyle(.themeText(.secondary))
                    .padding(.leading, DesignSystem.Spacing.xs)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension FormSection {
    /// On a Stratosphere sheet: the sheet's colour lifted the way glass
    /// would lift it, but opaque, since nothing shows through a sheet.
    /// Anywhere else (Settings, until it is restyled): the system fill.
    private var fill: Color {
        isOnSheet ? palette.glassTop.over(palette.sheetTop).color : DesignSystem.Color.semantic.surfaceSubtle
    }
}

/// A single labeled row inside a FormSection. Label on the left, trailing content
/// (e.g. TextField, Picker, value Text) on the right.
///
/// **Trailing-width contract:** the row's `Spacer()` consumes all flex between
/// label and trailing. Trailing content controls its own width. For TextFields
/// that should expand horizontally, apply `.frame(maxWidth: <number>)` (typically
/// 200–280pt for most form inputs). Don't add `.frame(maxWidth: .infinity)` —
/// the trailing area is bounded by row width, not infinite.
struct FormRow<Trailing: View>: View {
    let label: Text
    let help: Text?
    @ViewBuilder let trailing: () -> Trailing

    init(label: LocalizedStringKey, help: LocalizedStringKey?, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.label = Text(label)
        self.help = help.map { Text($0) }
        self.trailing = trailing
    }

    /// For a label that is already text, such as one built by
    /// `String(localized:)`: it is shown as it is, not looked up again.
    init(labelText: String, help: LocalizedStringKey?, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.label = Text(verbatim: labelText)
        self.help = help.map { Text($0) }
        self.trailing = trailing
    }

    /// Label and help that are already text (a cloud's name, a sentence from
    /// `String(localized:)`): shown as they are, not looked up again.
    init(labelText: String, helpText: String?, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.label = Text(verbatim: labelText)
        self.help = helpText.map { Text(verbatim: $0) }
        self.trailing = trailing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: DesignSystem.Spacing.m) {
                label
                    .font(DesignSystem.Typography.body)
                    .foregroundStyle(.themeText(.primary))
                Spacer()
                trailing()
            }
            if let help {
                help
                    .font(DesignSystem.Stratosphere.Typography.detail)
                    .foregroundStyle(.themeText(.tertiary))
            }
        }
        .padding(.vertical, DesignSystem.Spacing.xs)
    }
}
