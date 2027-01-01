import AppKit
import FileProvider

/// Finder's **Export As…** (declared in Info.plist under
/// `NSExtensionFileProviderActions`, offered for a document shown as a link):
/// hands the document to Nimbus, which asks for a format and where to save it.
enum ExportDocumentAction {
    static let export = "app.casavargas.nimbus.exportAs"

    static func handles(_ identifier: NSFileProviderExtensionActionIdentifier) -> Bool {
        identifier.rawValue == export
    }

    static func perform(items: [NSFileProviderItemIdentifier], remoteName: String) throws {
        guard items.count == 1,
              let (remote, path) = FinderLocation.source(identifier: items[0].rawValue, domain: remoteName),
              !path.isEmpty,
              NSWorkspace.shared.open(NimbusLink(remote: remote, path: path, action: .export).url)
        else { throw CocoaError(.featureUnsupported) }
    }
}
