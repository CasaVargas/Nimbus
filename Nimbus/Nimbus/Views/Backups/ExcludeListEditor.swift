import SwiftUI

/// Edits a backup's exclude patterns: one per row, + and −, presets, and a
/// locked row for the versions folder when it lives inside the destination.
struct ExcludeListEditor: View {
    @Binding var patterns: [String]
    let lockedPattern: String?

    static let presets: [(title: LocalizedStringResource, patterns: [String])] = [
        (LocalizedStringResource("Mac junk", comment: "A ready-made set of file name patterns a backup can skip: hidden files macOS leaves in folders, such as .DS_Store."), BackupJob.macJunkExcludes),
        ("Temporary files", ["*.tmp", "~$*"]),
        (LocalizedStringResource("Developer folders", comment: "A ready-made set of patterns a backup can skip: folders that programming tools fill, such as node_modules."), ["node_modules/**", ".build/**", "DerivedData/**"]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
            ForEach(patterns.indices, id: \.self) { index in
                HStack(spacing: DesignSystem.Spacing.s) {
                    TextField(String(localized: "Pattern", comment: "Placeholder of a text field: a file name pattern such as *.tmp, whose files a backup skips."), text: binding(at: index))
                        .textFieldStyle(.roundedBorder)
                        .font(DesignSystem.Typography.body.monospaced())
                    Button {
                        patterns.remove(at: index)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(String(localized: "Remove \(patterns[index])", comment: "VoiceOver label of the button that takes a pattern off the list of files a backup skips. The text is the pattern, such as *.tmp."))
                }
            }
            if let lockedPattern {
                HStack(spacing: DesignSystem.Spacing.s) {
                    Text(verbatim: lockedPattern)
                        .font(DesignSystem.Typography.body.monospaced())
                        .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                    Spacer()
                    Image(systemName: "lock.fill")
                        .foregroundStyle(DesignSystem.Color.semantic.textTertiary)
                        .help("Versions are kept here, so they are never backed up or removed.")
                }
                .padding(.horizontal, DesignSystem.Spacing.xs)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(String(localized: "\(lockedPattern), always skipped: versions are kept here", comment: "VoiceOver label of a row in the list of files a backup skips. The text is the pattern of the versions folder."))
            }
            HStack(spacing: DesignSystem.Spacing.s) {
                Button {
                    patterns.append("")
                } label: {
                    Label(String(localized: "Add Pattern", comment: "Button that adds a file name pattern such as *.tmp to the list of files a backup skips."), systemImage: "plus")
                }
                Menu(String(localized: "Add Preset", comment: "Menu of ready-made sets of file name patterns to add to the list of files a backup skips.")) {
                    ForEach(Self.presets.indices, id: \.self) { index in
                        Button(Self.presets[index].title) { addPreset(Self.presets[index].patterns) }
                    }
                }
                .fixedSize()
            }
            .controlSize(.small)
            Text("* matches within a name, ** matches across folders, a leading / means the top of the backed-up folder.")
                .font(DesignSystem.Typography.caption)
                .foregroundStyle(DesignSystem.Color.semantic.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func binding(at index: Int) -> Binding<String> {
        Binding(
            get: { patterns.indices.contains(index) ? patterns[index] : "" },
            set: { if patterns.indices.contains(index) { patterns[index] = $0 } }
        )
    }

    private func addPreset(_ preset: [String]) {
        for pattern in preset where !patterns.contains(pattern) {
            patterns.append(pattern)
        }
    }
}
