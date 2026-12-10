import Foundation
import RcloneKit

/// What Open does with one file in the browser, as Finder would.
enum BrowserOpenRoute: Equatable, Sendable {
    /// A Google document: open it in Google.
    case web(URL)
    /// Open the file's File Provider URL, so edits sync back.
    case finder
    /// Open a read-only copy.
    case copy

    /// A document with a web address opens there, and any other service
    /// document gets a copy, never the Finder URL: it has no bytes of its own
    /// to edit. A regular file opens from Finder when its cloud is shown
    /// there, and as a copy when it isn't.
    static func route(isServiceDocument: Bool, webURL: URL?, isInFinder: Bool) -> BrowserOpenRoute {
        if let webURL { return .web(webURL) }
        return isInFinder && !isServiceDocument ? .finder : .copy
    }
}

/// What Open does with the items it was asked about.
enum BrowserOpenPlan: Sendable {
    /// A single folder: go into it.
    case navigate(path: String)
    /// Open each file by its route, in order. Empty when there were only folders.
    case open([(file: FileItem, route: BrowserOpenRoute)])
}
