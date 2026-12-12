import Foundation

/// How a service document is opened and what the action is called: the Finder
/// action identifiers, their labels, and the web address each kind opens.
extension ServiceOpenKind {
    /// The Finder action (`NSExtensionFileProviderActions` in `project.yml`).
    var actionIdentifier: String {
        "app.casavargas.nimbus.open.\(rawValue)"
    }

    /// The kind whose Finder action is `identifier`.
    init?(actionIdentifier identifier: String) {
        guard let kind = Self.allCases.first(where: { $0.actionIdentifier == identifier }) else { return nil }
        self = kind
    }

    /// The action's name. `.googleDrive` is also the fallback for types no
    /// single Google app owns (Forms, Sites, a plain text export).
    var label: String {
        switch self {
        case .googleDocs:
            String(localized: "Open in Google Docs", comment: "Finder and browser menu item that opens a Google Docs document in the web browser. A verb.")
        case .googleSheets:
            String(localized: "Open in Google Sheets", comment: "Finder and browser menu item that opens a Google Sheets spreadsheet in the web browser. A verb.")
        case .googleSlides:
            String(localized: "Open in Google Slides", comment: "Finder and browser menu item that opens a Google Slides presentation in the web browser. A verb.")
        case .googleDrive:
            String(localized: "Open in Google Drive", comment: "Finder and browser menu item that opens a Google Drive file in the web browser, when no single Google app owns its type (a form, say). A verb.")
        }
    }

    /// Where `actualID` (already validated by `actualID(from:)`) opens. Only
    /// the document's own address: asking the service for a share link would
    /// change who can see it.
    fileprivate func url(forValidatedID actualID: String) -> URL {
        let address = switch self {
        case .googleDocs: "https://docs.google.com/document/d/\(actualID)/edit"
        case .googleSheets: "https://docs.google.com/spreadsheets/d/\(actualID)/edit"
        case .googleSlides: "https://docs.google.com/presentation/d/\(actualID)/edit"
        case .googleDrive: "https://drive.google.com/open?id=\(actualID)"
        }
        return URL(string: address)!
    }
}

/// A service document's open kind with its validated Drive file ID: all the
/// Finder action and the browser menu need to open it in the web browser. The
/// ID is a bare `[A-Za-z0-9_-]+` token, so it can't change the address it is
/// put into: a URL is only ever built from a validated kind and ID.
struct ServiceOpenTarget: Equatable, Sendable {
    let kind: ServiceOpenKind
    let actualID: String

    /// `nil` unless `fileID` carries a valid Drive file ID (`ServiceOpenKind.actualID(from:)`).
    init?(kind: ServiceOpenKind, fileID: String?) {
        guard let actualID = ServiceOpenKind.actualID(from: fileID) else { return nil }
        self.kind = kind
        self.actualID = actualID
    }

    var url: URL { kind.url(forValidatedID: actualID) }
}
