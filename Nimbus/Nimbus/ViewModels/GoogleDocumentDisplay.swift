import Foundation
import RcloneKit

/// What a Google document is called in the inspector.
enum GoogleDocumentKind: Equatable, Sendable {
    case docs, sheets, slides, drawings, other

    var label: String {
        switch self {
        case .docs:
            String(localized: "Google Docs", comment: "Inspector kind of a Google Docs document. A Google product name; usually left as is.")
        case .sheets:
            String(localized: "Google Sheets", comment: "Inspector kind of a Google Sheets spreadsheet. A Google product name; usually left as is.")
        case .slides:
            String(localized: "Google Slides", comment: "Inspector kind of a Google Slides presentation. A Google product name; usually left as is.")
        case .drawings:
            String(localized: "Google Drawings", comment: "Inspector kind of a Google Drawings drawing. A Google product name; usually left as is.")
        case .other:
            String(localized: "Google document", comment: "Inspector kind of a Google document no single Google app owns, such as a Drawing exported as PNG or PDF, or a link export.")
        }
    }
}

/// How the browser shows one Google document: the way rclone lists it is the
/// export (`Budget 2027.xlsx`), but the item is a document in Google, so it
/// shows its bare name, a Google kind and a link icon. Only what is shown
/// changes: transfers and paths keep the listed name.
///
/// An item is shown this way exactly when the browser opens it in Google
/// (`ServiceDocumentItemState.openTarget(fileID:)`), so the two never disagree.
struct GoogleDocumentDisplay: Equatable, Sendable {
    let target: ServiceOpenTarget
    /// The listed name without its export suffix.
    let name: String
    /// The export suffix rclone adds to the document's Google title.
    let suffix: String
    let kind: GoogleDocumentKind

    init?(file: FileItem, state: ServiceDocumentItemState) {
        guard let target = state.openTarget(fileID: file.fileID) else { return nil }
        let required = ServiceDocumentPolicy.requiredSuffix(filename: file.name, mimeType: file.mimeType)
        self.target = target
        self.suffix = file.name.hasSuffix(required) ? required : ""
        self.name = String(file.name.dropLast(suffix.count))
        self.kind = switch target.kind {
        case .googleDocs: .docs
        case .googleSheets: .sheets
        case .googleSlides: .slides
        case .googleDrive:
            // rclone exports Drawings as SVG by default.
            ServiceDocumentPolicy.normalizedMimeType(file.mimeType) == "image/svg+xml" ? .drawings : .other
        }
    }

    /// The display of `file` as listed on the cloud `router` resolves, nil
    /// unless the browser shows it as a Google document.
    static func resolve(_ file: FileItem, router: MemberRouter, md5Requested: Bool) -> GoogleDocumentDisplay? {
        let state = ServiceDocumentItemState(
            file: file, backendType: router.routing(file.path).leaf.backendType, md5Requested: md5Requested)
        return GoogleDocumentDisplay(file: file, state: state)
    }

    /// The file name that renaming the document to `typed` gives: the export
    /// suffix is put back, as rclone needs it. A Google title may contain dots,
    /// so what was typed is kept whole. Nil for an empty name.
    func fileName(forTyped typed: String) -> String? {
        typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : typed + suffix
    }
}

extension FileItem {
    /// The name the browser shows: `googleDocument`'s bare name for a Google
    /// document, else `name`. Paths and transfers keep `name`.
    func displayName(_ googleDocument: GoogleDocumentDisplay?) -> String {
        googleDocument?.name ?? name
    }
}

extension ServiceDocumentItemState {
    /// Where the document opens on the web, nil without an open kind or a valid file ID.
    func openTarget(fileID: String?) -> ServiceOpenTarget? {
        openKind.flatMap { ServiceOpenTarget(kind: $0, fileID: fileID) }
    }
}
