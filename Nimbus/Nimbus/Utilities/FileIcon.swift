import AppKit
import RcloneKit
import UniformTypeIdentifiers

/// The document icons Finder shows, resolved from the filename extension
/// through `NSWorkspace`. Cached per extension: a 10k-row listing asks for
/// the same handful of types over and over, and `NSWorkspace.icon(for:)`
/// is not free.
@MainActor
enum FileIcon {
    private static var cache: [String: NSImage] = [:]
    private static var googleDocumentCache: [GoogleDocumentSymbol: NSImage] = [:]

    /// A Google document icon as drawn: its kind, and whether it is drawn in
    /// white over a selected row's highlight.
    private struct GoogleDocumentSymbol: Hashable {
        let kind: GoogleDocumentKind
        let onSelection: Bool
    }

    static let folder: NSImage = NSWorkspace.shared.icon(for: .folder)

    static func image(for file: FileItem) -> NSImage {
        file.isDir ? folder : image(forFilename: file.name)
    }

    /// A Google document's icon, its Google app's symbol, else `image(for:)`.
    /// `onSelection` draws the symbol white, for a row under the selection's
    /// highlight, where a symbol in a Google color can vanish (blue on blue).
    static func image(for file: FileItem, googleDocument: GoogleDocumentDisplay?, onSelection: Bool = false) -> NSImage {
        googleDocument.map { image(for: $0.kind, onSelection: onSelection) } ?? image(for: file)
    }

    /// The symbol of a Google app in its color, centered in a square like the
    /// type icons: callers size icons to a square frame, and symbols aren't
    /// square.
    static func image(for kind: GoogleDocumentKind, onSelection: Bool = false) -> NSImage {
        let key = GoogleDocumentSymbol(kind: kind, onSelection: onSelection)
        if let cached = googleDocumentCache[key] { return cached }
        let (symbol, color): (String, NSColor) = switch kind {
        case .docs: ("doc.text.fill", DesignSystem.Color.google.docs)
        case .sheets: ("tablecells.fill", DesignSystem.Color.google.sheets)
        case .slides: ("rectangle.on.rectangle.fill", DesignSystem.Color.google.slides)
        case .drawings: ("scribble.variable", DesignSystem.Color.google.drawings)
        // A mid gray: the image is cached and a rendering from the other
        // appearance may be kept, so it must read on light and dark alike.
        case .other: ("link", .systemGray)
        }
        let configuration = NSImage.SymbolConfiguration(pointSize: squareSide, weight: .regular)
            .applying(.init(paletteColors: [onSelection ? .white : color]))
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration).map(squared) ?? NSImage()
        googleDocumentCache[key] = image
        return image
    }

    /// The side of the square a symbol is drawn in: the largest frame an icon
    /// is shown in (the gallery's preview), so it is never scaled up.
    static let squareSide: CGFloat = 128

    /// `symbol` scaled to fit, centered, in a square with a margin like the
    /// one around a type icon's page.
    private static func squared(_ symbol: NSImage) -> NSImage {
        let side = squareSide
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let box = rect.insetBy(dx: side * 0.12, dy: side * 0.12)
            let scale = min(box.width / symbol.size.width, box.height / symbol.size.height)
            let size = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
            symbol.draw(in: NSRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2,
                                   width: size.width, height: size.height))
            return true
        }
    }

    static func image(forFilename name: String) -> NSImage {
        let ext = (name as NSString).pathExtension.lowercased()
        if let cached = cache[ext] { return cached }
        let type = ext.isEmpty ? UTType.data : (UTType(filenameExtension: ext) ?? .data)
        let image = NSWorkspace.shared.icon(for: type)
        cache[ext] = image
        return image
    }
}
