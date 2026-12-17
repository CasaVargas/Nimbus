import SwiftUI
import RcloneKit
import UniformTypeIdentifiers

/// Trailing inspector for the Files tab. Reference: Finder's Get Info and
/// the Preview pane. Reads selection straight from the browser model, so it
/// needs no state of its own.
struct FileInspector: View {
    let remote: String
    let model: BrowserViewModel
    var onQuickLook: ([FileItem]) -> Void
    var onShare: ([FileItem]) -> Void
    var onCopy: (FileItem) -> Void

    @Environment(CloudMonitor.self) private var monitor
    @Environment(AppSettings.self) private var settings
    @Environment(FileProviderBridge.self) private var bridge

    static let width: CGFloat = 240

    private var selected: [FileItem] {
        model.sortedFiles.filter { model.selection.ids.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.m) {
            let items = selected
            if items.count == 1, let file = items.first {
                single(file)
            } else if items.count > 1 {
                multiple(items)
            } else {
                folderSummary
            }
            Spacer(minLength: 0)
        }
        .padding(DesignSystem.Spacing.l)
        .frame(width: Self.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(DesignSystem.Color.semantic.surfaceSubtle.opacity(0.45))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Inspector")
    }

    // MARK: - States

    @ViewBuilder
    private func single(_ file: FileItem) -> some View {
        let serviceDocument = model.serviceDocuments.document(for: file)
        preview(FileIcon.image(for: file, document: serviceDocument))
        Text(verbatim: file.displayName(serviceDocument))
            .font(DesignSystem.Typography.headline)
            .foregroundStyle(DesignSystem.Color.semantic.textPrimary)
            .lineLimit(2)
            .truncationMode(.middle)
        if !file.isDir {
            CloudStatusColumn(file: file, remote: remote, document: serviceDocument, style: .pill)
        }
        KeepOnThisMacRow(remote: remote, file: file, document: serviceDocument)
        ShareLinkRow(remote: remote, file: file)
        if VersionSupport.showsHistory(for: file, backendType: backendType) {
            FileVersionsRow(remote: remote, file: file)
        }
        keyValues([
            (String(localized: "Kind", comment: "Inspector row: what sort of file this is, such as PDF document"), Self.kind(of: file, serviceDocument: serviceDocument)),
            (String(localized: "Size"), ItemSize.formatItem(size: file.size, isDir: file.isDir)),
            (String(localized: "Modified", comment: "When a file was last changed: a way to sort, and a label before the date."),
             file.modTime.map { Self.dateFormatter.string(from: $0) } ?? "--"),
            (String(localized: "Location"), location(of: file)),
        ])
        VStack(spacing: DesignSystem.Spacing.s) {
            if !file.isDir {
                Button("Quick Look") { onQuickLook([file]) }
                    .frame(maxWidth: .infinity)
                Button(String(localized: "Share…", comment: "Menu item or button that opens macOS's share menu for files. A verb.")) { onShare([file]) }
                    .frame(maxWidth: .infinity)
            }
            Button(String(localized: "Copy to…", comment: "Button that opens Copy Between Clouds with the file's folder as the source. A verb.")) { onCopy(file) }
                .frame(maxWidth: .infinity)
            if FinderIntegration.isShown(remote: remote, settings: settings) {
                Button(FinderIntegration.showItemTitle) {
                    let path = FinderIntegration.finderPath(of: file, document: serviceDocument, remote: remote)
                    Task { await FinderIntegration.revealItem(remote: remote, path: path, bridge: bridge) }
                }
                .frame(maxWidth: .infinity)
                Button(FinderIntegration.copyPathTitle) {
                    let path = FinderIntegration.finderPath(of: file, document: serviceDocument, remote: remote)
                    Task { await FinderIntegration.copyFinderPath(remote: remote, path: path, bridge: bridge) }
                }
                .frame(maxWidth: .infinity)
            }
            Button(FinderIntegration.copyNimbusLinkTitle) { FinderIntegration.copyNimbusLink(remote: remote, path: file.path) }
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
    }

    @ViewBuilder
    private func multiple(_ items: [FileItem]) -> some View {
        preview(FileIcon.image(for: items[0], document: model.serviceDocuments.document(for: items[0])))
        Text(verbatim: Self.selectedText(count: items.count))
            .font(DesignSystem.Typography.headline)
            .foregroundStyle(DesignSystem.Color.semantic.textPrimary)
        let total = ItemSize.formatTotal(items.filter { !$0.isDir }.map(\.size))
        keyValues([
            (String(localized: "Files", comment: "Files, as a plain noun: the tab of a cloud that lists its files, the label before a count of files, and a Shortcuts parameter."), "\(items.filter { !$0.isDir }.count)"),
            (String(localized: "Folders"), "\(items.filter(\.isDir).count)"),
            (String(localized: "Total size", comment: "Inspector row: the size of everything selected"), total),
        ])
        Button("Quick Look") { onQuickLook(items.filter { !$0.isDir }) }
            .buttonStyle(.bordered)
            .frame(maxWidth: .infinity)
            .disabled(items.allSatisfy(\.isDir))
        Button(String(localized: "Share…", comment: "Menu item or button that opens macOS's share menu for files. A verb.")) { onShare(items.filter { !$0.isDir }) }
            .buttonStyle(.bordered)
            .frame(maxWidth: .infinity)
            .disabled(items.allSatisfy(\.isDir))
    }

    @ViewBuilder
    private var folderSummary: some View {
        preview(FileIcon.folder)
        Text(verbatim: currentFolderName)
            .font(DesignSystem.Typography.headline)
            .foregroundStyle(DesignSystem.Color.semantic.textPrimary)
            .lineLimit(2)
        let files = model.sortedFiles
        let total = ItemSize.formatTotal(files.filter { !$0.isDir }.map(\.size))
        keyValues([
            (String(localized: "Items", comment: "Label of a row that says how many items there are"), "\(files.count)"),
            (String(localized: "Size of files", comment: "Inspector row: the size of the files in the open folder"), total),
            (String(localized: "Location"),
             model.path.isEmpty ? remote : "\(remote) › \(model.path)"),
        ])
        Text("Select a file to see its details.")
            .font(DesignSystem.Typography.caption)
            .foregroundStyle(DesignSystem.Color.semantic.textTertiary)
    }

    // MARK: - Pieces

    private func preview(_ image: NSImage) -> some View {
        RoundedRectangle(cornerRadius: DesignSystem.Radius.card, style: .continuous)
            .fill(DesignSystem.Color.semantic.surfaceSubtle)
            .frame(height: 110)
            .overlay {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 64, height: 64)
            }
            .accessibilityHidden(true)
    }

    private func keyValues(_ rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
            ForEach(rows, id: \.0) { row in
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: row.0)
                        .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                    Spacer(minLength: DesignSystem.Spacing.s)
                    Text(verbatim: row.1)
                        .foregroundStyle(DesignSystem.Color.semantic.textPrimary)
                        .multilineTextAlignment(.trailing)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                .font(DesignSystem.Typography.caption)
            }
        }
    }

    /// The cloud's own backend type (not alias-resolved: see `VersionSupport`).
    private var backendType: String? {
        monitor.remotes.first { $0.name == remote }?.type
    }

    private var currentFolderName: String {
        let leaf = (model.path as NSString).lastPathComponent
        return leaf.isEmpty ? remote : leaf
    }

    private func location(of file: FileItem) -> String {
        let parent = (file.path as NSString).deletingLastPathComponent
        return parent.isEmpty ? remote : "\(remote) › \(parent)"
    }

    static func selectedText(count: Int) -> String {
        String(localized: "\(count) items selected",
               comment: "Inspector title when several files are selected. The number is how many.")
    }

    static func kind(of file: FileItem, serviceDocument: ServiceDocument?) -> String {
        if file.isDir { return String(localized: "Folder") }
        if let serviceDocument { return serviceDocument.kindLabel }
        let ext = (file.name as NSString).pathExtension
        if ext.isEmpty { return String(localized: "Document", comment: "Inspector kind of a file that has no extension") }
        return UTType(filenameExtension: ext)?.localizedDescription
            ?? String(localized: "\(ext.uppercased()) file",
                      comment: "Inspector kind of a file whose type macOS doesn't know. The text is its extension in capitals, such as DAT.")
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()
}

/// The inspector's **Keep on this Mac** switch: the in-app twin of Finder's
/// Keep Downloaded / Allow Removing Download actions. Disabled, with the
/// reason, when the cloud isn't shown in Finder (there's no local copy to
/// keep) or when a folder above is already kept.
struct KeepOnThisMacRow: View {
    let remote: String
    let file: FileItem
    /// How the file is shown when it is a service document; maps its path to
    /// Finder's `.webloc` name in a `.links` location.
    var document: ServiceDocument? = nil

    @Environment(FileProviderBridge.self) private var bridge
    @Environment(AppSettings.self) private var settings
    @State private var isPinned = false
    @State private var isKeptByFolder = false
    @State private var error: String?

    private var finderPath: String {
        FinderIntegration.finderPath(of: file, document: document, remote: remote)
    }
    private var taskKey: String { "\(remote)|\(file.path)|\(document?.linkName ?? "")" }
    private var inFinder: Bool { FinderIntegration.isShown(remote: remote, settings: settings) }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
            Toggle(isOn: Binding(get: { isPinned || isKeptByFolder }, set: { set($0) })) {
                Text("Keep on this Mac", comment: "Switch on a file or folder of a cloud: it stays downloaded to this Mac.")
                    .font(DesignSystem.Typography.callout)
                    .lineLimit(2)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(!inFinder || isKeptByFolder || PinStore.shared == nil)
            Text(verbatim: caption)
                .font(DesignSystem.Typography.caption)
                .foregroundStyle(error == nil ? DesignSystem.Color.semantic.textSecondary
                                              : DesignSystem.Color.semantic.statusError)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(DesignSystem.Spacing.s)
        .background(
            RoundedRectangle(cornerRadius: DesignSystem.Radius.card, style: .continuous)
                .fill(DesignSystem.Color.semantic.surfaceSubtle)
        )
        .task(id: taskKey) { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .nimbusPinsChanged)) { _ in reload() }
    }

    private var caption: String {
        if let error { return error }
        if !inFinder { return String(localized: "Show this cloud in Finder to keep files on this Mac.") }
        if isKeptByFolder { return String(localized: "Kept because a folder it's in is kept on this Mac.", comment: "Under the Keep on this Mac switch: why the file or folder shown is kept.") }
        if isPinned {
            return file.isDir ? String(localized: "Everything in this folder stays downloaded and up to date.")
                              : String(localized: "Stays downloaded and up to date.", comment: "Under the Keep on this Mac switch: what happens to the file shown.")
        }
        return String(localized: "Downloads when you open it. macOS can remove the download to free space.", comment: "Under the Keep on this Mac switch, when off: what happens to the file or folder shown. Downloads is a verb at the start and the download is the copy on this Mac.")
    }

    private func reload() {
        let item = FinderLocation.resolve(remote: remote, path: finderPath)
        let pins = PinStore.shared?.pins(domain: item.domain) ?? []
        isPinned = pins.contains(item.identifier)
        isKeptByFolder = PinPolicy.keptByAncestor(
            item.identifier, pins: pins, rootKey: PinPolicy.rootKey)
    }

    private func set(_ keep: Bool) {
        error = nil
        isPinned = keep
        let path = finderPath
        Task {
            do {
                try await bridge.setKeepDownloaded(keep, remote: remote, path: path)
            } catch {
                self.error = String(localized: "Couldn't change this: \(UserFacingError.text(error))",
                                    comment: "Why keeping a file on this Mac failed. The text is the reason.")
                reload()
            }
        }
    }
}

/// The inspector's **Share** row: copy a public link to the selected item,
/// choose when it expires and take it back, each only where the service
/// supports it (`ShareLinkSupport`).
struct ShareLinkRow: View {
    let remote: String
    let file: FileItem
    /// Previews set these; the app reads them from the cloud itself.
    var canShareOverride: Bool?
    var supportOverride: ShareLinkSupport?

    @Environment(RcloneDaemon.self) private var daemon
    @Environment(CloudMonitor.self) private var monitor
    @State private var chosenExpiry: ShareLinkSupport.Expiry?
    @State private var state: ShareState = .idle

    enum ShareState: Equatable {
        case idle, working, copied(ShareLinkSupport.Expiry?), stopped, failed(String)
    }

    private var canShare: Bool {
        canShareOverride ?? CloudCapabilities.shared?.canShare(cloud: remote, path: file.path) ?? false
    }
    private var support: ShareLinkSupport {
        if let supportOverride { return supportOverride }
        let cloud = monitor.remotes.first { $0.name == remote }
        return .forBackend(cloud.map { CloudNaming.resolvedType(of: $0, in: monitor.remotes) } ?? "")
    }
    /// Nil when the service takes no expiry.
    private var expiry: ShareLinkSupport.Expiry? {
        guard !support.expiryChoices.isEmpty else { return nil }
        if let chosenExpiry, support.expiryChoices.contains(chosenExpiry) { return chosenExpiry }
        return support.defaultExpiry
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
            Button {
                copy()
            } label: {
                Label(String(localized: "Copy Share Link", comment: "Name of an action and a button: makes a share link and puts it on the clipboard. Copy is a verb."), systemImage: "link")
            }
            .controlSize(.small)
            .disabled(!canShare || state == .working)
            if canShare, let expiry {
                HStack(spacing: DesignSystem.Spacing.xs) {
                    Text("Expires", comment: "Label of a menu, read with its choice, as in: expires 7 days. It is when a share link stops working.")
                        .font(DesignSystem.Typography.caption)
                        .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                    Picker(String(localized: "Expires", comment: "Label of a menu, read with its choice, as in: expires 7 days. It is when a share link stops working."), selection: Binding(get: { expiry }, set: { chosenExpiry = $0 })) {
                        ForEach(support.expiryChoices) { choice in
                            Text(choice.title).tag(choice)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                    .controlSize(.small)
                    .accessibilityLabel(String(localized: "Link expires after", comment: "VoiceOver label of the menu of how long a share link works, such as 7 days."))
                }
            }
            Text(verbatim: caption)
                .font(DesignSystem.Typography.caption)
                .foregroundStyle(captionColor)
                .fixedSize(horizontal: false, vertical: true)
            if canShare && support.canStopSharing {
                Button("Stop Sharing") { stopSharing() }
                    .controlSize(.small)
                    .disabled(state == .working)
                    .help("Turn off this item's share link")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DesignSystem.Spacing.s)
        .background(
            RoundedRectangle(cornerRadius: DesignSystem.Radius.card, style: .continuous)
                .fill(DesignSystem.Color.semantic.surfaceSubtle)
        )
        .onChange(of: file.path) { state = .idle }
        .onChange(of: remote) {
            state = .idle
            chosenExpiry = nil
        }
    }

    private var caption: String {
        switch state {
        case .copied(let expiry): return ShareLinkSupport.copiedCaption(expiry: expiry)
        case .stopped: return String(localized: "Sharing stopped. The old link no longer works.")
        case .failed(let message): return message
        case .working: return String(localized: "Working…", comment: "Shown while a share link is being made or removed")
        case .idle:
            return canShare ? String(localized: "Anyone with the link can open it.")
                            : String(localized: "This service doesn't make share links.")
        }
    }

    private var captionColor: Color {
        switch state {
        case .copied, .stopped: DesignSystem.Color.semantic.statusOK
        case .failed: DesignSystem.Color.semantic.statusError
        default: DesignSystem.Color.semantic.textSecondary
        }
    }

    private func shareLinkLocation() async throws -> (fs: String, remote: String) {
        try await DomainFS.plain(client: daemon.client, remoteName: remote).shareLinkLocation(file.path)
    }

    private func copy() {
        let expiry = expiry
        state = .working
        Task {
            do {
                let location = try await shareLinkLocation()
                guard let url = try await daemon.client.publicLink(
                    fs: location.fs, remote: location.remote, expire: expiry?.duration) else {
                    state = .failed(String(localized: "The service didn't return a link."))
                    return
                }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
                state = .copied(expiry)
            } catch {
                state = .failed(String(localized: "Couldn't make a link: \(UserFacingError.firstLine(error))",
                                       comment: "Why making a share link failed. The text is the reason."))
            }
        }
    }

    private func stopSharing() {
        state = .working
        Task {
            do {
                let location = try await shareLinkLocation()
                try await daemon.client.publicLink(fs: location.fs, remote: location.remote, unlink: true)
                state = .stopped
            } catch {
                state = .failed(String(localized: "Couldn't stop sharing: \(UserFacingError.firstLine(error))",
                                       comment: "Why taking back a share link failed. The text is the reason."))
            }
        }
    }

}

#if DEBUG
#Preview("Keep on this Mac") {
    let file = FileItem(path: "Photos/Half Dome.heic", name: "Half Dome.heic", size: 8_400_000,
                        mimeType: "image/heic", modTime: Date(), isDir: false, fileID: nil,
                        qualifiedRemotePath: "Personal:Photos/Half Dome.heic")
    VStack(spacing: 12) {
        KeepOnThisMacRow(remote: "Personal", file: file)
        ShareLinkRow(remote: "Personal", file: file)
    }
    .padding()
    .frame(width: FileInspector.width)
    .environment(FileProviderBridge())
    .environment(AppSettings(defaults: UserDefaults(suiteName: "KeepPreview")!))
    .environment(RcloneDaemon())
    .environment(CloudMonitor(loadRemotes: { [] }, status: RemoteStatusService(client: RcloneDaemon().client)))
}
#Preview("Share row states") {
    let file = FileItem(path: "Photos/Half Dome.heic", name: "Half Dome.heic", size: 8_400_000,
                        mimeType: "image/heic", modTime: Date(), isDir: false, fileID: nil,
                        qualifiedRemotePath: "Personal:Photos/Half Dome.heic")
    VStack(spacing: 12) {
        ShareLinkRow(remote: "Personal", file: file, canShareOverride: false)
        ShareLinkRow(remote: "Personal", file: file, canShareOverride: true, supportOverride: .forBackend("drive"))
        ShareLinkRow(remote: "Personal", file: file, canShareOverride: true, supportOverride: .forBackend("s3"))
        ShareLinkRow(remote: "Personal", file: file, canShareOverride: true, supportOverride: .forBackend("kdrive"))
    }
    .padding()
    .frame(width: FileInspector.width)
    .environment(RcloneDaemon())
    .environment(CloudMonitor(loadRemotes: { [] }, status: RemoteStatusService(client: RcloneDaemon().client)))
}
#endif
