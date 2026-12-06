import SwiftUI
import RcloneKit

/// Guided sheet for creating and editing an rclone `combine` remote (#204).
/// Logic lives in `CombineCloudsSetup` and `CombineCloudsFinderSteps`.
struct CombineCloudsSheet: View {
    static let sheetWidth: CGFloat = 600
    static let minSheetHeight: CGFloat = 320
    static let maxSheetHeight: CGFloat = 820
    /// Header + dividers + ScrollView vertical padding (`2 * Spacing.xl`) + action bar.
    private static let chromeHeight: CGFloat = 172

    let client: RcloneClient
    let onEditRaw: (() -> Void)?
    let onCompleted: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings
    @Environment(FileProviderBridge.self) private var fileProviderBridge
    @Environment(MountConfigStore.self) private var mountConfigs
    @Environment(CloudMonitor.self) private var monitor

    @State private var setup: CombineCloudsSetup
    @State private var finderOutcome = CombineCloudsFinderSteps.Outcome()
    @State private var retryingFinder = false
    @State private var pendingDiscards: [CombineCloudsSetup.PendingDiscard] = []
    @State private var lettingGo: LettingGoRequest?
    /// From the tap on Save: macOS is asked about clouds before the setup
    /// itself is busy.
    @State private var isSubmitting = false
    /// Clouds the user agreed to let go of, for this save and its retries.
    @State private var letGo: Set<String> = []
    @State private var keepEdits: KeepEditsRequest?
    /// Clouds the user chose to remove from Finder and keep their edits.
    @State private var keptEdits: Set<String> = []
    @State private var bodyContentHeight: CGFloat?

    /// Create mode.
    init(
        client: RcloneClient,
        remotes: [Remote],
        settings: AppSettings,
        onCompleted: @escaping () -> Void = {}
    ) {
        self.client = client
        self.onEditRaw = nil
        self.onCompleted = onCompleted
        _setup = State(initialValue: CombineCloudsSetup(
            client: client,
            remotes: remotes,
            combineInitiallyInFinder: settings.addNewRemotesToFinder,
            isInFinder: { FinderIntegration.isShown(remote: $0, settings: settings) }
        ))
    }

    /// Edit mode.
    init(
        client: RcloneClient,
        editing remoteName: String,
        members: [CombineClouds.Member],
        remotes: [Remote],
        settings: AppSettings,
        onEditRaw: (() -> Void)? = nil
    ) {
        self.client = client
        self.onEditRaw = onEditRaw
        self.onCompleted = {}
        _setup = State(initialValue: CombineCloudsSetup(
            client: client,
            editing: remoteName,
            members: members,
            remotes: remotes,
            combineInitiallyInFinder: FinderIntegration.isShown(remote: remoteName, settings: settings),
            isInFinder: { FinderIntegration.isShown(remote: $0, settings: settings) }
        ))
    }

    /// Test and snapshot initializer with a pre-built setup.
    init(
        client: RcloneClient,
        setup: CombineCloudsSetup,
        onEditRaw: (() -> Void)? = nil,
        onCompleted: @escaping () -> Void = {}
    ) {
        self.client = client
        self.onEditRaw = onEditRaw
        self.onCompleted = onCompleted
        _setup = State(initialValue: setup)
    }

    var body: some View {
        SheetChrome(
            title: setup.mode.isEdit
                ? LocalizedStringResource("Edit combine title", defaultValue: "Edit \(setup.name)", comment: "Title of the sheet that edits a combine. The text is the combine's name. Edit is a verb.")
                : LocalizedStringResource("Combine Clouds", comment: "Title of the sheet that shows several clouds as folders of one place. Combine is a verb."),
            subtitle: nil
        ) {
            content(setup)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { height in
                    if height > 0 {
                        bodyContentHeight = height
                    }
                }
        } actions: {
            actions(setup)
        }
        .frame(
            minWidth: Self.sheetWidth,
            idealWidth: Self.sheetWidth,
            maxWidth: Self.sheetWidth,
            minHeight: Self.minSheetHeight,
            idealHeight: sheetHeight(for: setup),
            maxHeight: Self.maxSheetHeight
        )
        .lettingGoAlert($lettingGo)
        .keepEditsAlert($keepEdits)
        .alert(
            Text("Discard Failed Uploads?", comment: "Alert title when saving a combine: changes on this Mac that couldn't be uploaded to a cloud would be lost. Discard is a verb."),
            isPresented: Binding(
                get: { !pendingDiscards.isEmpty },
                set: { if !$0 { pendingDiscards = [] } }
            )
        ) {
            Button(String(localized: "Discard & Save", comment: "Button in the alert Discard Failed Uploads?: throws away the changes that were not uploaded and saves the combine."), role: .destructive) {
                pendingDiscards = []
                submitOnce { await askThenSubmit(setup, confirmedDiscard: true) }
            }
            Button("Cancel", role: .cancel) {
                pendingDiscards = []
            }
        } message: {
            Text(verbatim: Self.discardMessage(for: pendingDiscards))
        }
    }

    private func sheetHeight(for model: CombineCloudsSetup) -> CGFloat {
        let measured = bodyContentHeight ?? estimatedBodyHeight(for: model)
        return Self.fittedHeight(forContentHeight: measured)
    }

    static func fittedHeight(forContentHeight contentHeight: CGFloat) -> CGFloat {
        min(maxSheetHeight, max(minSheetHeight, ceil(contentHeight) + chromeHeight))
    }

    private func estimatedBodyHeight(for model: CombineCloudsSetup) -> CGFloat {
        let rowEstimate: CGFloat = 110
        let finderSwitchCount = 1 + model.finderSwitches.count
        let finderEstimate: CGFloat = CGFloat(finderSwitchCount) * 44 + 48
        return 190 + CGFloat(max(model.rows.count, 1)) * rowEstimate + finderEstimate
    }

    // MARK: - Body

    @ViewBuilder
    private func content(_ model: CombineCloudsSetup) -> some View {
        if finderOutcome.hasFailures {
            FinderIntegrationWarning(failures: finderOutcome.allFailures) {
                Task { await retryFinder() }
            }
            .disabled(retryingFinder)
        } else if case .failed(let message) = model.phase {
            EmptyState(
                icon: "exclamationmark.triangle",
                title: model.mode.isEdit
                    ? LocalizedStringResource("Couldn't Save Changes", comment: "Title when changes to a combine couldn't be saved. The reason is below.")
                    : LocalizedStringResource("Couldn't Combine Clouds", comment: "Title when a combine couldn't be created. The reason is below."),
                messageVerbatim: message,
                action: .init(label: "Try Again", perform: { model.editAgain() })
            )
        } else {
            form(model)
        }
    }

    private func form(_ model: CombineCloudsSetup) -> some View {
        @Bindable var bindable = model
        return VStack(alignment: .leading, spacing: DesignSystem.Spacing.l) {
            Text("Shows several clouds as folders of one place, in Nimbus and in Finder.", comment: "Explains Combine Clouds at the top of its sheet. The subject is the combine, the new cloud made of the others.")
                .font(DesignSystem.Typography.body)
                .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            FormSection(title: "Clouds", footer: nil) {
                VStack(alignment: .leading, spacing: DesignSystem.Spacing.m) {
                    ForEach(model.rows) { row in
                        memberRow(row, in: model)
                        if row.id != model.rows.last?.id {
                            Divider()
                        }
                    }

                    HStack {
                        Button {
                            model.addRow()
                        } label: {
                            Label(String(localized: "Add cloud to combine", defaultValue: "Add Cloud", comment: "Button under the list of clouds in a combine: adds a row to pick one more of the person's clouds. It doesn't set up a new cloud."), systemImage: "plus")
                        }
                        .controlSize(.small)
                        Spacer()
                    }

                    if model.mode.isEdit {
                        Text("Renaming or removing a folder removes its downloaded files, and changes not yet uploaded, from this Mac.", comment: "Note under the list of clouds while editing a combine. A folder is how the combine shows one cloud. Changes not yet uploaded are lost; nothing in the cloud is deleted.")
                            .font(DesignSystem.Typography.caption)
                            .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            FormSection(title: "Name", footer: nil) {
                if model.mode.isEdit {
                    Text(verbatim: model.name)
                        .font(DesignSystem.Typography.body)
                        .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                } else {
                    TextField("Name", text: $bindable.name, prompt: Text("Shown in the sidebar and Finder"))
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Name")
                    problemText(model.nameProblem)
                }
            }

            FormSection(title: "Show in Finder", footer: nil) {
                VStack(alignment: .leading, spacing: 0) {
                    combineFinderSwitchRow(model)
                    if !model.finderSwitches.isEmpty {
                        Divider()
                            .padding(.vertical, DesignSystem.Spacing.s)
                        Text("Also shown separately", comment: "Heading in the Show in Finder section, above one switch for each cloud in the combine: the cloud also has its own place in Finder, beside the combine.")
                            .font(DesignSystem.Typography.caption)
                            .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                            .padding(.bottom, DesignSystem.Spacing.xs)
                        ForEach(model.finderSwitches) { item in
                            if item.id != model.finderSwitches.first?.id {
                                Divider()
                                    .padding(.vertical, DesignSystem.Spacing.xs)
                                    .padding(.leading, DesignSystem.Spacing.s)
                            }
                            finderSwitchRow(item, in: model)
                                .padding(.leading, DesignSystem.Spacing.s)
                        }
                    }
                }
            }

            if model.mode.isEdit, let onEditRaw {
                Button(String(localized: "Edit Raw Settings…", comment: "Link that opens a combine in the plain form of rclone options in place of this sheet. Raw means as rclone stores them.")) {
                    dismiss()
                    onEditRaw()
                }
                .buttonStyle(.link)
            }
        }
        .disabled(model.isBusy || isSubmitting)
    }

    @ViewBuilder
    private func memberRow(_ row: CombineCloudsSetup.Row, in model: CombineCloudsSetup) -> some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.s) {
            if let missing = row.missingCloud {
                HStack(spacing: DesignSystem.Spacing.s) {
                    Label {
                        Text("Missing cloud: \(missing) (shown as \"\(row.folderName)\")", comment: "A row in a combine whose cloud no longer exists in Nimbus. First: the cloud's name. Second: the folder name the combine shows it as.")
                            .font(DesignSystem.Typography.body)
                            .foregroundStyle(DesignSystem.Color.semantic.textPrimary)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(DesignSystem.Color.semantic.statusWarning)
                    }
                    Spacer()
                    removeButton(for: row, in: model)
                }
                problemText(model.rowProblem(for: row))
            } else {
                HStack(alignment: .top, spacing: DesignSystem.Spacing.s) {
                    VStack(alignment: .leading, spacing: DesignSystem.Spacing.s) {
                        LocationPicker(
                            label: "Cloud",
                            remoteNames: model.allowedRemoteNames,
                            client: client,
                            endpoint: Binding(
                                get: { model.rows.first(where: { $0.id == row.id })?.endpoint },
                                set: { model.setEndpoint($0, for: row.id) }
                            ),
                            layout: .stacked,
                            allowsThisMac: false
                        )
                        HStack(spacing: DesignSystem.Spacing.s) {
                            Text("Folder name")
                                .font(DesignSystem.Typography.caption)
                                .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                            TextField(
                                "Folder name",
                                text: Binding(
                                    get: { model.rows.first(where: { $0.id == row.id })?.folderName ?? "" },
                                    set: { model.setFolderName($0, for: row.id) }
                                ),
                                prompt: Text("Folder name")
                            )
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                            .accessibilityLabel("Folder name")
                        }
                    }
                    removeButton(for: row, in: model)
                        .padding(.top, 4)
                }
                problemText(model.rowProblem(for: row))
            }
        }
    }

    private func combineFinderSwitchRow(_ model: CombineCloudsSetup) -> some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
            HStack(spacing: DesignSystem.Spacing.s) {
                LogoTile(provider: "combine", size: .small)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: model.combineDisplayName)
                        .font(DesignSystem.Typography.body)
                        .fontWeight(.semibold)
                        .foregroundStyle(DesignSystem.Color.semantic.textPrimary)
                    Text("This combine", comment: "Under the combine's own name, beside the switch that shows it in Finder. A combine is several clouds shown as folders of one place; a noun.")
                        .font(DesignSystem.Typography.caption)
                        .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { model.combineInFinder },
                    set: { model.setCombineInFinder($0) }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .accessibilityLabel(model.combineDisplayName)
            }
            if model.isCombineBeingHidden {
                Text("Its downloaded files, and changes not yet uploaded, are removed from this Mac. Nothing changes in the cloud.", comment: "Warning when the switch that shows a combine in Finder is turned off. Its is the combine. Changes not yet uploaded are lost.")
                    .font(DesignSystem.Typography.caption)
                    .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, DesignSystem.Spacing.xs)
    }

    private func finderSwitchRow(_ item: CombineCloudsSetup.FinderSwitch, in model: CombineCloudsSetup) -> some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
            HStack(spacing: DesignSystem.Spacing.s) {
                if let iconType = model.iconTypes[item.cloud] {
                    LogoTile(provider: iconType, size: .small)
                        .accessibilityHidden(true)
                }
                Text(verbatim: item.cloud)
                    .font(DesignSystem.Typography.body)
                    .foregroundStyle(DesignSystem.Color.semantic.textPrimary)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { item.isOn },
                    set: { model.setFinderShown($0, for: item.cloud) }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(item.isOn && !item.canTurnOff)
                .accessibilityLabel(item.cloud)
            }
            if let reason = item.turnOffRefusalReason {
                Text(verbatim: reason)
                    .font(DesignSystem.Typography.caption)
                    .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if item.isBeingHidden {
                Text("\(item.cloud) then appears only inside \(model.combineDisplayName). Its downloaded files, and changes not yet uploaded, are removed from this Mac; set Keep Downloaded again in the combine. Nothing changes in the cloud.", comment: "Warning when the switch that shows a cloud in Finder is turned off. First: the cloud's name. Second: the combine's name. Its is the first cloud. Changes not yet uploaded are lost. Keep Downloaded is an action's name in Finder.")
                    .font(DesignSystem.Typography.caption)
                    .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if item.isSubfolderOnly {
                    Text("The rest of \(item.cloud) leaves Finder too.", comment: "Warning when the switch that shows a cloud in Finder is turned off and only a folder of it is in the combine. The text is the cloud's name. Its files stay in the cloud.")
                        .font(DesignSystem.Typography.caption)
                        .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, DesignSystem.Spacing.xs)
    }

    private func removeButton(for row: CombineCloudsSetup.Row, in model: CombineCloudsSetup) -> some View {
        Button {
            model.removeRow(id: row.id)
        } label: {
            Image(systemName: "minus.circle")
                .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
        }
        .buttonStyle(.plain)
        .help(Text("Remove cloud", comment: "Tooltip and VoiceOver label of the button that takes a cloud out of the list of a combine. Nothing in the cloud is deleted."))
        .accessibilityLabel(Text("Remove cloud", comment: "Tooltip and VoiceOver label of the button that takes a cloud out of the list of a combine. Nothing in the cloud is deleted."))
    }

    @ViewBuilder
    private func problemText(_ problem: String?) -> some View {
        if let problem {
            Text(verbatim: problem)
                .font(DesignSystem.Typography.caption)
                .foregroundStyle(DesignSystem.Color.semantic.statusError)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Actions

    @ViewBuilder
    private func actions(_ model: CombineCloudsSetup) -> some View {
        if finderOutcome.hasFailures {
            if retryingFinder {
                ProgressView().controlSize(.small)
                Text("Updating Finder…", comment: "Progress while Nimbus adds a combine and its clouds to Finder or removes them from it.")
                    .font(DesignSystem.Typography.caption)
                    .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
            }
            Button("Close") { dismiss() }
                .buttonStyle(.glassCapsule)
                .keyboardShortcut(.cancelAction)
                .disabled(retryingFinder)
        } else {
            if model.isBusy {
                ProgressView().controlSize(.small)
                Text(verbatim: busyLabel(for: model))
                    .font(DesignSystem.Typography.caption)
                    .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
            }
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(model.isBusy || isSubmitting)
            if !isFailed(model) {
                Button(model.mode.isEdit ? "Save" : "Create") {
                    handleSubmitTap(model)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.primaryPill(.small))
                .disabled(!model.canSubmit || isSubmitting)
            }
        }
    }

    private func busyLabel(for model: CombineCloudsSetup) -> String {
        switch model.phase {
        case .checking:
            String(localized: "Checking folders…", comment: "Progress while Nimbus checks that the folders of a combine exist in their clouds.")
        case .writing:
            model.mode.isEdit ? String(localized: "Saving…") : String(localized: "Creating…")
        case .finishing:
            String(localized: "Updating Finder…", comment: "Progress while Nimbus adds a combine and its clouds to Finder or removes them from it.")
        default:
            ""
        }
    }

    private func isFailed(_ model: CombineCloudsSetup) -> Bool {
        if case .failed = model.phase { return true }
        return false
    }

    static func discardMessage(for discards: [CombineCloudsSetup.PendingDiscard]) -> String {
        let lines = discards.map { item -> String in
            let more = item.files.count - 5
            let listed = more > 0 ? NameList.cutShort(item.files.prefix(5)) : NameList.complete(item.files)
            return more > 0
                ? String(localized: "\(item.folder): \(listed) (+\(more) more)",
                         comment: "A line in the alert Discard Failed Uploads? First: a folder's name. Second: its first five files, separated by commas. Third: how many more files there are.")
                : String(localized: "Folder and its files", defaultValue: "\(item.folder): \(listed)",
                         comment: "A line in the alert Discard Failed Uploads? First: a folder's name. Second: its files, separated by commas.")
        }
        return String(localized: """
            These folders have changes that haven't finished uploading and will be discarded when you save:

            \(lines.joined(separator: "\n"))
            """, comment: "Text of the alert Discard Failed Uploads? The text is one line for each folder: its name, then its files. The changes are lost for good; discarded means thrown away.")
    }

    // MARK: - Submit & Finder steps

    private func handleSubmitTap(_ model: CombineCloudsSetup) {
        let discards = model.foldersNeedingDiscardConfirmation
        if !discards.isEmpty {
            pendingDiscards = discards
            return
        }
        submitOnce { await askThenSubmit(model, confirmedDiscard: false) }
    }

    private func submitOnce(_ submit: @escaping @MainActor () async -> Void) {
        guard !isSubmitting else { return }
        isSubmitting = true
        Task {
            await submit()
            isSubmitting = false
        }
    }

    /// Asks before anything is written; cancelled, the sheet stays as it is.
    private func askThenSubmit(_ model: CombineCloudsSetup, confirmedDiscard: Bool) async {
        letGo = []
        keptEdits = []
        var waiting: [WaitingCloud] = []
        var shown: [String] = []
        for name in CombineCloudsFinderSteps.hides(
            combineName: model.trimmedName, combineAction: model.combineFinderAction,
            cloudsToHide: model.cloudsToHideInFinder
        ) {
            if let cloud = await fileProviderBridge.waitingCloud(name) { waiting.append(cloud) } else { shown.append(name) }
        }
        // Changes that weren't uploaded would be thrown away with the
        // location: asked before anything is written (#284). Waiting leaves
        // the sheet as it is.
        let edits = await FinderIntegration.cloudsWithWaitingEdits(shown, bridge: fileProviderBridge)
        guard edits.isEmpty else {
            keepEdits = KeepEditsRequest(clouds: edits) {
                keptEdits = Set(edits)
                Task { await askLettingGoThenSubmit(model, waiting: waiting, confirmedDiscard: confirmedDiscard) }
            }
            return
        }
        await askLettingGoThenSubmit(model, waiting: waiting, confirmedDiscard: confirmedDiscard)
    }

    private func askLettingGoThenSubmit(_ model: CombineCloudsSetup, waiting: [WaitingCloud],
                                        confirmedDiscard: Bool) async {
        guard !waiting.isEmpty else {
            await runSubmit(model, confirmedDiscard: confirmedDiscard)
            return
        }
        lettingGo = LettingGoRequest(clouds: waiting) {
            letGo = Set(waiting.map(\.name))
            submitOnce { await runSubmit(model, confirmedDiscard: confirmedDiscard) }
        }
    }

    private func makeFinderSteps() -> CombineCloudsFinderSteps {
        let monitor = self.monitor
        let settings = self.settings
        let bridge = self.fileProviderBridge
        let mountConfigs = self.mountConfigs
        let letGo = self.letGo
        let keptEdits = self.keptEdits
        // Intent first, as in `FinderIntegration.show`: clear any disabled entry
        // (reloadAfterWrite's reconcile writes one when "Show new clouds in Finder"
        // is off) before adding, so a reconcile during the add doesn't remove the
        // new location; put it back only if the add fails.
        let addCombine: @MainActor (String) async -> [RemoteIntegrationFailure] = { name in
            let wasDisabled = settings.disabledFileProviderDomains.remove(name) != nil
            let failures = await NewRemoteIntegration(domainAdder: bridge)
                .integrate(names: [name], addToFinder: true)
            if failures.isEmpty {
                FinderIntegration.ensureConfig(remote: name, store: mountConfigs, settings: settings)
                await bridge.refreshDomains()
            } else if wasDisabled {
                settings.disabledFileProviderDomains.insert(name)
            }
            return failures
        }
        return CombineCloudsFinderSteps(
            markHidden: { name in
                settings.disabledFileProviderDomains.insert(name).inserted
            },
            unmarkHidden: { name in
                settings.disabledFileProviderDomains.remove(name)
            },
            reloadAfterWrite: {
                await monitor.reloadAfterWrite()
            },
            integrateNewCombine: { name, addToFinder in
                guard addToFinder else {
                    settings.disabledFileProviderDomains.insert(name)
                    return []
                }
                return await addCombine(name)
            },
            retryAddCombine: { name in
                await addCombine(name)
            },
            showCloud: { name in
                try await FinderIntegration.show(remote: name, settings: settings, bridge: bridge)
                FinderIntegration.ensureConfig(remote: name, store: mountConfigs, settings: settings)
            },
            hideCloud: { name in
                try await FinderIntegration.hide(remote: name, settings: settings, bridge: bridge,
                                                 lettingGo: letGo.contains(name),
                                                 keepingEdits: keptEdits.contains(name))
            }
        )
    }

    private func runSubmit(_ model: CombineCloudsSetup, confirmedDiscard: Bool) async {
        let steps = makeFinderSteps()
        let combineAction = model.combineFinderAction
        let cloudsToShow = model.cloudsToShowInFinder
        let cloudsToHide = model.cloudsToHideInFinder
        let prepared = steps.prepare(combineName: model.trimmedName, combineAction: combineAction)
        await model.submit(confirmedDiscard: confirmedDiscard)
        guard case .done(let name, let wroteConfig) = model.phase else {
            steps.rollback(prepared)
            return
        }

        model.beginFinishing()
        finderOutcome = await steps.run(
            combineName: name,
            wroteConfig: wroteConfig,
            combineAction: combineAction,
            cloudsToShow: cloudsToShow,
            cloudsToHide: cloudsToHide
        )
        onCompleted()

        if !finderOutcome.hasFailures {
            dismiss()
        }
    }

    private func retryFinder() async {
        retryingFinder = true
        defer { retryingFinder = false }
        finderOutcome = await makeFinderSteps().retry(after: finderOutcome)
        if !finderOutcome.hasFailures {
            dismiss()
        }
    }
}
