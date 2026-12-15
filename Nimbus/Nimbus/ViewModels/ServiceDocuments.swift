import Foundation
import Observation
import RcloneKit

/// Per-listing memo of how each listed item is shown as a service document.
///
/// A 10k-row listing asks once per row render, and the answer only changes with
/// the listing, the routing capabilities, or whether the listing requested MD5
/// hashes (without them a plain `.webloc` can't be told from a service link).
@Observable
@MainActor
final class ServiceDocuments {
    /// Routes each listed path to the leaf cloud backend that owns it.
    var router: MemberRouter {
        didSet { forget() }
    }

    /// Whether the current listing asked rclone for MD5 hashes. Without them a
    /// plain `.webloc` can't be told from a service link, so what counts as a
    /// service document follows what was asked when the listing was fetched.
    var md5Requested: Bool {
        didSet { forget() }
    }

    /// Memoized per item ID alongside the `FileItem` snapshot it was computed
    /// for, so a replacement item with the same ID isn't served a stale result.
    @ObservationIgnored private var cache: [String: (file: FileItem, document: ServiceDocument?)] = [:]

    /// Bumped by `forget()`. `document(for:)` reads it, so a view that only
    /// got memoized answers still updates when the listing or inputs change.
    private var version = 0

    init(router: MemberRouter, md5Requested: Bool = false) {
        self.router = router
        self.md5Requested = md5Requested
    }

    /// Drops the memoized entries for a new listing or changed inputs.
    func forget() {
        cache.removeAll()
        version += 1
    }

    /// How `file` in the current listing is shown, nil unless it is an online
    /// document on a cloud the browser can resolve (the rules Finder uses:
    /// `ServiceDocumentItemState`). It is also what the Open in (service)
    /// menu item opens.
    func document(for file: FileItem) -> ServiceDocument? {
        _ = version
        if let known = cache[file.id], known.file == file { return known.document }
        let document = ServiceDocument.resolve(file, router: router, md5Requested: md5Requested)
        cache[file.id] = (file, document)
        return document
    }

    /// Whether `file` is classified as a service document under the current
    /// routing and MD5 request state, even if it has no web open target.
    func isServiceDocument(_ file: FileItem) -> Bool {
        ServiceDocumentItemState(
            file: file,
            backendType: router.routing(file.path).leaf.backendType,
            md5Requested: md5Requested
        ).isServiceDocument
    }
}
