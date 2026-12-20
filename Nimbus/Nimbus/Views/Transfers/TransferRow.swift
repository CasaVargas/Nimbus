import SwiftUI

struct TransferRow: View {
    let transfer: Transfer
    /// Shows a Retry button when set (a failed or cancelled transfer that
    /// can be started again).
    var onRetry: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.m) {
            IconTile(systemImage: iconName, color: operationColor, size: 28)

            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: displayName)
                    .font(DesignSystem.Typography.body)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: subtitleText)
                    .font(DesignSystem.Typography.caption)
                    .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            .help(Text(verbatim: subtitleText))

            Spacer()

            if let onRetry {
                Button(TransfersView.retryTitle, systemImage: "arrow.clockwise", action: onRetry)
                    .controlSize(.small)
            }

            trailing
                .frame(minWidth: 100, maxWidth: 200)
        }
        .padding(.vertical, DesignSystem.Spacing.xs)
    }

    @ViewBuilder
    private var trailing: some View {
        switch transfer.status {
        case .active:
            ProgressMeter(
                progress: transfer.progress,
                speed: transfer.speed,
                eta: transfer.eta
            )
        case .completed:
            completedPill
        case .failed(let message):
            if transfer.verification == .mismatch {
                statusPill(systemImage: "exclamationmark.triangle.fill", tint: DesignSystem.Color.semantic.statusError)
                    .help(Self.mismatchHelp(message))
            } else {
                statusPill(systemImage: "exclamationmark.triangle.fill", tint: DesignSystem.Color.semantic.statusError)
                    .help(message)
            }
        case .cancelled:
            statusPill(systemImage: "slash.circle", tint: DesignSystem.Color.semantic.textTertiary)
        }
    }

    /// The pill's word, or nil for a running transfer (it shows progress).
    /// #75: the pill says which check rclone ran. Positive states appear
    /// only on success, and an unknown check keeps plain "Done".
    static func pillText(for transfer: Transfer) -> String? {
        switch transfer.status {
        case .active:
            return nil
        case .completed:
            switch transfer.verification {
            case .verified:
                return String(localized: "Verified", comment: "Badge on a finished transfer: rclone compared checksums on both sides and they matched")
            case .sizeOnly:
                return String(localized: "Size checked", comment: "Badge on a finished transfer: the two places share no checksum type, so only file sizes were compared")
            case .mismatch, nil:
                return String(localized: "Transfer done", defaultValue: "Done", comment: "Badge on a finished transfer")
            }
        case .failed:
            if transfer.stoppedAtRemovalLimit {
                return String(localized: "Stopped at limit", comment: "Badge on a sync that stopped because it would have removed more files than its removal limit allows")
            }
            if transfer.verification == .mismatch {
                return String(localized: "Checksum mismatch", comment: "Badge on a failed transfer: a copied file's checksum didn't match the original's")
            }
            return String(localized: "Transfer error", defaultValue: "Error", comment: "Badge on a transfer that failed")
        case .cancelled:
            return String(localized: "Transfer cancelled", defaultValue: "Cancelled", comment: "Badge on a transfer the user stopped")
        }
    }

    @ViewBuilder
    private var completedPill: some View {
        switch transfer.verification {
        case .verified(let hash):
            statusPill(systemImage: "checkmark.seal.fill", tint: DesignSystem.Color.semantic.statusOK)
                .help(Self.verifiedHelp(hash: hash))
        case .sizeOnly:
            statusPill(systemImage: "checkmark.circle", tint: DesignSystem.Color.semantic.textSecondary)
                .help(Self.sizeOnlyHelp)
        case .mismatch, nil:
            statusPill(systemImage: "checkmark.circle.fill", tint: DesignSystem.Color.semantic.statusOK)
        }
    }

    static func verifiedHelp(hash: String) -> String {
        let name = TransferVerification.displayName(ofHash: hash)
        return String(localized: "rclone compared \(name) checksums on both sides. A file the service stores without a checksum is checked by size only.", comment: "Tooltip of a verified transfer. The text is the kind of checksum, such as MD5.")
    }

    static let sizeOnlyHelp = String(localized: "These two locations have no checksum type in common, so rclone confirmed file sizes only.")

    static func mismatchHelp(_ message: String) -> String {
        String(localized: "A copied file didn't match the original's checksum, so rclone removed the bad copy. Try the transfer again.") + "\n\n" + message
    }

    private func statusPill(systemImage: String, tint: Color) -> some View {
        Label { Text(verbatim: Self.pillText(for: transfer) ?? "") } icon: { Image(systemName: systemImage) }
            .font(DesignSystem.Typography.caption.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(
                tint.opacity(0.18),
                in: RoundedRectangle(cornerRadius: DesignSystem.Radius.pill, style: .continuous)
            )
            .foregroundStyle(tint)
    }

    private var operationColor: DesignSystem.Stratosphere.CloudColor {
        typealias Colors = DesignSystem.Stratosphere.CloudColors
        if transfer.backup != nil { return Colors.backups }
        switch transfer.operation {
        case .copy, .move, .rename: return Colors.copy
        case .upload, .download: return Colors.home
        case .sync: return Colors.compare
        case .delete: return Colors.nearlyFull
        case .createFolder: return Colors.settings
        }
    }

    private var iconName: String {
        if transfer.backup != nil { return "clock.arrow.circlepath" }
        switch transfer.operation {
        case .copy: return "doc.on.doc"
        case .sync: return "arrow.triangle.2.circlepath"
        case .move, .rename: return "arrow.right.doc.on.clipboard"
        case .upload: return "arrow.up.doc"
        case .download: return "arrow.down.doc"
        case .delete: return "trash"
        case .createFolder: return "folder.badge.plus"
        }
    }

    private var displayName: String {
        if let title = transfer.backup?.title, !title.isEmpty { return title }
        // dstFs is typically "remote:path/to/file"; show the leaf name.
        let leaf = (transfer.dstFs as NSString).lastPathComponent
        return leaf.isEmpty ? transfer.dstFs : leaf
    }

    private var subtitleText: String {
        "\(transfer.srcFs) → \(transfer.dstFs)"
    }
}

#Preview("Transfer activity") {
    VStack(spacing: 8) {
        ForEach([TransferOperation.copy, .download, .sync], id: \.self) { operation in
            TransferRow(transfer: Transfer(jobID: 100, operation: operation,
                srcFs: "Personal:/Projects/Budget.xlsx", dstFs: "Work:/Archive/Budget.xlsx",
                startedAt: .now, completedAt: nil, status: .active,
                origin: .crossRemoteDrop, nimbusUUID: UUID(), progress: 0.47))
        }
    }
    .padding()
    .frame(width: 600)
}
