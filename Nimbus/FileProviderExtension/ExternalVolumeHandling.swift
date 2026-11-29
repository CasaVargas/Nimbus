import FileProvider
import Foundation

/// A drive holding Nimbus's Finder drives was connected, perhaps after it
/// was on another Mac. Connect a domain only when this Mac's rclone has its
/// remote; otherwise it stays disconnected and Finder says so. The app
/// reconnects it once the remote exists.
extension FileProviderExtension: NSFileProviderExternalVolumeHandling {
    func shouldConnectExternalDomain(completionHandler: @escaping ((any Error)?) -> Void) {
        let remote = domain.remoteName
        if DomainRemote.shouldConnect(remote: remote, knownRemotes: FileProviderRetry.readKnownRemotes()) {
            completionHandler(nil)
        } else {
            logger.error("External domain for unknown remote \(remote, privacy: .public) stays disconnected")
            completionHandler(NSFileProviderError(.notAuthenticated))
        }
    }
}
