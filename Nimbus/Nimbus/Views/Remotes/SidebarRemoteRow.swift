import SwiftUI
import RcloneKit

/// One remote in the sidebar's REMOTES section. Icon + name + a small status
/// dot (the full status pill is too heavy for a sidebar row). Right-click
/// exposes the same actions the old list row had.
struct SidebarRemoteRow: View {
    let remote: Remote
    let status: RemoteStatus
    var quota: StorageQuota? = nil
    /// Backend type for the icon; an alias passes the type it points at.
    var iconType: String? = nil
    var isRemoving: Bool = false
    let onEdit: () -> Void
    let onDelete: () -> Void
    let onReconnect: () -> Void

    @Environment(\.cloudColors) private var cloudColors

    private var provider: String { iconType ?? remote.type }

    /// The cloud's own colour, or the warning colour from 90% so a nearly
    /// full drive is visible without opening it.
    private var barColor: DesignSystem.Stratosphere.CloudColor {
        if quota?.isNearlyFull ?? false { return DesignSystem.Stratosphere.CloudColors.nearlyFull }
        return cloudColors[remote.name] ?? DesignSystem.Stratosphere.CloudColors.color(forProvider: provider)
    }

    private var storageDescription: String {
        guard let quota, quota.fraction != nil, let used = quota.usedText, let total = quota.totalText else { return "" }
        return String(localized: "Storage: \(used) used of \(total)")
    }

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.s) {
            LogoTile(provider: provider, size: .small)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: DesignSystem.Spacing.xs) {
                    Text(verbatim: remote.name)
                        .font(DesignSystem.Stratosphere.Typography.control)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    SidebarConnectionMark(status: status)
                }
                if let fraction = quota?.fraction {
                    HStack(spacing: DesignSystem.Spacing.s) {
                        UsageBar(fraction: fraction, color: barColor, height: 4)
                        Text(fraction, format: .percent.precision(.fractionLength(0)))
                            .font(DesignSystem.Typography.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.primary.opacity(0.8))
                            .fixedSize()
                    }
                }
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .help(Text(verbatim: remote.name + " · " + status.shortText))
        .contextMenu {
            Button("Edit…", action: onEdit)
            if case .authNeeded = status {
                Button(String(localized: "Check Again", comment: "Menu item that checks again whether a cloud can be reached and is signed in."), action: onReconnect)
            }
            Divider()
            Button(String(localized: "Remove…", comment: "Menu item that asks before making Nimbus forget a cloud. No files in the cloud are deleted."), role: .destructive, action: onDelete)
                .disabled(isRemoving)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(remote.name), \(status.accessibilityLabel)")
        .accessibilityValue(Text(verbatim: storageDescription))
        .accessibilityActions {
            Button("Edit", action: onEdit)
            if case .authNeeded = status {
                Button(String(localized: "Check Again", comment: "Menu item that checks again whether a cloud can be reached and is signed in."), action: onReconnect)
            }
            if !isRemoving {
                Button(String(localized: "Remove", comment: "Button that makes Nimbus forget a cloud. No files in the cloud are deleted."), action: onDelete)
            }
        }
    }
}

private struct SidebarConnectionMark: View {
    let status: RemoteStatus

    private var symbol: String? {
        switch status {
        case .authNeeded: "key.fill"
        case .error: "exclamationmark.triangle.fill"
        case .unreachable: "icloud.slash"
        case .connected, .unknown: nil
        }
    }

    var body: some View {
        if let symbol {
            Image(systemName: symbol)
                .font(DesignSystem.Typography.caption)
                .foregroundStyle(status.tintColor)
                .accessibilityHidden(true)
        } else {
            StatusDot(status: status.stratosphere)
        }
    }
}

#Preview {
    List {
        Section {
            SidebarRemoteRow(remote: Remote(name: "gdrive", type: "drive", config: [:]),
                             status: .connected,
                             quota: StorageQuota(used: 1_280_000_000_000, total: 2_000_000_000_000),
                             onEdit: {}, onDelete: {}, onReconnect: {})
            SidebarRemoteRow(remote: Remote(name: "backup-s3", type: "s3", config: [:]),
                             status: .authNeeded, onEdit: {}, onDelete: {}, onReconnect: {})
            SidebarRemoteRow(remote: Remote(name: "archive", type: "b2", config: [:]),
                             status: .unknown, onEdit: {}, onDelete: {}, onReconnect: {})
        } header: {
            Text(verbatim: "Volumes")
        }
    }
    .listStyle(.sidebar)
    .frame(width: 220, height: 200)
}
