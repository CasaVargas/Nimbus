import SwiftUI
import RcloneKit
import os

struct BrowserView: View {
    let remoteName: String
    var initialPath: String = ""
    /// When this changes and its `remote` matches `remoteName`, the browser
    /// navigates to `path` on the live view model (no view recreation).
    var browseTarget: BrowseTarget?
    /// False while another volume tab is in front: the browser's toolbar
    /// items and menu actions step aside so ⌘N can't create folders from
    /// the Settings tab.
    var showsToolbar: Bool = true
    /// Optional model owned by the parent (the volume pane shares it with
    /// the inspector). When nil the browser creates and owns its own.
    var sharedModel: BrowserViewModel? = nil
    /// Whether the inspector is showing (File > Get Info toggles it). Nil
    /// where there isn't one.
    var inspectorVisible: Binding<Bool>? = nil
    @Environment(RcloneDaemon.self) private var daemon
    @Environment(AppSettings.self) private var settings
    @Environment(BookmarkStore.self) private var bookmarkStore
    @Environment(TransferStore.self) private var transferStore
    @Environment(FileProviderBridge.self) private var fileProviderBridge
    @Environment(RemoteStatusService.self) private var statusService
    /// Optional: the browser is also hosted where no monitor is installed.
    @Environment(CloudMonitor.self) private var monitor: CloudMonitor?
    @State private var viewModel: BrowserViewModel?
    @State private var pendingCopy: CopyRequest?
    /// A paste whose items have names the folder already has, waiting on
    /// the person's choice; `pasteCopies` is what it will start.
    @State private var pendingPaste: CopyRequest?
    @State private var pasteCopies: [BrowserPaste.Copy] = []
    /// Bumped by Copy, so Paste is enabled at once in the grid and gallery.
    @State private var clipboardVersion = 0
    /// An empty folder takes focus so Edit > Paste reaches it.
    @FocusState private var emptyFolderFocused: Bool
    /// Local files dropped on the browser, waiting on the Send sheet.
    @State private var pendingSend: SendRequest?
    @State private var quickLookHost = QuickLookHost()
    /// Draws the gallery's pictures. Made with the view model, once the
    /// daemon client is known.
    @State private var thumbnailLoader: BrowserThumbnailLoader?
    @State private var opener: BrowserOpener?
    /// Keeps the file promises of list rows dragged out to Finder. Made
    /// once, so a promise in flight keeps its writer across re-renders.
    @State private var promiseWriter: FilePromiseWriter?
    @State private var actionError: ActionError?
    /// An Export As… is under way, from checking the document until its transfer
    /// starts; another one meanwhile is ignored.
    @State private var isExporting = false
    /// True while Export As… asks the cloud about the document, before its panel.
    @State private var isPreparingExport = false
    /// A Download… whose folder already has some of the names, waiting on
    /// the existing-files question.
    @State private var pendingDownload: PendingDownload?

    private struct PendingDownload: Identifiable {
        let id = UUID()
        let refs: [NimbusFileRef]
        let folder: URL
        let existing: [String]
    }

    private struct ActionError: Equatable {
        let title: String
        let message: String
    }

    var body: some View {
        Group {
            if let viewModel {
                VStack(spacing: 0) {
                    breadcrumb(viewModel: viewModel)

                    Divider()

                    if let error = viewModel.error {
                        errorState(for: error, viewModel: viewModel)
                    } else if viewModel.isLoading && viewModel.files.isEmpty {
                        skeletonRows
                            .overlay(alignment: .bottom) {
                                if viewModel.isSlow { slowNotice }
                            }
                    } else if viewModel.files.isEmpty {
                        EmptyState(
                            icon: "folder",
                            title: LocalizedStringResource("Empty Folder", comment: "Title shown in place of the files when a folder has none. Empty is an adjective."),
                            message: viewModel.protectsTopLevel ? nil : "Drop files here or use ⌘N to create a folder.",
                            action: viewModel.protectsTopLevel
                                ? nil
                                : .init(label: "New Folder", perform: { viewModel.showNewFolderDialog = true })
                        )
                        .focusable()
                        .focusEffectDisabled()
                        .focused($emptyFolderFocused)
                        .onAppear { emptyFolderFocused = true }
                    } else {
                        switch viewModel.viewMode {
                        case .list:
                            FileTable(
                                files: viewModel.sortedFiles,
                                remote: remoteName,
                                selection: viewModel.selection,
                                keyboard: viewModel.keyboard,
                                sortField: Binding(
                                    get: { viewModel.sortField },
                                    set: { viewModel.sortField = $0 }
                                ),
                                sortAscending: Binding(
                                    get: { viewModel.sortAscending },
                                    set: { viewModel.sortAscending = $0 }
                                ),
                                onOpen: { file in handleOpen(file, viewModel: viewModel) },
                                onContextAction: { file, action in handleAction(file, action, viewModel: viewModel) },
                                onQuickLook: { items in previewFiles(items) },
                                allowsModifying: !viewModel.protectsTopLevel,
                                promiseWriter: promiseWriter,
                                isInFinder: isInFinder,
                                serviceDocument: { viewModel.serviceDocuments.document(for: $0) },
                                editCommands: editCommands(viewModel: viewModel)
                            )
                        case .grid:
                            FileGrid(
                                files: viewModel.sortedFiles,
                                remote: remoteName,
                                selection: viewModel.selection,
                                onOpen: { file in handleOpen(file, viewModel: viewModel) },
                                onContextAction: { file, action in handleAction(file, action, viewModel: viewModel) },
                                allowsModifying: !viewModel.protectsTopLevel,
                                isInFinder: isInFinder,
                                serviceDocument: { viewModel.serviceDocuments.document(for: $0) }
                            )
                        case .gallery:
                            FileGallery(
                                files: viewModel.sortedFiles,
                                remote: remoteName,
                                selection: viewModel.selection,
                                thumbnails: thumbnailLoader,
                                onOpen: { file in handleOpen(file, viewModel: viewModel) },
                                onContextAction: { file, action in handleAction(file, action, viewModel: viewModel) },
                                onQuickLook: { items in previewFiles(items) },
                                allowsModifying: !viewModel.protectsTopLevel,
                                isInFinder: isInFinder,
                                serviceDocument: { viewModel.serviceDocuments.document(for: $0) }
                            )
                        }
                    }
                }
                // The grid, the gallery and an empty folder get Edit > Copy
                // and Paste here when they have focus. The list answers them
                // itself (`FileTableView`); a focused text field comes first.
                .onCommand(#selector(NSText.copy(_:)), perform: editCommands(viewModel: viewModel).copy)
                .onCommand(#selector(NSText.paste(_:)), perform: pasteCommand(viewModel: viewModel))
                .overlay(alignment: .bottom) {
                    if ShareHost.shared.isPreparing {
                        busyCapsule {
                            Label("Getting ready to share…", systemImage: "square.and.arrow.up")
                        }
                    } else if isPreparingExport {
                        busyCapsule {
                            Label {
                                Text("Preparing export…", comment: "Shown at the bottom of the browser while Export As… checks a Google document in the cloud, before its save panel opens.")
                            } icon: {
                                Image(systemName: "square.and.arrow.down")
                            }
                        }
                    } else if opener?.isPreparing == true {
                        busyCapsule {
                            Label {
                                Text("Opening…", comment: "Shown at the bottom of the browser while a file from the cloud is downloaded to be opened in an app.")
                            } icon: {
                                Image(systemName: "arrow.up.forward.app")
                            }
                        }
                    }
                }
                .overlay {
                    if viewModel.isLoading && !viewModel.files.isEmpty {
                        ProgressView()
                            .controlSize(.large)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(.ultraThinMaterial)
                    }
                }
                .modifier(Conditional(enabled: showsToolbar, modifier: BrowserToolbar(
                    viewMode: Binding(
                        get: { viewModel.viewMode },
                        set: { viewModel.viewMode = $0 }
                    ),
                    sortField: Binding(
                        get: { viewModel.sortField },
                        set: { viewModel.sortField = $0 }
                    ),
                    sortAscending: Binding(
                        get: { viewModel.sortAscending },
                        set: { viewModel.sortAscending = $0 }
                    ),
                    canGoBack: viewModel.canGoBack,
                    canGoForward: viewModel.canGoForward,
                    onBack: { Task { await viewModel.goBack() } },
                    onForward: { Task { await viewModel.goForward() } },
                    onNewFolder: { viewModel.showNewFolderDialog = true },
                    canCreateFolder: !viewModel.protectsTopLevel,
                    onUpload: { chooseFilesToUpload(viewModel: viewModel) },
                    canUpload: !viewModel.protectsTopLevel,
                    onRefresh: { Task { await viewModel.loadFiles() } }
                )))
                .dropDestination(for: BrowserDrop.self) { drops, _ in
                    // Nothing can be created at a fixed top level.
                    if viewModel.protectsTopLevel { return false }
                    let (refs, urls) = BrowserDrop.split(drops)
                    if upload(urls, viewModel: viewModel) { return true }
                    return handleDrop(refs: refs, viewModel: viewModel)
                }
                .focusedSceneValue(\.browserActions, !showsToolbar ? nil : BrowserMenuActions(
                    canGoBack: viewModel.canGoBack,
                    canGoForward: viewModel.canGoForward,
                    viewMode: viewModel.viewMode,
                    goBack: { Task { await viewModel.goBack() } },
                    goForward: { Task { await viewModel.goForward() } },
                    newFolder: { viewModel.showNewFolderDialog = true },
                    canCreateFolder: !viewModel.protectsTopLevel,
                    upload: { chooseFilesToUpload(viewModel: viewModel) },
                    canUpload: !viewModel.protectsTopLevel,
                    duplicate: { duplicate(actionItems(for: nil, viewModel: viewModel), viewModel: viewModel) },
                    canDuplicate: canDuplicate(viewModel: viewModel),
                    refresh: {
                        Task { await viewModel.loadFiles() }
                        // ⌘R refreshes this cloud in Finder too.
                        let remote = remoteName
                        Task { await FileProviderBridge.signalWorkingSets(remote: remote) }
                    },
                    setViewMode: { viewModel.viewMode = $0 },
                    canDownload: !viewModel.selection.ids.isEmpty,
                    download: { downloadToMac(selectedFiles(viewModel)) },
                    file: fileMenuState(viewModel),
                    open: { open(selectedFiles(viewModel), viewModel: viewModel) },
                    perform: { action in
                        let selected = liveSelection(viewModel)
                        if selected.count == 1 { handleAction(selected[0], action, viewModel: viewModel) }
                    },
                    quickLook: { previewFiles(selectedFiles(viewModel).filter { !$0.isDir }) },
                    getInfo: { inspectorVisible?.wrappedValue.toggle() }
                ))
            } else {
                ProgressView("Loading...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(remoteName)
        .task {
            let vm = sharedModel ?? BrowserViewModel(client: daemon.client, settings: settings)
            if vm.remote.isEmpty {
                vm.remote = remoteName
                vm.path = initialPath
            }
            viewModel = vm
            if thumbnailLoader == nil {
                thumbnailLoader = BrowserThumbnailLoader(
                    client: RcloneClientAdapter(client: daemon.client),
                    cache: BrowserThumbnailLoader.defaultCache()
                )
            }
            if opener == nil {
                opener = makeOpener()
            }
            if promiseWriter == nil {
                let settings = settings
                promiseWriter = FilePromiseWriter(
                    downloader: MacDownloader(
                        transferStore: transferStore,
                        rclone: RcloneClientAdapter(client: daemon.client)
                    ),
                    policy: { MacDownloader.dropPolicy(settings.defaultConflictPolicy) }
                )
            }
            await vm.loadFiles()
        }
        .onChange(of: browseTarget) { _, newValue in
            // browseTarget is a one-shot trigger for an IN-REMOTE jump on the
            // already-live browser. A CROSS-REMOTE jump recreates this view
            // (.id(remote) in ContentView) and is seeded via initialPath in
            // .task instead — .onChange does not fire on a fresh view's first
            // value, so there's no double-load. If a target somehow arrives
            // before .task builds the view model, the guard drops it (the
            // cross-remote/initialPath path covers first load).
            guard let target = newValue, target.remote == remoteName,
                  let viewModel else { return }
            Task { await viewModel.navigateTo(path: target.path, selecting: target.select) }
        }
        .alert("New Folder", isPresented: Binding(
            get: { viewModel?.showNewFolderDialog ?? false },
            set: { viewModel?.showNewFolderDialog = $0 }
        )) {
            TextField("Folder name", text: Binding(
                get: { viewModel?.newFolderName ?? "" },
                set: { viewModel?.newFolderName = $0 }
            ))
            Button("Create") {
                if let viewModel {
                    let name = viewModel.newFolderName
                    viewModel.newFolderName = ""
                    Task {
                        do {
                            try await viewModel.createFolder(name: name)
                        } catch {
                            actionError = ActionError(title: String(localized: "Couldn't Create Folder"), message: NimbusError.classify(error).message)
                        }
                    }
                }
            }
            Button("Cancel", role: .cancel) { viewModel?.newFolderName = "" }
        }
        .alert("Rename", isPresented: Binding(
            get: { viewModel?.renamingFile != nil },
            set: { if !$0 { viewModel?.endRename() } }
        )) {
            TextField("New name", text: Binding(
                get: { viewModel?.renameText ?? "" },
                set: { viewModel?.renameText = $0 }
            ))
            // A new field each time: a macOS alert's field opens empty unless renameText changed.
            .id(viewModel?.renameAttempt)
            Button("Rename") {
                if let viewModel, let file = viewModel.renamingFile {
                    let newName = viewModel.renamedFileName
                    viewModel.endRename()
                    if let newName {
                        Task {
                            do {
                                try await viewModel.renameItem(oldPath: file.path, newName: newName)
                            } catch {
                                actionError = ActionError(title: String(localized: "Couldn't Rename"), message: NimbusError.classify(error).message)
                            }
                        }
                    }
                }
            }
            .disabled(viewModel?.renameTextIsBlank ?? true)
            Button("Cancel", role: .cancel) { viewModel?.endRename() }
        }
        .alert(
            viewModel?.pendingDelete?.title ?? "",
            isPresented: Binding(
                get: { viewModel?.pendingDelete != nil },
                set: { if !$0 { viewModel?.cancelDelete() } }
            ),
            presenting: viewModel?.pendingDelete
        ) { _ in
            Button("Delete", role: .destructive) {
                guard let viewModel else { return }
                Task {
                    do {
                        try await viewModel.confirmDelete()
                    } catch {
                        actionError = ActionError(title: String(localized: "Couldn't Delete"), message: NimbusError.classify(error).message)
                    }
                }
            }
            Button("Cancel", role: .cancel) { viewModel?.cancelDelete() }
        } message: { pending in
            Text(verbatim: pending.message)
        }
        .alert(
            actionError?.title ?? String(localized: "Couldn't Complete Action"),
            isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } }),
            presenting: actionError
        ) { _ in
            Button("OK", role: .cancel) { actionError = nil }
        } message: { current in
            Text(verbatim: current.message)
        }
        .alert(
            pendingDownload.map(Self.existingTitle) ?? "",
            isPresented: Binding(get: { pendingDownload != nil }, set: { if !$0 { pendingDownload = nil } }),
            presenting: pendingDownload
        ) { pending in
            Button(String(localized: "Keep Both", comment: "Choice or button for when a file already exists at the destination: both files are kept, the new one under another name.")) {
                startDownload(pending.refs, to: pending.folder, policy: .rename)
            }
            Button(String(localized: "Skip", comment: "Choice for when a file already exists at the destination: that file is not copied, and the existing one stays as it is.")) {
                startDownload(pending.refs, to: pending.folder, policy: .skip)
            }
            Button(String(localized: "Replace", comment: "Choice or button for when a file already exists at the destination: it is replaced by the new one."), role: .destructive) {
                startDownload(pending.refs, to: pending.folder, policy: .overwrite)
            }
            Button("Cancel", role: .cancel) { pendingDownload = nil }
        } message: { _ in
            Text(ConflictPolicy.keepBothExplanation)
        }
        .sheet(item: $pendingCopy) { _ in
            ConfirmCopySheet(request: $pendingCopy) { req in
                Task {
                    let coord = makeCoordinator()
                    do {
                        try await coord.apply(
                            .crossRemote(items: req.items, sourceRemote: req.sourceRemote, target: req.target),
                            conflictPolicy: req.conflictPolicy
                        )
                    } catch {
                        Logger(subsystem: "app.casavargas.nimbus", category: "browser")
                            .error("Cross-remote copy failed: \(String(describing: error))")
                    }
                }
            }
        }
        .sheet(item: $pendingPaste) { _ in
            ConfirmCopySheet(request: $pendingPaste) { req in
                runCopies(pasteCopies, policy: req.conflictPolicy, errorTitle: Self.pasteErrorTitle)
            }
        }
        .sheet(item: $pendingSend) { request in
            SendToNimbusSheet(
                request: request,
                remoteNames: sendDestinations,
                lastRemote: remoteName,
                lastPath: viewModel?.path ?? "",
                client: daemon.client,
                onAddCloud: {},
                onSent: { _, _ in }
            )
        }
        // A transfer touching this cloud finished: what it brought is listed.
        .onChange(of: activeTransferCount) { old, new in
            guard new < old, let viewModel else { return }
            Task { await viewModel.loadFiles() }
        }
    }

    private var activeTransferCount: Int {
        transferStore.activeTransfers.count { $0.involves(remote: remoteName) }
    }

    /// Clouds the Send sheet offers for a Finder drop: this one first.
    private var sendDestinations: [String] {
        [remoteName] + (monitor?.remotes.map(\.name) ?? []).filter { $0 != remoteName }
    }

    private func makeCoordinator() -> DragDropCoordinator {
        DragDropCoordinator(
            transferStore: transferStore,
            rclone: RcloneClientAdapter(client: daemon.client)
        )
    }

    /// Local files headed for the folder a browser shows, from a Finder drop
    /// or the Upload… command. nil at a fixed top level, where nothing can
    /// be added, or when none of the files exist.
    static func uploadRequest(for urls: [URL], protectsTopLevel: Bool) -> SendRequest? {
        protectsTopLevel ? nil : SendRequest(urls: urls)
    }

    /// Files from Finder: ask where they go, with this folder filled in.
    private func upload(_ urls: [URL], viewModel: BrowserViewModel) -> Bool {
        guard let request = Self.uploadRequest(for: urls, protectsTopLevel: viewModel.protectsTopLevel) else {
            return false
        }
        pendingSend = request
        return true
    }

    /// The Upload… command: the chosen files go the way dropped ones do.
    private func chooseFilesToUpload(viewModel: BrowserViewModel) {
        guard !viewModel.protectsTopLevel else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.prompt = String(localized: "Choose")
        guard panel.runModal() == .OK else { return }
        _ = upload(panel.urls, viewModel: viewModel)
    }

    private func handleDrop(refs: [NimbusFileRef], viewModel: BrowserViewModel) -> Bool {
        let coord = makeCoordinator()
        let target = DropIntent.DropTarget(remote: remoteName, path: viewModel.path)
        do {
            let intent = try coord.resolve(drop: refs, onto: target)
            switch intent {
            case .crossRemote(let items, let sourceRemote, let resolvedTarget):
                pendingCopy = CopyRequest(
                    sourceRemote: sourceRemote,
                    target: resolvedTarget,
                    items: items,
                    conflictPolicy: settings.defaultConflictPolicy
                )
                return true
            case .withinRemote, .toFinder:
                // Not wired yet: see the note in `DragDropCoordinator.apply`
                // before wiring a within-remote move.
                // Same-remote drops are handled inline by SwiftUI (move/copy via DnD chrome);
                // Phase 1 doesn't implement in-browser within-remote drag operations beyond
                // what the table/grid handle natively.
                return false
            }
        } catch {
            Logger(subsystem: "app.casavargas.nimbus", category: "browser")
                .warning("Drop resolve error: \(String(describing: error))")
            return false
        }
    }

    private func breadcrumb(viewModel: BrowserViewModel) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DesignSystem.Spacing.xs) {
                ForEach(Array(viewModel.pathComponents.enumerated()), id: \.offset) { index, component in
                    if index > 0 {
                        Image(systemName: "chevron.right")
                            .font(DesignSystem.Typography.caption)
                            .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                    }
                    Button {
                        Task { await viewModel.navigateTo(path: component.path) }
                    } label: {
                        if index == 0 {
                            Label(remoteName, systemImage: "cloud")
                        } else {
                            Text(component.name)
                        }
                    }
                    .buttonStyle(.plain)
                    .font(index == viewModel.pathComponents.count - 1
                          ? DesignSystem.Typography.bodyEmphasized
                          : DesignSystem.Typography.body)
                    .foregroundStyle(index == viewModel.pathComponents.count - 1
                                     ? DesignSystem.Color.semantic.textPrimary : DesignSystem.Color.semantic.textSecondary)
                }
            }
            .padding(.horizontal, DesignSystem.Spacing.l)
            .frame(height: 38)
        }
        .accessibilityLabel("Current folder")
    }

    /// Open for a file in the list or its context menu: the whole selection when the file is part of it.
    private func handleOpen(_ file: FileItem, viewModel: BrowserViewModel) {
        open(actionItems(for: file, viewModel: viewModel), viewModel: viewModel)
    }

    /// Opens `items` as Finder would: a lone folder is entered, files open in
    /// their apps, and folders among several items are skipped.
    private func open(_ items: [FileItem], viewModel: BrowserViewModel) {
        switch viewModel.openPlan(for: items, isInFinder: isInFinder) {
        case .navigate(let path):
            Task { await viewModel.navigateTo(path: path) }
        case .open(let routes):
            guard let opener, !routes.isEmpty else { return }
            Task {
                let failures = await opener.open(routes)
                if let first = failures.first {
                    actionError = ActionError(title: openFailureTitle(failures), message: NimbusError.classify(first.error).message)
                }
            }
        }
    }

    /// Names the file that couldn't be opened, or how many files couldn't.
    private func openFailureTitle(_ failures: [BrowserOpener.Failure]) -> String {
        if failures.count == 1, let failure = failures.first {
            return String(
                localized: "Couldn't Open “\(failure.file.name)”",
                comment: "Title of the alert when a file from the cloud couldn't be opened in an app on this Mac. The text is the file's name."
            )
        }
        return String(
            localized: "Couldn't Open \(failures.count) Files",
            comment: "Title of the alert when several files from the cloud couldn't be opened in an app on this Mac. The number is how many, always 2 or more."
        )
    }

    private func makeOpener() -> BrowserOpener {
        let remote = remoteName
        let bridge = fileProviderBridge
        let copies = OpenCopyStore.standard
        let client = RcloneClientAdapter(client: daemon.client)
        return BrowserOpener(seams: .init(
            hasApp: BrowserOpener.hasApp(for:),
            // A file the browser just wrote may not be in Finder's replica yet.
            finderURL: { path in
                guard let url = await bridge.urlForItem(remote: remote, path: path),
                      FileManager.default.fileExists(atPath: url.path) else { return nil }
                return url
            },
            makeCopy: { try await copies.makeCopy(of: $0, remote: remote, client: client) },
            removeCopy: { copies.remove($0) },
            // Nimbus can run for weeks, so copies a day old go now, not only at launch.
            sweepCopies: { Task.detached(priority: .utility) { copies.sweep() } },
            open: { _ = try await NSWorkspace.shared.open($0, configuration: NSWorkspace.OpenConfiguration()) },
            preview: { previewFiles($0) }
        ))
    }

    /// A pill at the bottom of the browser for work that doesn't block it.
    private func busyCapsule<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .font(DesignSystem.Typography.callout)
            .padding(.horizontal, DesignSystem.Spacing.m)
            .padding(.vertical, DesignSystem.Spacing.s)
            .background(.regularMaterial, in: Capsule())
            .padding(DesignSystem.Spacing.l)
            .transition(.opacity)
    }

    private func previewFiles(_ items: [FileItem]) {
        Task {
            let provider = QuickLookHost.provider(
                forRemote: remoteName,
                bridge: fileProviderBridge,
                client: RcloneClientAdapter(client: daemon.client)
            )
            await quickLookHost.show(items: items, provider: provider, remote: remoteName)
        }
    }

    private func handleAction(_ file: FileItem, _ action: FileAction, viewModel: BrowserViewModel) {
        if viewModel.protectsTopLevel, action == .rename || action == .delete || action == .duplicate { return }
        switch action {
        case .open:
            handleOpen(file, viewModel: viewModel)
        case .openInService:
            if let target = viewModel.serviceDocuments.document(for: file)?.target { NSWorkspace.shared.open(target.url) }
        case .exportAs:
            exportAs(file, viewModel: viewModel)
        case .rename:
            viewModel.beginRename(file)
        case .delete:
            viewModel.requestDelete(file)
        case .bookmark:
            let label = file.name.isEmpty ? file.path : file.name
            bookmarkStore.addBookmark(remoteName: remoteName, path: file.path, label: label)
        case .download:
            // Will use NSFileProviderManager when wired up
            break
        case .downloadToMac:
            // Downloading a file that's part of the selection downloads all of it.
            downloadToMac(actionItems(for: file, viewModel: viewModel))
        case .evict:
            // Will use NSFileProviderManager when wired up
            break
        case .share:
            // Sharing a file that's part of the selection shares all of it.
            let items = actionItems(for: file, viewModel: viewModel)
            let client = RcloneClientAdapter(client: daemon.client)
            Task { await ShareHost.shared.share(items, remote: remoteName, client: client) }
        case .revealInFinder:
            let path = FinderIntegration.finderPath(
                of: file, document: viewModel.serviceDocuments.document(for: file), remote: remoteName)
            Task { await FinderIntegration.revealItem(remote: remoteName, path: path, bridge: fileProviderBridge) }
        case .copyPath:
            let path = FinderIntegration.finderPath(
                of: file, document: viewModel.serviceDocuments.document(for: file), remote: remoteName)
            Task { await FinderIntegration.copyFinderPath(remote: remoteName, path: path, bridge: fileProviderBridge) }
        case .copyNimbusLink:
            FinderIntegration.copyNimbusLink(remote: remoteName, path: file.path)
        case .copyRclonePath:
            FinderIntegration.copyRclonePath(remote: remoteName, path: file.path)
        case .copy:
            copyToClipboard(actionItems(for: file, viewModel: viewModel))
        case .duplicate:
            duplicate(actionItems(for: file, viewModel: viewModel), viewModel: viewModel)
        }
    }

    /// The listed items that are selected; stale selected IDs don't count.
    private func liveSelection(_ viewModel: BrowserViewModel) -> [FileItem] {
        guard !viewModel.selection.ids.isEmpty else { return [] }
        return viewModel.files.filter { viewModel.selection.ids.contains($0.id) }
    }

    private func fileMenuState(_ viewModel: BrowserViewModel) -> BrowserFileMenuState {
        let selected = liveSelection(viewModel)
        let document = selected.count == 1 ? viewModel.serviceDocuments.document(for: selected[0]) : nil
        return BrowserFileMenuState(
            selectionCount: selected.count,
            selectedFileCount: selected.count { !$0.isDir },
            allowsModifying: !viewModel.protectsTopLevel,
            isInFinder: isInFinder,
            hasInfo: inspectorVisible != nil,
            isShowingInfo: inspectorVisible?.wrappedValue ?? false,
            isBlocked: viewModel.renamingFile != nil || viewModel.showNewFolderDialog
                || viewModel.pendingDelete != nil || viewModel.error != nil
                || actionError != nil || pendingDownload != nil
                || pendingCopy != nil || pendingPaste != nil || pendingSend != nil
                || isExporting,
            serviceOpenKind: document?.target.kind,
            exportsSelection: document?.offersExport == true
        )
    }

    private func selectedFiles(_ viewModel: BrowserViewModel) -> [FileItem] {
        viewModel.sortedFiles.filter { viewModel.selection.ids.contains($0.id) }
    }

    /// Download…: asks for a folder on this Mac (Downloads first), then
    /// downloads there. When some names are already in that folder, asks
    /// what to do with them first, so nothing on the Mac is replaced unasked.
    private func downloadToMac(_ files: [FileItem]) {
        guard !files.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.prompt = String(localized: "Save Here")
        panel.message = Self.panelMessage(for: files)
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let refs = files.map {
            NimbusFileRef(remoteName: remoteName, path: $0.path, size: $0.size, isDir: $0.isDir)
        }
        let existing = MacDownloader.existingNames(of: refs, in: folder)
        if existing.isEmpty {
            // Nothing to keep apart; Keep Both is the safe choice if a name
            // turns up in the meantime.
            startDownload(refs, to: folder, policy: .rename)
        } else {
            pendingDownload = PendingDownload(refs: refs, folder: folder, existing: existing)
        }
    }

    private func startDownload(_ refs: [NimbusFileRef], to folder: URL, policy: ConflictPolicy) {
        pendingDownload = nil
        let downloader = MacDownloader(transferStore: transferStore, rclone: RcloneClientAdapter(client: daemon.client))
        Task {
            do {
                try await downloader.download(refs, to: folder, policy: policy)
            } catch {
                actionError = ActionError(title: String(localized: "Couldn't Download"), message: NimbusError.classify(error).message)
            }
        }
    }

    /// Export As…: checks the document, asks where to save it and in which
    /// format, then starts the export as a transfer.
    private func exportAs(_ file: FileItem, viewModel: BrowserViewModel) {
        guard !isExporting, let document = viewModel.serviceDocuments.document(for: file) else { return }
        isExporting = true
        isPreparingExport = true
        let exporter = GoogleExporter(
            transferStore: transferStore,
            rclone: RcloneClientAdapter(client: daemon.client),
            router: viewModel.serviceDocuments.router)
        let window = NSApp.keyWindow
        Task {
            defer {
                isExporting = false
                isPreparingExport = false
            }
            do {
                let prepared = try await exporter.prepare(file: file, document: document)
                isPreparingExport = false
                guard let (format, url) = await ExportSavePanel.run(prepared: prepared, window: window) else { return }
                try await exporter.export(prepared, as: format, to: url)
            } catch {
                actionError = ActionError(title: Self.exportFailureTitle, message: NimbusError.classify(error).message)
            }
        }
    }

    private static let exportFailureTitle = String(localized: "Couldn't Export", comment: "Title of the alert shown when Export As… fails to save a Google document as a file.")

    static func panelMessage(for files: [FileItem]) -> String {
        if files.count == 1, let file = files.first {
            return String(localized: "Choose a folder on this Mac for “\(file.name)”.",
                          comment: "Message of the panel that asks where to download a file or folder. The text is its name.")
        }
        return String(localized: "Choose a folder on this Mac for \(files.count) items.",
                      comment: "Message of the panel that asks where to download the selected files and folders. The number is how many, always 2 or more.")
    }

    private static func existingTitle(_ pending: PendingDownload) -> String {
        existingTitle(names: pending.existing, folder: pending.folder.lastPathComponent)
    }

    static func existingTitle(names: [String], folder: String) -> String {
        if names.count == 1, let name = names.first {
            return String(localized: "“\(name)” already exists in “\(folder)”.",
                          comment: "Title of the question before a download to this Mac. First: the name of the file or folder. Second: the name of the folder on this Mac.")
        }
        return String(localized: "\(names.count) items already exist in “\(folder)”.",
                      comment: "Title of the question before a download to this Mac. First: how many items, always 2 or more. Second: the name of the folder on this Mac.")
    }

    private var isInFinder: Bool {
        FinderIntegration.isShown(remote: remoteName, settings: settings)
    }

    // MARK: - Copy, Paste and Duplicate

    /// The selection when `file` is part of it or no file is named, else just `file`.
    private func actionItems(for file: FileItem?, viewModel: BrowserViewModel) -> [FileItem] {
        let selected = selectedFiles(viewModel)
        guard let file else { return selected }
        return selected.contains { $0.id == file.id } ? selected : [file]
    }

    private func editCommands(viewModel: BrowserViewModel) -> BrowserEditCommands {
        BrowserEditCommands(
            copy: viewModel.selection.ids.isEmpty ? nil : {
                copyToClipboard(actionItems(for: nil, viewModel: viewModel))
            },
            paste: viewModel.protectsTopLevel ? nil : { paste(viewModel: viewModel) }
        )
    }

    /// Paste for the SwiftUI views, which can't ask the pasteboard when the
    /// menu opens: enabled while Nimbus items were on it at the last update.
    private func pasteCommand(viewModel: BrowserViewModel) -> (() -> Void)? {
        _ = clipboardVersion
        return BrowserClipboard.hasItems() ? editCommands(viewModel: viewModel).paste : nil
    }

    private func canDuplicate(viewModel: BrowserViewModel) -> Bool {
        !viewModel.protectsTopLevel && !viewModel.selection.ids.isEmpty
            && viewModel.renamingFile == nil && !viewModel.showNewFolderDialog
    }

    private func copyToClipboard(_ files: [FileItem]) {
        BrowserClipboard.write(files.map(ref(for:)))
        clipboardVersion += 1
    }

    private func paste(viewModel: BrowserViewModel) {
        let refs = BrowserClipboard.read()
        guard !refs.isEmpty, !viewModel.protectsTopLevel else { return }
        let folder = DropIntent.DropTarget(remote: remoteName, path: viewModel.path)
        let plan = BrowserPaste.plan(refs, into: folder, existingNames: viewModel.files.map(\.name))
        start(plan, errorTitle: Self.pasteErrorTitle)
    }

    private func duplicate(_ files: [FileItem], viewModel: BrowserViewModel) {
        guard !files.isEmpty, !viewModel.protectsTopLevel else { return }
        let folder = DropIntent.DropTarget(remote: remoteName, path: viewModel.path)
        let plan = BrowserPaste.plan(files.map(ref(for:)), into: folder, existingNames: viewModel.files.map(\.name))
        start(plan, errorTitle: String(localized: "Couldn't Duplicate", comment: "Title of an alert: making copies of files next to the originals failed."))
    }

    /// Starts the copies at once when nothing at the destination has their
    /// names. Otherwise asks first, with the app's choice for existing files
    /// selected, the same question a drop onto another cloud asks.
    private func start(_ plan: BrowserPaste.Plan, errorTitle: String) {
        if !plan.intoItself.isEmpty {
            actionError = ActionError(
                title: errorTitle,
                message: String(localized: "A folder can't be copied into itself.", comment: "Message of an alert after pasting a folder into itself or into a folder inside it.")
            )
            return
        }
        guard let first = plan.copies.first else { return }
        if plan.existingNames.isEmpty {
            // Keep Both: should a file of that name appear meanwhile, it is
            // renamed rather than replaced.
            runCopies(plan.copies, policy: .rename, errorTitle: errorTitle)
            return
        }
        pasteCopies = plan.copies
        pendingPaste = CopyRequest(
            sourceRemote: first.source.remoteName,
            target: first.folder,
            items: plan.copies.map {
                DropIntent.Item(name: $0.name, path: $0.source.path, size: $0.source.size, isDir: $0.source.isDir)
            },
            conflictPolicy: settings.defaultConflictPolicy
        )
    }

    private func runCopies(_ copies: [BrowserPaste.Copy], policy: ConflictPolicy, errorTitle: String) {
        let rclone = RcloneClientAdapter(client: daemon.client)
        Task {
            do {
                try await BrowserPaste.run(copies, policy: policy, rclone: rclone, transfers: transferStore)
            } catch {
                actionError = ActionError(title: errorTitle, message: NimbusError.classify(error).message)
            }
        }
    }

    private func ref(for file: FileItem) -> NimbusFileRef {
        NimbusFileRef(remoteName: remoteName, path: file.path, size: file.size, isDir: file.isDir)
    }

    private static var pasteErrorTitle: String {
        String(localized: "Couldn't Paste", comment: "Title of an alert: copying files into the folder with Edit > Paste failed.")
    }

    /// Shown once a listing has run long, so a slow answer doesn't look
    /// like a hang. Names the cause when it's the shared Google sign-in.
    private var slowNotice: some View {
        let shared = monitor?.remotes.first { $0.name == remoteName }.map(SharedGoogleClientID.isUsed(by:)) ?? false
        return Label(Self.slowText(usesSharedGoogleID: shared), systemImage: "hourglass")
            .font(DesignSystem.Typography.callout)
            .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
            .multilineTextAlignment(.center)
            .padding(DesignSystem.Spacing.l)
            .transition(.opacity)
    }

    static func slowText(usesSharedGoogleID: Bool) -> String {
        usesSharedGoogleID
            ? String(localized: "Still loading. Google is limiting the shared sign-in this cloud uses; Home has a fix.")
            : String(localized: "Still loading…")
    }

    private var skeletonRows: some View {
        VStack(spacing: 0) {
            ForEach(0..<8, id: \.self) { _ in
                HStack(spacing: DesignSystem.Spacing.s) {
                    RoundedRectangle(cornerRadius: DesignSystem.Radius.xs)
                        .fill(DesignSystem.Color.semantic.surfaceSubtle)
                        .frame(width: 16, height: 16)
                    RoundedRectangle(cornerRadius: DesignSystem.Radius.xs)
                        .fill(DesignSystem.Color.semantic.surfaceSubtle)
                        .frame(height: 12)
                    Spacer()
                    RoundedRectangle(cornerRadius: DesignSystem.Radius.xs)
                        .fill(DesignSystem.Color.semantic.surfaceSubtle)
                        .frame(width: 60, height: 10)
                }
                .padding(.horizontal, DesignSystem.Spacing.m)
                .padding(.vertical, DesignSystem.Spacing.xs)
                .redacted(reason: .placeholder)
            }
            Spacer()
        }
        .shimmering()
        .accessibilityLabel("Loading folder contents")
    }

    @ViewBuilder
    private func errorState(for error: BrowserError, viewModel: BrowserViewModel) -> some View {
        switch error.kind {
        case .authFailed:
            EmptyState(
                icon: "key.slash",
                title: "Sign In Required",
                messageVerbatim: "\(remoteName): \(error.message)",
                action: .init(label: "Try Again", perform: {
                    // Re-probe the remote (refreshes token state via rclone)
                    // and reload. If credentials are truly dead, the error
                    // state returns with rclone's message.
                    Task {
                        await statusService.probe(remoteName)
                        await viewModel.loadFiles()
                    }
                })
            )
        case .network:
            EmptyState(
                icon: "wifi.slash",
                title: "Can't Reach Cloud",
                messageVerbatim: error.message,
                action: .init(label: "Retry", perform: {
                    Task { await viewModel.loadFiles() }
                })
            )
        case .other:
            EmptyState(
                icon: "exclamationmark.triangle",
                title: "Couldn't Load Folder",
                messageVerbatim: error.message,
                action: .init(label: "Retry", perform: {
                    Task { await viewModel.loadFiles() }
                })
            )
        }
    }
}
