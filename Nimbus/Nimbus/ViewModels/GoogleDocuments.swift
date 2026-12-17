import AppKit
import Foundation
import RcloneKit

/// What a Google document is called in the inspector and how its icon is drawn.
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

    var symbol: ServiceDocument.Symbol {
        switch self {
        case .docs:
            ServiceDocument.Symbol(systemName: "doc.text.fill", color: DesignSystem.Color.google.docs)
        case .sheets:
            ServiceDocument.Symbol(systemName: "tablecells.fill", color: DesignSystem.Color.google.sheets)
        case .slides:
            ServiceDocument.Symbol(systemName: "rectangle.on.rectangle.fill", color: DesignSystem.Color.google.slides)
        case .drawings:
            ServiceDocument.Symbol(systemName: "scribble.variable", color: DesignSystem.Color.google.drawings)
        // A mid gray: the image is cached and a rendering from the other
        // appearance may be kept, so it must read on light and dark alike.
        case .other:
            ServiceDocument.Symbol(systemName: "link", color: .systemGray)
        }
    }
}

extension ServiceDocument {
    /// How a Google document is shown: its Google title, kind and app
    /// symbol. Nil unless `state` opens it in Google.
    init?(googleFile file: FileItem, state: ServiceDocumentItemState) {
        guard let target = state.openTarget(fileID: file.fileID) else { return nil }
        let required = ServiceDocumentPolicy.requiredSuffix(filename: file.name, mimeType: file.mimeType)
        let mimeType = ServiceDocumentPolicy.normalizedMimeType(file.mimeType)
        let isNativeGoogleMime = mimeType.hasPrefix("application/vnd.google-apps.")
        self.target = target
        self.suffix = file.name.hasSuffix(required) ? required : ""
        self.name = String(file.name.dropLast(suffix.count))
        self.linkName = (!suffix.isEmpty || isNativeGoogleMime) ? name + ".webloc" : nil
        self.offersExport = !ServiceDocumentPolicy.isLinkMimeType(file.mimeType)
            && (!isNativeGoogleMime || GoogleExport.Kind(nativeMimeType: mimeType) != nil)
        let kind: GoogleDocumentKind = switch target.kind {
        case .googleDocs: .docs
        case .googleSheets: .sheets
        case .googleSlides: .slides
        case .googleDrive:
            // rclone exports Drawings as SVG by default.
            mimeType == "image/svg+xml" ? .drawings : .other
        }
        self.kindLabel = kind.label
        self.symbol = kind.symbol
    }
}
