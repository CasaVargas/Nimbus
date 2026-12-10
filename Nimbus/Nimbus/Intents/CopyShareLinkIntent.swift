import AppIntents
import AppKit
import Foundation
import UniformTypeIdentifiers

/// **Copy Share Link**: the service's public link for a file or folder in a
/// Nimbus cloud, on the clipboard and as the action's output. Uses the
/// service's default expiry (a week on S3, none elsewhere), like Finder's
/// action.
struct CopyShareLinkIntent: AppIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("Copy Share Link", comment: "Name of an action and a button: makes a share link and puts it on the clipboard. Copy is a verb.")
    static let description = IntentDescription(
        "Makes a link anyone can open for a file or folder in one of your clouds, and copies it.",
        categoryName: LocalizedStringResource("Sharing", comment: "Category of Shortcuts actions that make share links. A noun."))

    @Parameter(title: LocalizedStringResource("File", comment: "Shortcuts parameter: the file to share."), supportedContentTypes: [.item])
    var file: IntentFile

    static var parameterSummary: some ParameterSummary {
        Summary("Copy share link for \(\.$file)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<URL> & ProvidesDialog {
        guard let url = file.fileURL else { throw ShortcutError.noFile }
        let target = try await ShortcutTarget.resolve(url)
        guard !target.isTopFolder else { throw ShortcutError.topFolder }
        if let entries = CloudCapabilities.shared?.entries(), let entry = entries[target.remote] {
            if entry.fixedTopLevel && FixedTopLevelPolicy.isTopLevelPath(target.path) {
                throw ShortcutError.topFolder
            }
            if !CloudCapabilities.canShare(cloud: target.remote, path: target.path, entries: entries) {
                let failingCloud: String
                if let members = entry.memberRemotes, let slash = target.path.firstIndex(of: "/") {
                    let folder = String(target.path[..<slash])
                    failingCloud = members[folder] ?? (folder.isEmpty ? target.remote : folder)
                } else {
                    failingCloud = target.remote
                }
                throw ShortcutError.cannotShare(cloud: failingCloud)
            }
        }

        let services = try IntentServices.require()
        try await services.waitForDaemon()
        let expiry = await Self.defaultExpiry(remote: target.remote, monitor: services.cloudMonitor)
        let link: URL?
        do {
            let location = try await DomainFS.resolvedFinder(client: services.daemon.client, remoteName: target.remote)
                .shareLinkLocation(target.path)
            link = try await services.daemon.client.publicLink(
                fs: location.fs, remote: location.remote, expire: expiry?.duration)
        } catch {
            throw ShortcutError.service(String(localized: "Couldn't make a link: \(UserFacingError.firstLine(error))",
                                               comment: "Why making a share link failed. The text is the reason."))
        }
        guard let link else { throw ShortcutError.noLink }

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link.absoluteString, forType: .string)
        return .result(value: link, dialog: "\(ShareLinkSupport.copiedCaption(expiry: expiry))")
    }

    @MainActor
    private static func defaultExpiry(remote: String, monitor: CloudMonitor) async -> ShareLinkSupport.Expiry? {
        if !monitor.hasLoaded { await monitor.refresh() }
        guard let cloud = monitor.remotes.first(where: { $0.name == remote }) else { return nil }
        return expiry(forBackend: CloudNaming.resolvedType(of: cloud, in: monitor.remotes))
    }

    /// Nil asks for a link with no expiry.
    static func expiry(forBackend type: String) -> ShareLinkSupport.Expiry? {
        let expiry = ShareLinkSupport.forBackend(type).defaultExpiry
        return expiry == .never ? nil : expiry
    }

}
