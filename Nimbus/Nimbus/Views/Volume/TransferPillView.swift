import SwiftUI

/// Toolbar capsule shown while transfers run, like Finder's copy progress
/// indicator. Click opens the Transfers tab.
struct TransferPillView: View {
    var onTap: () -> Void
    @Environment(TransferStore.self) private var store

    var body: some View {
        let active = store.activeTransfers
        if let title = Self.label(for: active) {
            Button(action: onTap) {
                HStack(spacing: DesignSystem.Spacing.s) {
                    Image(systemName: "arrow.up.arrow.down")
                        .imageScale(.small)
                        .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                    Text(verbatim: title)
                        .font(DesignSystem.Typography.caption)
                        .foregroundStyle(DesignSystem.Color.semantic.textPrimary)
                        .lineLimit(1)
                    ProgressView(value: average(active))
                        .progressViewStyle(.linear)
                        .frame(width: 60)
                }
                .padding(.horizontal, DesignSystem.Spacing.s)
                .frame(height: 24)
                .background(Capsule().fill(DesignSystem.Color.semantic.surfaceSubtle))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Show transfers")
            .accessibilityLabel(title)
        }
    }

    static func label(for active: [Transfer]) -> String? {
        guard let first = active.first else { return nil }
        func cloud(_ transfer: Transfer) -> String {
            let fs = transfer.cloudFs
            return fs.split(separator: ":", maxSplits: 1).first.map(String.init) ?? fs
        }
        let name = cloud(first)
        let count = active.count
        guard active.dropFirst().allSatisfy({ $0.operation == first.operation && cloud($0) == name }) else {
            return String(localized: "\(count) items",
                          comment: "How many files and folders are being sent. The number is how many.")
        }
        switch first.operation {
        case .download:
            return String(localized: "\(count) items from \(name)", comment: "Toolbar. Number of downloads and source cloud.")
        case .delete:
            return String(localized: "Deleting \(count) items from \(name)", comment: "Toolbar. Number of deletions and source cloud.")
        case .rename:
            return String(localized: "Moving \(count) items in \(name)", comment: "Toolbar. Number of moves and cloud name.")
        case .createFolder:
            return String(localized: "Creating \(count) folders in \(name)", comment: "Toolbar. Number of new folders and cloud name.")
        case .copy, .sync, .move, .upload:
            return label(count: count, destination: name)
        }
    }

    static func label(count: Int, destination: String) -> String {
        String(localized: "\(count) items to \(destination)",
               comment: "In the toolbar while files are copying. First: how many items. Second: the name of the cloud they're going to.")
    }

    private func average(_ active: [Transfer]) -> Double {
        guard !active.isEmpty else { return 0 }
        return active.map(\.progress).reduce(0, +) / Double(active.count)
    }
}

#if DEBUG
#Preview("Finder transfers") {
    VStack {
        ForEach([TransferOperation.download, .delete, .rename, .createFolder], id: \.rawValue) { operation in
            TransferPillView(onTap: {})
                .environment(TransferPillView.previewStore(operation))
        }
    }
    .padding()
}

extension TransferPillView {
    fileprivate static func previewStore(_ operation: TransferOperation) -> TransferStore {
        let store = TransferStore(beginActivity: { _ in NSObject() }, endActivity: { _ in })
        store.addTransfer(jobId: 1, operation: operation, srcFs: "Drive:Report.pdf",
                          dstFs: "Drive:Report 2.pdf", origin: .finder)
        store.setProgress(0.4, forJobId: 1)
        return store
    }
}
#endif
