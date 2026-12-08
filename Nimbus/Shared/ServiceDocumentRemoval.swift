import Foundation
import RcloneKit

/// What a failed delete of a service document means. The one place that
/// decides it: Replace and `DeleteGate` both switch on the result.
///
/// rclone's rc answers HTTP 500 for every error a call returns, apart from
/// 404 for an object or directory that is not found and 400 for bad
/// parameters. Drive's own status (403 for a permission failure and for a rate
/// limit alike) never reaches Nimbus, so the only way to tell a failure that
/// passes from one that doesn't is rclone's English text (`ErrorSignals`).
enum ServiceDocumentRemoval {
    enum Outcome: Equatable, Sendable {
        /// The document is not there any more: the removal succeeded.
        case alreadyGone
        /// The document stays and will stay: multi-parent, no permission,
        /// shared-drive rules, Dropbox Paper (by rclone's dropbox source; not
        /// tested with real Paper documents), or a failure nobody has seen
        /// yet. Refusing loses nothing.
        case refused
        /// The call failed for a reason that passes; the caller hands the
        /// retry to fileproviderd.
        case transient
        case cancelled
    }

    /// The decision for one thrown error, in this order.
    ///
    /// Anything unknown is `.refused`: a transient failure misread as
    /// permanent costs the user one "name 2" file, while a permanent one
    /// misread as transient is retried forever (a 500 maps to
    /// `.serverUnreachable`, which fileproviderd never stops retrying).
    static func outcome(of error: Error) -> Outcome {
        let errorClass = RetryPolicy.classify(error)
        if errorClass == .cancelled { return .cancelled }
        if ErrorSignals.httpStatus(error) == 404 || ErrorSignals.isRemoteNotFound(error) { return .alreadyGone }
        if errorClass == .notSent || errorClass == .ambiguous { return .transient }
        return ErrorSignals.isTransient(error) ? .transient : .refused
    }
}

extension ServiceDocumentRemoval {
    /// Where a service document is deleted: the one place that builds it, for
    /// `DeleteGate` and Replace alike. The Drive leaf is told `use_trash=true`
    /// (through aliases too), so a user's `use_trash=false` can't delete a
    /// document for good.
    static func trashLocation(domainFS: DomainFS, path: String) throws -> MemberLocation {
        try domainFS.location(path, trashing: true)
    }
}
