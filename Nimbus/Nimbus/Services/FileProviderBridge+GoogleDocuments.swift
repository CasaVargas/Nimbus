import FileProvider
import Foundation

extension FileProviderBridge: GoogleDocumentSwitchHost {
    /// Runs the switch, never at the same time as a reconcile.
    func switchGoogleDocuments(of cloud: String, to target: GoogleDocumentMode, client: any DomainRclone,
                               settings: AppSettings) async -> GoogleDocumentSwitch.Outcome {
        await afterReconcile {
            guard let entries = CloudCapabilities.shared?.entries(), let modes = GoogleDocumentModeStore.shared,
                  let pins = PinStore.shared, let rechecks = RecheckStore.shared else { return .unavailable }
            return await GoogleDocumentSwitch(
                cloud: cloud, target: target, host: self, client: client, entries: entries,
                modes: modes, pins: pins, rechecks: rechecks,
                isShown: { FinderIntegration.isShown(remote: cloud, settings: settings) }
            ).run()
        }
    }

    func usableDomains() async throws -> Set<String> {
        Set(try await FinderDomains.own().filter { $0.userEnabled && !$0.isDisconnected }.map(\.remoteName))
    }

    func downloadedItems(in key: String) async -> [String]? {
        let (entries, isComplete) = await domainMaterializedEntries(domain: key, maxPages: 2_000, readsDisk: false)
        return isComplete ? entries.map(\.identifier) : nil
    }

    func reload(_ key: String) async {
        NotificationCenter.default.post(name: .nimbusPinsChanged, object: nil)
        await Self.signalWorkingSets(remote: key)
    }
}
