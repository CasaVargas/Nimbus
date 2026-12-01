import SwiftUI
import RcloneKit

/// One-shot token for requesting cloud removal. A fresh `id` per click ensures
/// `.onChange(of: request?.id)` fires even if a second click lands before
/// SwiftUI processes the reset to `nil`.
struct CloudRemovalRequest: Equatable {
    let id = UUID()
    let remote: Remote

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
    }
}

extension View {
    /// Shared confirmation flow for removing a cloud: a stock dialog when no
    /// combine uses it, or `RemoveCloudSheet` when combines are affected.
    ///
    /// In a `List`, attach this to a view that exists once (such as
    /// `SidebarAddCloudRow`), never a `Section`.
    func cloudRemovalConfirmation(request: Binding<CloudRemovalRequest?>) -> some View {
        modifier(CloudRemovalConfirmationModifier(request: request))
    }
}

private struct RemovalFailure {
    let title: String
    let message: String
}

private struct CloudRemovalConfirmationModifier: ViewModifier {
    @Binding var request: CloudRemovalRequest?

    @Environment(CloudMonitor.self) private var monitor
    @Environment(RcloneDaemon.self) private var daemon
    /// Optional: previews and tests show the view without one.
    @Environment(FileProviderBridge.self) private var fileProviderBridge: FileProviderBridge?
    @State private var pending: PendingRemoval?
    @State private var lookup: Task<Void, Never>?
    @State private var dialogFailure: RemovalFailure?

    private var dialogPending: PendingRemoval? {
        guard let pending, !pending.confirmation.usesSheet else { return nil }
        return pending
    }

    private var isDialogPresented: Binding<Bool> {
        Binding(
            get: { dialogPending != nil },
            set: { isPresented in
                if !isPresented, let current = pending, !current.confirmation.usesSheet {
                    pending = nil
                }
            }
        )
    }

    private var sheetItem: Binding<PendingRemoval?> {
        Binding(
            get: {
                guard let pending, pending.confirmation.usesSheet else { return nil }
                return pending
            },
            set: { newValue in
                if newValue == nil {
                    if let current = pending, current.confirmation.usesSheet {
                        pending = nil
                    }
                } else {
                    pending = newValue
                }
            }
        )
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: request?.id) {
                guard let remote = request?.remote else { return }
                request = nil
                guard !monitor.isRemoving, pending == nil else { return }
                lookup?.cancel()
                let bridge = fileProviderBridge
                lookup = Task { @MainActor in
                    let made = await PendingRemoval.resolve(
                        remote: remote,
                        currentRemotes: { monitor.remotes },
                        bridge: bridge
                    )
                    guard !Task.isCancelled else { return }
                    lookup = nil
                    guard let made, !monitor.isRemoving, pending == nil else { return }
                    pending = made
                }
            }
            .onDisappear {
                lookup?.cancel()
                lookup = nil
            }
            .confirmationDialog(
                dialogPending?.confirmation.title ?? "",
                isPresented: isDialogPresented,
                titleVisibility: .visible,
                presenting: dialogPending
            ) { item in
                Button(role: .destructive) {
                    let plan = item.plan
                    let errorTitle = item.confirmation.errorTitle
                    Task {
                        do {
                            try await monitor.remove(confirmed: plan, client: daemon.client)
                        } catch {
                            dialogFailure = RemovalFailure(
                                title: errorTitle,
                                message: UserFacingError.text(error)
                            )
                        }
                    }
                } label: {
                    Text(verbatim: item.confirmation.destructiveButtonTitle)
                }
                Button("Cancel", role: .cancel) {
                    if pending?.id == item.id { pending = nil }
                }
            } message: { item in
                Text(verbatim: item.confirmation.dialogMessage)
            }
            .sheet(item: sheetItem) { item in
                RemoveCloudSheet(confirmation: item.confirmation) {
                    try await monitor.remove(confirmed: item.plan, client: daemon.client)
                }
            }
            // On the Volume settings tab, if the cloud was already deleted
            // outside Nimbus, the reload after a failed removal drops it from
            // the list and unmounts the tab (with its alert). Accepted: the
            // sidebar then shows the real state.
            .alert(
                dialogFailure?.title ?? "",
                isPresented: Binding(
                    get: { dialogFailure != nil },
                    set: { if !$0 { dialogFailure = nil } }
                ),
                presenting: dialogFailure
            ) { _ in
                Button("OK", role: .cancel) { dialogFailure = nil }
            } message: { failure in
                Text(verbatim: failure.message)
            }
    }
}

/// Compact confirmation sheet shown when removing a cloud that one or more
/// combines depend on. Runs the removal itself so it can show busy progress
/// and inline errors without dismissing first.
struct RemoveCloudSheet: View {
    static let sheetWidth: CGFloat = 460
    /// Fits a single combine row cleanly without excess empty space.
    static let minSheetHeight: CGFloat = 240
    /// Caps tall lists so `SheetChrome`'s `ScrollView` takes over.
    static let maxSheetHeight: CGFloat = 560
    /// Header (a two-line title, which most names wrap to at this width, and
    /// the two-line reassurance) + dividers + ScrollView vertical padding
    /// (`2 * Spacing.xl`) + action bar, measured from the snapshots. A longer
    /// title scrolls the body a little.
    private static let chromeHeight: CGFloat = 222

    enum Phase: Equatable {
        case confirming
        case removing
        case failed(String)
    }

    let confirmation: RemovalConfirmation
    let onRemove: @MainActor () async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.stratosphere) private var palette
    @State private var phase: Phase = .confirming
    @State private var bodyContentHeight: CGFloat?

    init(
        confirmation: RemovalConfirmation,
        onRemove: @escaping @MainActor () async throws -> Void = {}
    ) {
        self.confirmation = confirmation
        self.onRemove = onRemove
    }

    var body: some View {
        SheetChrome(
            titleVerbatim: confirmation.title,
            subtitleVerbatim: confirmation.reassurance
        ) {
            bodyContent
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { height in
                    if height > 0 {
                        bodyContentHeight = height
                    }
                }
        } actions: {
            actions
        }
        .frame(
            minWidth: Self.sheetWidth,
            idealWidth: Self.sheetWidth,
            maxWidth: Self.sheetWidth,
            minHeight: Self.minSheetHeight,
            idealHeight: sheetHeight,
            maxHeight: Self.maxSheetHeight
        )
        .interactiveDismissDisabled(phase == .removing)
    }

    private var sheetHeight: CGFloat {
        let measured = bodyContentHeight ?? estimatedBodyHeight
        return Self.fittedHeight(forContentHeight: measured)
    }

    static func fittedHeight(forContentHeight contentHeight: CGFloat) -> CGFloat {
        min(maxSheetHeight, max(minSheetHeight, ceil(contentHeight) + chromeHeight))
    }

    private var estimatedBodyHeight: CGFloat {
        let calloutEstimate = CGFloat(confirmation.calloutMessages.count) * 60
        let rowsEstimate: CGFloat = confirmation.rows.reduce(0) { total, row in
            total + (row.failedUploads > 0 ? 88 : 68)
        }
        return calloutEstimate + 52 + rowsEstimate
    }

    // MARK: - Body

    @ViewBuilder
    private var bodyContent: some View {
        if case .failed(let message) = phase {
            EmptyState(
                icon: "exclamationmark.triangle",
                titleVerbatim: confirmation.errorTitle,
                messageVerbatim: message,
                action: nil
            )
        } else {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.l) {
                ForEach(Array(confirmation.calloutMessages.enumerated()), id: \.offset) { _, message in
                    DestructiveCallout(verbatim: message)
                }

                FormSection(
                    title: LocalizedStringResource(
                        "Combines using this cloud",
                        comment: "Section heading in the Remove Cloud sheet above the list of combines (clouds made of other clouds) that include the cloud being removed."
                    ),
                    footer: nil
                ) {
                    ForEach(confirmation.rows) { row in
                        combineRow(row)
                    }
                }
            }
        }
    }

    private func combineRow(_ row: RemovalConfirmation.Row) -> some View {
        HStack(alignment: .top, spacing: DesignSystem.Spacing.s) {
            LogoTile(provider: "combine", size: .small)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                HStack(alignment: .center, spacing: DesignSystem.Spacing.s) {
                    Text(verbatim: row.combine)
                        .font(DesignSystem.Stratosphere.Typography.label)
                        .foregroundStyle(palette.textPrimary.color)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: DesignSystem.Spacing.s)
                    Chip(text: Text(verbatim: row.badgeText), status: badgeStatus(for: row.kind))
                }
                Text(verbatim: row.summary)
                    .font(DesignSystem.Stratosphere.Typography.detail)
                    .foregroundStyle(palette.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                if let failureLine = row.failedUploadsLine {
                    HStack(alignment: .top, spacing: DesignSystem.Spacing.xs) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(DesignSystem.Stratosphere.Typography.detail)
                            .foregroundStyle(palette.warning.color)
                            .accessibilityHidden(true)
                        Text(verbatim: failureLine)
                            .font(DesignSystem.Stratosphere.Typography.detail)
                            .foregroundStyle(palette.textPrimary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, DesignSystem.Spacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func badgeStatus(for kind: RemovalConfirmation.Kind) -> StratosphereStatus {
        switch kind {
        case .removed: .error
        case .updated: .muted
        case .needsEditing: .warning
        }
    }

    // MARK: - Actions

    @ViewBuilder
    private var actions: some View {
        if case .failed = phase {
            Button(String(localized: "Close", comment: "Button that closes a sheet.")) { dismiss() }
                .keyboardShortcut(.cancelAction)
        } else {
            if phase == .removing {
                ProgressView()
                    .controlSize(.small)
                Text("Removing…", comment: "Progress label in the Remove Cloud sheet while Nimbus updates affected combines and forgets the cloud.")
                    .font(DesignSystem.Typography.caption)
                    .foregroundStyle(palette.textSecondary.color)
            }
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(phase == .removing)
            Button(role: .destructive) {
                startRemoval()
            } label: {
                Text(verbatim: confirmation.destructiveButtonTitle)
            }
            .buttonStyle(.destructivePill(.small))
            .disabled(phase == .removing)
        }
    }

    private func startRemoval() {
        guard phase == .confirming else { return }
        phase = .removing
        // Unstructured task: removing from VolumeSettingsTab reloads the cloud
        // list and unmounts the tab before `remove` finishes, which would
        // cancel a view-bound `.task`.
        Task { @MainActor in
            do {
                try await onRemove()
                // Stay in `.removing` while dismissing so buttons never flash
                // enabled again during the dismissal animation.
                dismiss()
            } catch {
                phase = .failed(UserFacingError.text(error))
            }
        }
    }
}

#Preview("Mixed with failures") {
    RemoveCloudSheet(
        confirmation: RemovalConfirmation(
            cloud: "nimbus-test-a",
            rows: [
                .init(combine: "nimbus-test-solo", kind: .removed, droppedFolders: ["A"], failedUploads: 2),
                .init(combine: "nimbus-test-both", kind: .updated, droppedFolders: ["Work"], failedUploads: 1),
                .init(combine: "nimbus-test-raw", kind: .needsEditing, droppedFolders: [], failedUploads: 0),
            ],
            ownFailedUploads: 1
        )
    )
}
