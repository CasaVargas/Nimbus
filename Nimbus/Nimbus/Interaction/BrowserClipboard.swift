import AppKit

/// Cloud items copied with Edit > Copy in the browser. They go on the
/// pasteboard under a type only Nimbus reads: a cloud item has no file URL
/// on this Mac, so other apps get nothing to paste.
enum BrowserClipboard {
    static let type = NSPasteboard.PasteboardType("app.casavargas.nimbus.cloud-items")

    /// Replaces the pasteboard's contents with `refs`.
    static func write(_ refs: [NimbusFileRef], to pasteboard: NSPasteboard = .general) {
        guard !refs.isEmpty, let data = try? JSONEncoder().encode(NimbusFileBundle(refs: refs)) else { return }
        pasteboard.clearContents()
        pasteboard.setData(data, forType: type)
    }

    /// The items on the pasteboard, or none when something else was copied since.
    static func read(from pasteboard: NSPasteboard = .general) -> [NimbusFileRef] {
        guard let data = pasteboard.data(forType: type),
              let bundle = try? JSONDecoder().decode(NimbusFileBundle.self, from: data) else { return [] }
        return bundle.refs
    }

    static func hasItems(on pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.availableType(from: [type]) != nil
    }
}

/// What Edit > Copy and Edit > Paste do in the browser. Nil leaves the menu
/// item disabled. Both come through the responder chain, so a focused text
/// field handles them before the browser does.
struct BrowserEditCommands {
    var copy: (() -> Void)?
    var paste: (() -> Void)?
}
