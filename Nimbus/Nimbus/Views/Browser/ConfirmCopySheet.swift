import SwiftUI

/// Pending cross-remote copy request surfaced after a drop or a paste. The
/// host view binds this to `.sheet(item:)`, and `ConfirmCopySheet` mutates the
/// conflict policy in place before the user confirms.
///
/// Keep the synthesized `==`: SwiftUI redraws a presented sheet only when its
/// item changes, and an id-only `==` kept the sheet showing, and copying with,
/// the policy it opened with.
struct CopyRequest: Identifiable, Equatable {
    let id = UUID()
    let sourceRemote: String
    let target: DropIntent.DropTarget
    let items: [DropIntent.Item]
    var conflictPolicy: ConflictPolicy

    init(
        sourceRemote: String,
        target: DropIntent.DropTarget,
        items: [DropIntent.Item],
        conflictPolicy: ConflictPolicy
    ) {
        self.sourceRemote = sourceRemote
        self.target = target
        self.items = items
        self.conflictPolicy = conflictPolicy
    }
}

extension CopyRequest {
    /// The folder the items come from, as a path from the cloud's root: the
    /// one they share, or the nearest folder above when they come from several.
    var sourceFolder: String {
        let folders = items.map { $0.path.split(separator: "/").dropLast() }
        guard let first = folders.first else { return "" }
        let shared = folders.dropFirst().reduce(Array(first)) { shared, folder in
            zip(shared, folder).prefix { $0 == $1 }.map(\.0)
        }
        return shared.joined(separator: "/")
    }
}

/// Modal confirmation surfaced when the user drops items from one remote onto
/// another. Shows source/target/item summary and lets the user pick a conflict
/// policy before the underlying `DragDropCoordinator` enqueues the work.
struct ConfirmCopySheet: View {
    @Binding var request: CopyRequest?
    let onCopy: (CopyRequest) -> Void

    var body: some View {
        if let req = request {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.l) {
                Text(verbatim: Self.title(count: req.items.count))
                    .font(DesignSystem.Typography.titleEmphasized)

                VStack(alignment: .leading, spacing: DesignSystem.Spacing.s) {
                    row(label: String(localized: "Source"), value: "\(req.sourceRemote):\(req.sourceFolder)")
                    row(label: String(localized: "Target", comment: "Row in the question before a copy: the cloud and folder the files are copied to. The row above it is Source."), value: "\(req.target.remote):\(req.target.path)")
                    row(label: String(localized: "Items", comment: "Label of a row that says how many items there are"), value: Self.itemsText(count: req.items.count, total: DropIntent.Item.totalSizeText(req.items)))
                }
                .padding(DesignSystem.Spacing.m)
                .background(
                    RoundedRectangle(cornerRadius: DesignSystem.Radius.card, style: .continuous)
                        .fill(DesignSystem.Color.semantic.surfaceSubtle)
                )

                if req.items.count <= 5 {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(req.items.prefix(5), id: \.path) { item in
                            Text("• \(item.name) (\(item.sizeText))", comment: "A line in the list of files to copy. First: the file's name. Second: its size.")
                                .font(DesignSystem.Typography.callout)
                                .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                        }
                    }
                }

                Picker("If a file exists:", selection: bindingPolicy()) {
                    Text(verbatim: String(localized: "Rename conflict choice", defaultValue: "Rename",
                                          comment: "Choice for when a file already exists at the destination: both files are kept, one of them under a new name. Next to Skip and Overwrite.")).tag(ConflictPolicy.rename)
                    Text("Skip", comment: "Choice for when a file already exists at the destination: that file is not copied, and the existing one stays as it is.").tag(ConflictPolicy.skip)
                    Text("Overwrite", comment: "Choice for when a file already exists at the destination: it is replaced by the one being copied.").tag(ConflictPolicy.overwrite)
                }
                .pickerStyle(.radioGroup)
                .font(DesignSystem.Typography.body)

                HStack {
                    Spacer()
                    Button("Cancel") { request = nil }
                        .keyboardShortcut(.cancelAction)
                        .buttonStyle(.glassCapsule)
                    Button(String(localized: "Copy files", defaultValue: "Copy",
                                  comment: "Button that starts copying the dropped files to another cloud")) {
                        onCopy(req)
                        request = nil
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.primaryPill(.small))
                }
            }
            .padding(DesignSystem.Spacing.xl)
            .frame(minWidth: 460)
        } else {
            EmptyView()
        }
    }

    private func bindingPolicy() -> Binding<ConflictPolicy> {
        Binding(
            get: { request?.conflictPolicy ?? .rename },
            set: { request?.conflictPolicy = $0 }
        )
    }

    private func row(label: String, value: String) -> some View {
        HStack(alignment: .top, spacing: DesignSystem.Spacing.m) {
            Text(label)
                .font(DesignSystem.Typography.caption)
                .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 84, alignment: .trailing)
            Text(value)
                .font(DesignSystem.Typography.body)
                .textSelection(.enabled)
        }
    }

    static func title(count: Int) -> String {
        String(localized: "Copy \(count) items?",
               comment: "Title of the sheet that asks to copy dropped files to another cloud. The number is how many.")
    }

    /// "3 items · 14.2 MB", or "1 item · 37 bytes".
    static func itemsText(count: Int, total: String) -> String {
        String(localized: "Copy confirmation items",
               defaultValue: "\(count) items · \(total)",
               comment: "How many items are being copied, and their total size. First: how many. Second: the size, such as 14.2 MB.")
    }
}

/// How the copy question words sizes. An extension of the item, not statics
/// on the sheet, so it isn't isolated to the main actor like a view.
extension DropIntent.Item {
    /// Folders have no size of their own.
    var sizeText: String {
        ItemSize.formatItem(size: size, isDir: isDir)
    }

    /// The files' total; folders add nothing.
    static func totalSizeText(_ items: [DropIntent.Item]) -> String {
        ItemSize.formatTotal(items.filter { !$0.isDir }.map(\.size))
    }
}
