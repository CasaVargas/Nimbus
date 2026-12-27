import AppKit
import SwiftUI

enum TransferFilter: String, CaseIterable, Identifiable {
    case all
    case crossRemoteDrops
    case manualCopies
    case syncJobs
    case backups

    var id: String { rawValue }

    func matches(_ transfer: Transfer) -> Bool {
        switch self {
        case .all: true
        case .crossRemoteDrops: transfer.origin == .crossRemoteDrop
        case .manualCopies: transfer.origin == .manual && transfer.operation == .copy
        case .syncJobs: transfer.operation == .sync && transfer.origin != .backup
        case .backups: transfer.origin == .backup
        }
    }

    func successfulCount(in transfers: [Transfer], remote: String?) -> Int {
        transfers.count { transfer in
            guard case .completed = transfer.status, matches(transfer) else { return false }
            return remote.map { transfer.involves(remote: $0) } ?? true
        }
    }

    var displayName: String {
        switch self {
        case .all: String(localized: "All", comment: "Transfers filter: show every transfer")
        case .crossRemoteDrops: String(localized: "Drops Between Clouds", comment: "Transfers filter: files the user dragged from one cloud to another")
        case .manualCopies: String(localized: "Manual Copies", comment: "Transfers filter: single copies the user started by hand")
        case .syncJobs: String(localized: "Sync Jobs", comment: "Transfers filter: syncs from the Copy Between Clouds screen")
        case .backups: String(localized: "Backups")
        }
    }
}

struct TransfersView: View {
    /// When set, only transfers that read from or write to this remote are
    /// listed (the volume pane's Transfers tab).
    var remoteFilter: String? = nil
    @Environment(TransferStore.self) private var transferStore
    @Environment(RcloneDaemon.self) private var daemon
    @Environment(AppRouter.self) private var router
    @State private var filter: TransferFilter = .all
    @State private var showRecent = true
    @State private var retryError: NimbusError?

    var body: some View {
        Group {
            if scopedTransfers.isEmpty {
                EmptyState(
                    icon: "arrow.up.arrow.down",
                    title: remoteFilter == nil ? "No Transfers" : "No Transfers Yet",
                    messageVerbatim: remoteFilter == nil
                        ? String(localized: "Copies between clouds appear here.", comment: "Text on an empty Transfers screen. Copies is a noun.")
                        : String(localized: "Copies and syncs that touch this volume appear here.", comment: "Text on a cloud's empty Transfers tab. Copies and syncs are nouns; this volume is this cloud."),
                    action: nil
                )
            } else {
                VStack(spacing: 0) {
                    activityHeader
                    Divider()
                    list
                }
            }
        }
        .navigationTitle(remoteFilter ?? String(localized: "Transfers"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker(String(localized: "Filter", comment: "Toolbar menu that chooses which transfers the list shows."), selection: $filter) {
                        ForEach(TransferFilter.allCases) { f in
                            Text(verbatim: f.displayName).tag(f)
                        }
                    }
                } label: {
                    Label(String(localized: "Filter", comment: "Toolbar menu that chooses which transfers the list shows."), systemImage: "line.3.horizontal.decrease.circle")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button(role: .destructive) {
                    Task { await transferStore.clearCompleted() }
                } label: {
                    Label(String(localized: "Clear Completed", comment: "Toolbar button: clears the finished transfers from the list. No files are deleted."), systemImage: "trash")
                }
                .disabled(filteredCompleted.isEmpty)
            }
        }
    }

    private var activityHeader: some View {
        HStack(spacing: DesignSystem.Spacing.l) {
            metric(value: filteredActive.count, label: LocalizedStringResource("Active", comment: "Transfers screen, beside a count: the transfers running now."), tint: DesignSystem.Color.semantic.statusInfo)
            Divider().frame(height: 28)
            metric(value: filter.successfulCount(in: transferStore.transfers, remote: remoteFilter), label: LocalizedStringResource("Completed", comment: "Transfers screen, beside a count: the transfers that have finished."), tint: DesignSystem.Color.semantic.statusOK)
            Spacer()
            if !filteredActive.isEmpty {
                Label(String(localized: "Working in the background", comment: "Beside the counts on the Transfers screen while transfers run: Nimbus is working in the background."), systemImage: "bolt.horizontal.circle")
                    .font(DesignSystem.Typography.caption)
                    .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
            }
        }
        .padding(.horizontal, DesignSystem.Spacing.l)
        .frame(minHeight: 58)
        .background(DesignSystem.Color.semantic.surfaceSubtle.opacity(0.45))
    }

    private func metric(value: Int, label: LocalizedStringResource, tint: Color) -> some View {
        HStack(spacing: DesignSystem.Spacing.s) {
            Text(verbatim: "\(value)")
                .font(DesignSystem.Typography.titleEmphasized)
                .foregroundStyle(tint)
                .monospacedDigit()
            Text(label)
                .font(DesignSystem.Typography.caption)
                .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var list: some View {
        List {
            if !filteredActive.isEmpty {
                Section {
                    ForEach(filteredActive) { transfer in
                        TransferRow(transfer: transfer)
                            .contextMenu {
                                Button("Cancel Transfer", systemImage: "xmark.circle") {
                                    Task {
                                        if transfer.origin == .finder || transfer.origin == .restic {
                                            await transferStore.cancel(id: transfer.id)
                                        } else if let jobID = transfer.jobID {
                                            await transferStore.stop(jobId: jobID, client: daemon.client)
                                        }
                                    }
                                }
                                .disabled(transfer.origin != .finder && transfer.origin != .restic && transfer.jobID == nil)
                            }
                    }
                } header: {
                    sectionHeader(LocalizedStringResource("Active", comment: "Transfers screen, beside a count: the transfers running now."), count: filteredActive.count)
                }
            }
            if !filteredCompleted.isEmpty {
                Section {
                    if showRecent {
                        ForEach(Array(filteredCompleted.prefix(50))) { transfer in
                            TransferRow(
                                transfer: transfer,
                                onRetry: transfer.retryRequest == nil ? nil : { retry(transfer) }
                            )
                            .contextMenu {
                                if transfer.retryRequest != nil {
                                    Button(Self.retryTitle, systemImage: "arrow.clockwise") {
                                        retry(transfer)
                                    }
                                }
                                if let destination = transfer.showableDestination {
                                    Button(String(localized: "Show Destination", comment: "Menu item on a finished transfer: opens the folder the files were copied to."), systemImage: "folder") {
                                        show(destination)
                                    }
                                }
                                Button(String(localized: "Remove from List", comment: "Menu item: takes one finished transfer off the list. No files are deleted."), systemImage: "trash") {
                                    Task { await transferStore.remove(id: transfer.id) }
                                }
                            }
                        }
                    }
                } header: {
                    // Custom header supplies its own disclosure — the system
                    // Section(isExpanded:) chevron doesn't render for custom
                    // headers in inset lists on macOS.
                    Button {
                        withAnimation(DesignSystem.Motion.snappy) { showRecent.toggle() }
                    } label: {
                        sectionHeader(LocalizedStringResource("Recent", comment: "Heading above the transfers that finished recently."), count: filteredCompleted.count, disclosure: showRecent)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .listStyle(.inset)
        .alert(
            String(localized: "Couldn't Retry the Transfer", comment: "Title of the alert shown when starting a failed transfer again didn't work."),
            isPresented: Binding(get: { retryError != nil }, set: { if !$0 { retryError = nil } }),
            presenting: retryError
        ) { _ in
            Button("OK", role: .cancel) { retryError = nil }
        } message: { error in
            Text(verbatim: error.message)
        }
    }

    static let retryTitle = String(localized: "Retry", comment: "Button and menu item on a failed or cancelled transfer: starts the same transfer again.")

    /// Starts the transfer again as a new row; the old one stays listed.
    private func retry(_ transfer: Transfer) {
        let starter = RcloneClientAdapter(client: daemon.client)
        Task {
            do {
                try await transferStore.retry(id: transfer.id, using: starter)
            } catch {
                retryError = NimbusError.classify(error)
            }
        }
    }

    /// Opens the browser at a cloud destination; reveals one on this Mac in Finder.
    private func show(_ destination: TransferDestination) {
        switch destination {
        case .cloud:
            router.pending = destination.route
        case .local(let path):
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
    }

    private func sectionHeader(_ title: LocalizedStringResource, count: Int, disclosure: Bool? = nil) -> some View {
        HStack {
            Text(title)
                .font(DesignSystem.Typography.captionEmphasized)
                .textCase(.uppercase)
                .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
            if let disclosure {
                Image(systemName: "chevron.right")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 8, height: 8)
                    .rotationEffect(.degrees(disclosure ? 90 : 0))
                    .foregroundStyle(DesignSystem.Color.semantic.textTertiary)
            }
            Spacer()
            Text(verbatim: "\(count)")
                .font(DesignSystem.Typography.caption)
                .foregroundStyle(DesignSystem.Color.semantic.textTertiary)
        }
        .contentShape(Rectangle())
    }

    private var filteredActive: [Transfer] {
        applyFilter(transferStore.activeTransfers)
    }

    private var filteredCompleted: [Transfer] {
        applyFilter(transferStore.completedTransfers).sorted { lhs, rhs in
            (lhs.completedAt ?? lhs.startedAt) > (rhs.completedAt ?? rhs.startedAt)
        }
    }

    private var scopedTransfers: [Transfer] {
        guard let remoteFilter else { return transferStore.transfers }
        return transferStore.transfers.filter { $0.involves(remote: remoteFilter) }
    }

    private func applyFilter(_ transfers: [Transfer]) -> [Transfer] {
        let transfers = remoteFilter.map { name in transfers.filter { $0.involves(remote: name) } } ?? transfers
        return transfers.filter(filter.matches)
    }
}
