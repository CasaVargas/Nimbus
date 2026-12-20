import SwiftUI
import RcloneKit
import os

/// Detail pane for one remote: header, capacity gauge, tabs, and the
/// transfer drawer. Owns nothing persistent; the browser, transfers, and
/// mounts views it hosts keep their own state.
struct VolumeView: View {
    let remote: Remote
    /// Every configured cloud, so an alias can show the service it points at.
    var allRemotes: [Remote] = []
    /// A tab another surface asked for ("Show Transfers"); applied, then cleared.
    @Binding var requestedTab: VolumeTab?
    var browseTarget: BrowseTarget?
    /// (source remote, source path) for the Copy & Sync tool.
    var onSync: (String, String) -> Void

    @Environment(RcloneDaemon.self) private var daemon
    @Environment(RemoteStatusService.self) private var statusService
    @Environment(ProviderDirectory.self) private var providers
    @Environment(FileProviderBridge.self) private var fileProviderBridge
    @Environment(MountConfigStore.self) private var mountConfigs
    @Environment(AppSettings.self) private var settings
    /// Optional: the view is also hosted where no monitor is installed.
    @Environment(CloudMonitor.self) private var monitor: CloudMonitor?

    @State private var tab: VolumeTab = Self.initialTab
    @State private var showEditRaw = false
    @State private var editingCombineMembers: [CombineClouds.Member]?
    @State private var openRawAfterCombineDismiss = false
    @State private var browserModel: BrowserViewModel?
    @State private var quickLookHost = QuickLookHost()
    @State private var integrationError: NimbusError?

    private static let quotaRefreshInterval: Duration = .seconds(300)

    /// Debug builds honor `-debugInitialVolumeTab <files|transfers|finder|settings>`
    /// so screenshots and UI checks can land on a tab without a click.
    private static var initialTab: VolumeTab {
        #if DEBUG
        if let raw = UserDefaults.standard.string(forKey: "debugInitialVolumeTab"),
           let tab = VolumeTab(rawValue: raw) {
            return tab
        }
        #endif
        return .files
    }

    private var resolvedType: String {
        CloudNaming.resolvedType(of: remote, in: allRemotes)
    }

    private var isInFinder: Bool {
        FinderIntegration.isShown(remote: remote.name, settings: settings)
    }

    var body: some View {
        let status = statusService.statuses[remote.name] ?? .unknown
        let combined = CloudTopology.combinedQuota(of: remote, in: allRemotes, quotas: statusService.quotas, status: status)
        let quota = CloudTopology.multiTypes.contains(remote.type)
            ? combined?.quota
            : statusService.quotas[remote.name]
        VolumePaneLayout {
            VolumeHeader(
                remote: remote,
                badgeType: resolvedType,
                providerName: CloudNaming.providerName(forType: resolvedType, directory: providers),
                quota: quota,
                storageNote: combined?.note,
                status: status,
                isInFinder: isInFinder,
                onPrimary: { Task { await primaryAction() } },
                onSync: { onSync(remote.name, "") },
                onEdit: { openEdit() }
            )
            VolumeTabBar(selection: $tab)
            tabContent
                .glassContentSurface()
            TransferDrawer(onShowAll: { tab = .transfers })
        }
        .navigationTitle(remote.name)
        .toolbar {
            ToolbarItem(placement: .status) {
                TransferPillView(onTap: { tab = .transfers })
            }
            if tab == .files {
                ToolbarItem(placement: .primaryAction) {
                    @Bindable var settings = settings
                    Toggle(isOn: $settings.inspectorVisible) {
                        Label("Inspector", systemImage: "sidebar.right")
                    }
                    .help("Show or hide the inspector")
                }
            }
        }
        .onChange(of: requestedTab, initial: true) { _, requested in
            guard let requested else { return }
            tab = requested
            requestedTab = nil
        }
        .task(id: remote.name) {
            if browserModel == nil {
                let model = BrowserViewModel(
                    client: daemon.client,
                    settings: settings,
                    capabilityEntries: BrowserViewModel.capabilityEntries(from: allRemotes))
                model.statusService = statusService
                model.remote = remote.name
                model.path = browseTarget?.remote == remote.name ? (browseTarget?.path ?? "") : ""
                model.pendingSelection = browseTarget?.remote == remote.name ? browseTarget?.select : nil
                browserModel = model
            }
            // Combines and unions sum their members' quotas; their own `about`
            // is never displayed.
            guard !CloudTopology.multiTypes.contains(remote.type) else { return }
            if statusService.quotas[remote.name] == nil {
                await statusService.refreshQuota(remote.name)
            }
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.quotaRefreshInterval)
                guard !Task.isCancelled else { return }
                await statusService.refreshQuota(remote.name)
            }
        }
        // The browser routes with the saved configs and the capabilities the
        // monitor records after each load, so it follows that record. Attached
        // once to the view, not to a row.
        .onChange(of: monitor?.capabilitiesRevision) {
            let entries = BrowserViewModel.capabilityEntries(from: allRemotes)
            Task { await browserModel?.updateCapabilityEntries(entries) }
        }
        .onChange(of: remote.config["upstreams"]) { _, newUpstreams in
            guard remote.type == "combine", let browserModel else { return }
            let folderNames = Set(CombineUpstreams.parse(newUpstreams ?? "").map(\.folder))
            Task {
                await refreshCombineBrowser(browserModel, folderNames: folderNames)
            }
        }
        .sheet(
            isPresented: Binding(
                get: { editingCombineMembers != nil },
                set: { if !$0 { editingCombineMembers = nil } }
            ),
            onDismiss: {
                if openRawAfterCombineDismiss {
                    openRawAfterCombineDismiss = false
                    showEditRaw = true
                }
            }
        ) {
            if let members = editingCombineMembers {
                CombineCloudsSheet(
                    client: daemon.client,
                    editing: remote.name,
                    members: members,
                    remotes: allRemotes,
                    settings: settings,
                    onEditRaw: { openRawAfterCombineDismiss = true }
                )
            }
        }
        .sheet(isPresented: $showEditRaw) {
            EditRemoteSheet(client: daemon.client, remote: remote, onDismiss: {
                NotificationCenter.default.post(name: .nimbusRemotesChanged, object: nil)
            })
        }
        .alert(
            "Couldn't update Finder",
            isPresented: Binding(get: { integrationError != nil }, set: { if !$0 { integrationError = nil } }),
            presenting: integrationError
        ) { _ in
            Button("OK", role: .cancel) { integrationError = nil }
        } message: { error in
            Text(verbatim: error.message)
        }
    }

    /// The Files tab stays mounted (hidden, not removed) while another tab
    /// shows, so switching tabs never drops the listing, selection, or
    /// navigation history.
    @ViewBuilder
    private var tabContent: some View {
        @Bindable var settings = settings
        ZStack {
            if let browserModel {
                HStack(spacing: 0) {
                    BrowserView(
                        remoteName: remote.name,
                        initialPath: browserModel.path,
                        browseTarget: browseTarget,
                        showsToolbar: tab == .files,
                        sharedModel: browserModel,
                        inspectorVisible: $settings.inspectorVisible
                    )
                    if settings.inspectorVisible {
                        Divider()
                        FileInspector(
                            remote: remote.name,
                            model: browserModel,
                            onQuickLook: { items in Task { await quickLook(items) } },
                            onShare: { items in
                                let client = RcloneClientAdapter(client: daemon.client)
                                Task { await ShareHost.shared.share(items, remote: remote.name, client: client) }
                            },
                            onCopy: { file in onSync(remote.name, file.isDir ? file.path : (file.path as NSString).deletingLastPathComponent) }
                        )
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .animation(DesignSystem.Motion.smooth, value: settings.inspectorVisible)
                .opacity(tab == .files ? 1 : 0)
                .allowsHitTesting(tab == .files)
                .accessibilityHidden(tab != .files)
            }

            switch tab {
            case .files:
                EmptyView()
            case .transfers:
                // No fill of their own: they sit on the tab's glass.
                TransfersView(remoteFilter: remote.name)
                    .scrollContentBackground(.hidden)
            case .finder:
                MountsView(remoteFilter: remote.name)
                    .scrollContentBackground(.hidden)
            case .settings:
                VolumeSettingsTab(remote: remote, onEdit: { openEdit() })
                    .scrollContentBackground(.hidden)
            }
        }
    }

    private func openEdit() {
        if let members = CombineClouds.editableMembers(of: remote, in: allRemotes) {
            editingCombineMembers = members
        } else {
            showEditRaw = true
        }
    }

    private func refreshCombineBrowser(_ browserModel: BrowserViewModel, folderNames: Set<String>) async {
        let topFolder = browserModel.path.split(separator: "/").first.map(String.init)
        if let topFolder, !folderNames.contains(topFolder) {
            await browserModel.navigateTo(path: "")
        } else {
            await browserModel.loadFiles()
        }
    }

    private func quickLook(_ items: [FileItem]) async {
        guard !items.isEmpty else { return }
        let provider = QuickLookHost.provider(
            forRemote: remote.name,
            bridge: fileProviderBridge,
            client: RcloneClientAdapter(client: daemon.client)
        )
        await quickLookHost.show(items: items, provider: provider, remote: remote.name)
    }

    private func primaryAction() async {
        if isInFinder {
            await FinderIntegration.open(remote: remote.name, bridge: fileProviderBridge)
            return
        }
        do {
            try await FinderIntegration.show(remote: remote.name, settings: settings, bridge: fileProviderBridge)
            FinderIntegration.ensureConfig(remote: remote.name, store: mountConfigs, settings: settings)
        } catch {
            integrationError = NimbusError.classify(error)
        }
    }
}
