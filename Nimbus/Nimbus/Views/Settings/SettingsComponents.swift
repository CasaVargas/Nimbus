import SwiftUI

extension EnvironmentValues {
    /// True inside the Settings window. `FormSection` and `FormRow` then
    /// draw as Settings cards and rows; everywhere else they keep their look.
    @Entry var isInSettingsWindow = false
}

/// One Settings pane: its header, then its cards, scrolling under a fixed
/// window. Every button inside is a drawn glass capsule unless it asks for
/// another style.
struct SettingsPane<Content: View>: View {
    let tab: SettingsTab
    let identifier: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.l) {
                SettingsPaneHeader(tab: tab)
                content()
            }
            .padding(.horizontal, DesignSystem.Spacing.xl)
            .padding(.top, DesignSystem.Spacing.l)
            .padding(.bottom, DesignSystem.Spacing.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.top)
        .scrollContentBackground(.hidden)
        .buttonStyle(SettingsCapsuleButtonStyle())
        .environment(\.isInSettingsWindow, true)
        .accessibilityIdentifier(identifier)
    }
}

/// The pane's tile, name and one sentence about it.
struct SettingsPaneHeader: View {
    let tab: SettingsTab

    var body: some View {
        HStack(alignment: .center, spacing: DesignSystem.Spacing.m + 2) {
            IconTile(systemImage: tab.systemImage, color: tab.color, size: 46)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: tab.title)
                    .font(DesignSystem.Stratosphere.Typography.pageTitle)
                    .foregroundStyle(.themeText(.primary))
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: tab.subtitle)
                    .font(DesignSystem.Typography.body)
                    .foregroundStyle(.themeText(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.bottom, DesignSystem.Spacing.xs)
    }
}

/// A card in a Settings pane that isn't a list of rows (a hero, a status).
/// The same surface `FormSection` draws in Settings.
struct SettingsCardSurface: ViewModifier {
    @Environment(\.stratosphere) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: DesignSystem.Stratosphere.Radius.card, style: .continuous)
        content
            .background {
                shape
                    .fill(LinearGradient(colors: [palette.glassTop.color, palette.glassBottom.color],
                                         startPoint: .top, endPoint: .bottom))
                    .shadow(color: palette.glassShadow.color, radius: 14, y: 8)
            }
            .overlay {
                shape.strokeBorder(palette.glassBorder.color.opacity(contrast == .increased ? 2.5 : 1), lineWidth: 1)
            }
    }
}

extension View {
    func settingsCard() -> some View { modifier(SettingsCardSurface()) }
}

/// The quiet capsule every Settings button wears. Drawn rather than glass,
/// so the window looks the same on every Mac and in snapshots.
struct SettingsCapsuleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        CapsuleBody(configuration: configuration)
    }

    private struct CapsuleBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.stratosphere) private var palette
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(DesignSystem.Stratosphere.Typography.actionSmall)
                .foregroundStyle(configuration.role == .destructive ? palette.error.color : palette.textPrimary.color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 14)
                .frame(minHeight: 28)
                .background(Capsule().fill(palette.chipFill.color))
                .overlay(Capsule().strokeBorder(palette.glassBorder.color, lineWidth: 1))
                .brightness(configuration.isPressed ? -0.06 : 0)
                .opacity(isEnabled ? 1 : 0.5)
                .contentShape(Capsule())
        }
    }
}

/// A row's 28 pt symbol chip.
struct SettingsIconChip: View {
    let systemImage: String
    @Environment(\.stratosphere) private var palette

    var body: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(palette.chipFill.color)
            .frame(width: 28, height: 28)
            .overlay {
                Image(systemName: systemImage)
                    .font(DesignSystem.Stratosphere.Typography.actionSmall)
                    .foregroundStyle(palette.textPrimary.color)
            }
            .accessibilityHidden(true)
    }
}

/// A menu that shows its choice in a capsule, with the chevrons of a
/// pop-up button. Each option is a value and the title a person reads.
struct SettingsMenu<Value: Hashable>: View {
    struct Option {
        let value: Value
        let title: String
        var dividerBefore = false
    }

    let label: String
    let options: [Option]
    @Binding var selection: Value

    @Environment(\.stratosphere) private var palette

    var body: some View {
        Menu {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                if option.dividerBefore { Divider() }
                Button {
                    selection = option.value
                } label: {
                    if option.value == selection {
                        Label { Text(verbatim: option.title) } icon: { Image(systemName: "checkmark") }
                    } else {
                        Text(verbatim: option.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: currentTitle)
                Image(systemName: "chevron.up.chevron.down")
                    .imageScale(.small)
                    .foregroundStyle(palette.textSecondary.color)
            }
            .font(DesignSystem.Stratosphere.Typography.control)
            .foregroundStyle(palette.textPrimary.color)
            .padding(.leading, 12)
            .padding(.trailing, 10)
            .frame(height: 28)
            .background(Capsule().fill(palette.chipFill.color))
            .overlay(Capsule().strokeBorder(palette.glassBorder.color, lineWidth: 1))
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityValue(Text(verbatim: currentTitle))
    }

    private var currentTitle: String {
        options.first { $0.value == selection }?.title ?? ""
    }
}

/// A two- or three-way choice drawn as one capsule with the choice lifted.
/// Drawn, unlike `GlassSegmented`, so Settings snapshots are stable.
struct SettingsSegmented<Value: Hashable>: View {
    struct Option {
        let value: Value
        let title: String
    }

    let label: String
    let options: [Option]
    @Binding var selection: Value

    @Environment(\.stratosphere) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var highlight

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let isSelected = option.value == selection
                Button {
                    withAnimation(reduceMotion ? nil : DesignSystem.Motion.snappy) { selection = option.value }
                } label: {
                    Text(verbatim: option.title)
                        .font(DesignSystem.Stratosphere.Typography.chip)
                        .foregroundStyle(isSelected ? palette.textPrimary.color : palette.textSecondary.color)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 12)
                        .frame(height: 24)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(palette.selection.color)
                                    .shadow(color: palette.glassShadow.color, radius: 2, y: 1)
                                    .matchedGeometryEffect(id: "selection", in: highlight)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(palette.chipFill.color))
        .overlay(Capsule().strokeBorder(palette.glassBorder.color, lineWidth: 1))
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: label))
    }
}

/// − value + in one capsule, for a count.
struct SettingsStepper: View {
    let label: String
    let value: Int
    let range: ClosedRange<Int>
    let onChange: (Int) -> Void

    @Environment(\.stratosphere) private var palette

    var body: some View {
        HStack(spacing: 0) {
            step("minus", to: value - 1)
            Text(verbatim: value.formatted())
                .font(DesignSystem.Stratosphere.Typography.control)
                .monospacedDigit()
                .foregroundStyle(palette.textPrimary.color)
                .frame(minWidth: 30)
            step("plus", to: value + 1)
        }
        .padding(.horizontal, 2)
        .frame(height: 28)
        .background(Capsule().fill(palette.chipFill.color))
        .overlay(Capsule().strokeBorder(palette.glassBorder.color, lineWidth: 1))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityValue(Text(verbatim: value.formatted()))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: change(to: value + 1)
            case .decrement: change(to: value - 1)
            @unknown default: break
            }
        }
    }

    private func step(_ symbol: String, to newValue: Int) -> some View {
        Button { change(to: newValue) } label: {
            Image(systemName: symbol)
                .imageScale(.small)
                .fontWeight(.semibold)
                .foregroundStyle(palette.textPrimary.color)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!range.contains(newValue))
    }

    private func change(to newValue: Int) {
        guard range.contains(newValue) else { return }
        onChange(newValue)
    }
}

/// A status light: a dot with a glow in its own colour.
struct SettingsStatusDot: View {
    let color: Color
    var size: CGFloat = 9

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .shadow(color: color.opacity(0.8), radius: size * 0.9)
            .accessibilityHidden(true)
    }
}
