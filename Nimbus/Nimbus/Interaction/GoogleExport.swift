import Foundation

/// What Export As… offers for a Google document: which kinds can be exported,
/// the formats of each and the file names the save panel proposes.
enum GoogleExport {
    enum Kind: CaseIterable, Equatable, Sendable {
        case docs, sheets, slides, drawings

        /// Nil for Google documents that have no export formats (Forms, Sites, Maps, Apps Script).
        init?(nativeMimeType: String) {
            switch nativeMimeType {
            case "application/vnd.google-apps.document": self = .docs
            case "application/vnd.google-apps.spreadsheet": self = .sheets
            case "application/vnd.google-apps.presentation": self = .slides
            case "application/vnd.google-apps.drawing": self = .drawings
            default: return nil
            }
        }
    }

    struct Format: Equatable, Sendable {
        let ext: String
        let label: String
    }

    static func formats(for kind: Kind) -> [Format] {
        switch kind {
        case .docs: [word, openDocumentText, richText, pdf, plainText, webPage, epub, markdown]
        case .sheets: [excel, openDocumentSpreadsheet, pdf, webPage, csv, tsv]
        case .slides: [powerPoint, openDocumentPresentation, pdf, plainText]
        case .drawings: [pdf, jpeg, png, svg]
        }
    }

    /// The first of `configured` (rclone's export formats, any case) that `kind`
    /// offers, else the kind's Office-style default.
    static func initialFormat(for kind: Kind, configured: [String]) -> Format {
        let offered = formats(for: kind)
        for ext in configured.map({ $0.lowercased() }) {
            if let format = offered.first(where: { $0.ext == ext }) { return format }
        }
        return defaultFormat(for: kind)
    }

    private static func defaultFormat(for kind: Kind) -> Format {
        switch kind {
        case .docs: word
        case .sheets: excel
        case .slides: powerPoint
        case .drawings: svg
        }
    }

    static func fileName(title: String, format: Format) -> String {
        "\(title).\(format.ext)"
    }

    /// `current` with a trailing `.<old.ext>` swapped for `.<new.ext>`; a name
    /// that already ends in `.<new.ext>` is kept, and any other gets it
    /// appended.
    static func renamed(_ current: String, from old: Format, to new: Format) -> String {
        func stem(dropping format: Format) -> String? {
            let suffix = ".\(format.ext)"
            guard current.range(of: suffix, options: [.caseInsensitive, .backwards, .anchored]) != nil else { return nil }
            return String(current.dropLast(suffix.count))
        }
        if let stem = stem(dropping: old) { return fileName(title: stem, format: new) }
        return stem(dropping: new) == nil ? fileName(title: current, format: new) : current
    }

    // MARK: - Formats

    private static let word = Format(
        ext: "docx",
        label: String(localized: "Word (.docx)", comment: "A file format in the Export As… menu. The product name is usually left as is."))

    private static let openDocumentText = Format(
        ext: "odt",
        label: String(localized: "OpenDocument Text (.odt)", comment: "A file format in the Export As… menu. The product name is usually left as is."))

    private static let richText = Format(
        ext: "rtf",
        label: String(localized: "Rich Text (.rtf)", comment: "A file format in the Export As… menu."))

    private static let pdf = Format(
        ext: "pdf",
        label: String(localized: "PDF (.pdf)", comment: "A file format in the Export As… menu."))

    private static let plainText = Format(
        ext: "txt",
        label: String(localized: "Plain Text (.txt)", comment: "A file format in the Export As… menu."))

    private static let webPage = Format(
        ext: "zip",
        label: String(localized: "Web Page (.zip)", comment: "A file format in the Export As… menu."))

    private static let epub = Format(
        ext: "epub",
        label: String(localized: "EPUB (.epub)", comment: "A file format in the Export As… menu."))

    private static let markdown = Format(
        ext: "md",
        label: String(localized: "Markdown (.md)", comment: "A file format in the Export As… menu."))

    private static let excel = Format(
        ext: "xlsx",
        label: String(localized: "Excel (.xlsx)", comment: "A file format in the Export As… menu. The product name is usually left as is."))

    private static let openDocumentSpreadsheet = Format(
        ext: "ods",
        label: String(localized: "OpenDocument Spreadsheet (.ods)", comment: "A file format in the Export As… menu. The product name is usually left as is."))

    private static let csv = Format(
        ext: "csv",
        label: String(localized: "CSV, First Sheet (.csv)", comment: "A file format in the Export As… menu. Only the first sheet is exported."))

    private static let tsv = Format(
        ext: "tsv",
        label: String(localized: "TSV, First Sheet (.tsv)", comment: "A file format in the Export As… menu. Only the first sheet is exported."))

    private static let powerPoint = Format(
        ext: "pptx",
        label: String(localized: "PowerPoint (.pptx)", comment: "A file format in the Export As… menu. The product name is usually left as is."))

    private static let openDocumentPresentation = Format(
        ext: "odp",
        label: String(localized: "OpenDocument Presentation (.odp)", comment: "A file format in the Export As… menu. The product name is usually left as is."))

    private static let jpeg = Format(
        ext: "jpg",
        label: String(localized: "JPEG (.jpg)", comment: "A file format in the Export As… menu."))

    private static let png = Format(
        ext: "png",
        label: String(localized: "PNG (.png)", comment: "A file format in the Export As… menu."))

    private static let svg = Format(
        ext: "svg",
        label: String(localized: "SVG (.svg)", comment: "A file format in the Export As… menu."))
}
