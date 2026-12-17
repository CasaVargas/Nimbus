import AppKit
import Foundation
import RcloneKit

/// The one place that flips a remote's File Provider presence. Intent
/// (`AppSettings.disabledFileProviderDomains`) changes first so the UI moves
/// once and immediately; `NSFileProviderManager` registration is eventually
/// consistent and is reconciled in the background by the domain sync. If the
/// registration call throws, intent is rolled back so switches reflect reality,
/// except for a cloud that waits for its drive: it is added when that returns.
@MainActor
enum FinderIntegration {
    static func show(remote name: String, settings: AppSettings, bridge: FileProviderBridge) async throws {
        let wasHidden = settings.disabledFileProviderDomains.remove(name) != nil
        do {
            try await bridge.addDomain(identifier: name, displayName: name)
        } catch {
            if !staysShown(after: error, wasHidden: wasHidden) {
                settings.disabledFileProviderDomains.insert(name)
            }
            throw error
        }
        await bridge.refreshDomains()
    }

    /// A cloud that was shown before (Try Again on Home) goes on being tried.
    /// One that waits for its drive is meant to be shown, and hiding it here
    /// would keep it off when the drive returns.
    static func staysShown(after error: Error, wasHidden: Bool) -> Bool {
        !wasHidden || (error as? ExternalStorage.Unavailable)?.cause != nil
    }

    /// A hide on the user's behalf asks first when `bridge.waitingCloud`
    /// says so, and passes the answer as `lettingGo`. Edits that weren't
    /// uploaded are asked about first (`cloudsWithWaitingEdits`); `keepingEdits`
    /// is the answer to remove anyway and keep them, and the folder macOS
    /// keeps them in is shown in Finder.
    static func hide(
        remote name: String, settings: AppSettings, bridge: FileProviderBridge,
        lettingGo: Bool = false, keepingEdits: Bool = false
    ) async throws {
        // A folder of the one location (#244): checked before the intent
        // changes, so a reconcile can't drop it while its edits wait.
        if bridge.isOneLocationMember(name) {
            try await bridge.hideFromOneLocation(name)
            settings.disabledFileProviderDomains.insert(name)
            await bridge.refreshDomains()
            return
        }
        settings.disabledFileProviderDomains.insert(name)
        do {
            let outcome = try await HidingCloud.remove(name, lettingGo: lettingGo, keepingEdits: keepingEdits,
                                                       host: bridge)
            switch outcome {
            case .removed(let keptAt): reveal(keptAt)
            case .editsWaiting: throw CloudEditsWaiting(cloud: name)
            }
        } catch {
            settings.disabledFileProviderDomains.remove(name)
            throw error
        }
        await bridge.refreshDomains()
    }

    /// The clouds among `names` that have edits waiting to upload, which the
    /// user is asked about before they go. A folder of the one location is
    /// left out: hiding it refuses on its own (`hideFromOneLocation`).
    static func cloudsWithWaitingEdits(_ names: [String], bridge: FileProviderBridge) async -> [String] {
        let own = names.filter { !bridge.isOneLocationMember($0) }
        return await HidingCloud.cloudsWithEdits(own, host: bridge)
    }

    /// Shows the folder where macOS kept edits that weren't uploaded.
    static func reveal(_ keptAt: URL?) {
        guard let keptAt else { return }
        NSWorkspace.shared.activateFileViewerSelecting([keptAt])
    }

    /// Whether the user currently wants this remote in Finder. Driven by
    /// intent, not the live domain list, for the reasons above.
    static func isShown(remote name: String, settings: AppSettings) -> Bool {
        !settings.disabledFileProviderDomains.contains(name)
    }

    /// The Finder tab lists mount configurations, so showing a remote in
    /// Finder from the header also records a File Provider configuration
    /// for it (once), the same record `AddMountSheet` would have written.
    static func ensureConfig(remote name: String, store: MountConfigStore, settings: AppSettings) {
        let remoteWithColon = "\(name):"
        let exists = store.configs.contains { $0.remote == remoteWithColon && $0.backend == .fileProvider }
        guard !exists else { return }
        store.addConfig(MountConfig(
            remote: remoteWithColon,
            mountPoint: "",
            vfsMode: settings.newMountAccess == .readOnly ? .readOnly : .readWrite,
            autoMount: settings.newMountAutoMount,
            backend: .fileProvider
        ))
    }

    static func open(remote name: String, bridge: FileProviderBridge) async {
        if let url = await bridge.urlForItem(remote: name, path: "") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Show in Finder and the three copy commands for one item of a cloud. Search
/// results, the browser's context menus and the inspector offer the same
/// commands. Show in Finder and Copy Path are offered only while `isShown` is
/// true for the cloud.
extension FinderIntegration {
    static var showItemTitle: String {
        String(localized: "Show file in Finder", defaultValue: "Show in Finder", comment: "Button or menu item that opens the Finder with a file selected, as in macOS.")
    }

    static var copyPathTitle: String {
        String(localized: "Copy Path", comment: "Menu item: puts the location of a file on this Mac on the clipboard, as the Finder shows it. A verb.")
    }

    static var copyNimbusLinkTitle: String {
        String(localized: "Copy Nimbus Link", comment: "Menu item: puts a link on the clipboard that shows the file in Nimbus. A verb. \"Nimbus\" is the app's name and stays as it is.")
    }

    static var copyRclonePathTitle: String {
        String(localized: "Copy rclone Path", comment: "Menu item, shown while the Option key is held: puts the file's path on the clipboard as the rclone command-line tool writes it. A verb. \"rclone\" is a tool's name and stays as it is, in lowercase.")
    }

    /// Does nothing when the item has no place in Finder yet, for example
    /// while macOS is still adding the cloud.
    static func copyFinderPath(
        remote: String, path: String, bridge: FileProviderBridgeProtocol,
        to pasteboard: NSPasteboard = .general
    ) async {
        guard let url = await bridge.urlForItem(remote: remote, path: path) else { return }
        pasteboard.clearContents()
        pasteboard.setString(url.path, forType: .string)
    }

    /// The link goes on the clipboard as text and as a URL, so it pastes
    /// into a text field and into an app that wants a link.
    static func copyNimbusLink(remote: String, path: String, to pasteboard: NSPasteboard = .general) {
        let url = NimbusLink(remote: remote, path: path).url
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .string)
        item.setString(url.absoluteString, forType: .URL)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }

    /// The path as rclone writes it: `remote:path`.
    static func copyRclonePath(remote: String, path: String, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(NimbusLink(remote: remote, path: path).rclonePath, forType: .string)
    }

    /// Does nothing when the item has no place in Finder yet, for example
    /// while macOS is still adding the cloud.
    static func revealItem(
        remote: String, path: String, bridge: FileProviderBridgeProtocol,
        select: ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }
    ) async {
        guard let url = await bridge.urlForItem(remote: remote, path: path) else { return }
        select([url])
    }

    /// The path Finder knows `file` by on `remote`. In a `.links` location a
    /// Google document is listed as `<title>.webloc` instead of its browser
    /// export name, so the last component is replaced with `document.linkName`.
    /// The location is `remote`: a browsed cloud is either its own location or
    /// a member folder named after it.
    nonisolated static func finderPath(
        of file: FileItem,
        document: ServiceDocument?,
        remote: String,
        modes: GoogleDocumentModes
    ) -> String {
        guard modes.mode(for: remote) == .links,
              let linkName = document?.linkName,
              !file.path.isEmpty else {
            return file.path
        }
        if let slash = file.path.lastIndex(of: "/") {
            return String(file.path[...slash]) + linkName
        }
        return linkName
    }

    /// `finderPath(of:document:remote:modes:)` reading the shared mode store.
    nonisolated static func finderPath(
        of file: FileItem,
        document: ServiceDocument?,
        remote: String
    ) -> String {
        guard document?.linkName != nil, !file.path.isEmpty else {
            return file.path
        }
        return finderPath(
            of: file,
            document: document,
            remote: remote,
            modes: GoogleDocumentModeStore.shared?.modes() ?? .unrecorded
        )
    }
}
