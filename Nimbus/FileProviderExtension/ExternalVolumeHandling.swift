import FileProvider
import Foundation

/// A drive holding Finder drives was connected, perhaps one that another
/// Mac's Nimbus made. Connect a domain only when it is this install's own
/// (`DomainRemote.shouldConnect`); otherwise it stays disconnected and Finder
/// says so. The app reconnects its own once their remote exists.
extension FileProviderExtension: NSFileProviderExternalVolumeHandling {
    func shouldConnectExternalDomain(completionHandler: @escaping ((any Error)?) -> Void) {
        let domain = DomainRemote(self.domain)
        let state = FileProviderRetry.readState()
        let logger = self.logger
        let handler = SendableBox(value: completionHandler)
        Task {
            // A list that can't be read counts as "don't connect".
            let others = try? await NSFileProviderManager.domains().map { DomainRemote($0) }
            if let others, DomainRemote.shouldConnect(
                domain, installID: state?.installID, knownRemotes: state?.remotes ?? [], others: others
            ) {
                handler.value(nil)
            } else {
                logger.error("External domain for \(domain.remoteName, privacy: .public) stays disconnected")
                handler.value(NSFileProviderError(.notAuthenticated))
            }
        }
    }
}
