import Foundation
import RcloneKit

/// Items the app asks the File Provider extension to check against the cloud,
/// per Finder location: files Finder has downloaded whose names may be gone
/// from the cloud's listings. The app adds them; the extension reports the
/// ones that are gone as deleted, so Finder drops its copies, and takes each
/// off the list once it has an answer.
///
/// Keys are File Provider item identifiers' raw values (`"<remote>:<path>"`).
/// One small JSON file per location in the app-group container; writes are
/// coordinated and atomic, as in `PinStore`.
struct RecheckStore: Sendable {
    let directory: URL

    /// The store in the shared app-group container, or nil when the group
    /// container isn't available (unsigned test builds).
    static let shared: RecheckStore? = AppGroup.containerURL
        .map { RecheckStore(directory: $0.appendingPathComponent("Rechecks", isDirectory: true)) }

    func items(domain: String) -> Set<String> {
        Self.read(fileURL(domain: domain))
    }

    func add(_ identifiers: Set<String>, domain: String) throws {
        try update(domain: domain) { $0.formUnion(identifiers) }
    }

    func remove(_ identifiers: Set<String>, domain: String) throws {
        try update(domain: domain) { $0.subtract(identifiers) }
    }

    private func update(domain: String, _ change: (inout Set<String>) -> Void) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var coordinationError: NSError?
        var result: Result<Void, any Error> = .success(())
        NSFileCoordinator().coordinate(
            writingItemAt: fileURL(domain: domain), options: .forMerging, error: &coordinationError
        ) { url in
            var items = Self.read(url)
            change(&items)
            result = Result { try JSONEncoder().encode(items.sorted()).write(to: url, options: .atomic) }
        }
        if let coordinationError { throw coordinationError }
        try result.get()
    }

    private func fileURL(domain: String) -> URL {
        // Location names can contain characters that aren't safe in a file name.
        let safe = domain.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? domain
        return directory.appendingPathComponent("\(safe).json")
    }

    private static func read(_ url: URL) -> Set<String> {
        (try? JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: url))) ?? []
    }
}

/// One pass over a location's `RecheckStore` items.
enum Recheck {
    struct Outcome: Equatable, Sendable {
        /// Not in the cloud, and no upload of it is waiting: report as deleted.
        var gone: Set<String> = []
        /// Every item with an answer, `gone` included: take off the list.
        var settled: Set<String> = []
    }

    /// Lists the folders of `items`, at most `folderLimit`, and stops at the
    /// first that can't be listed. They are taken in random order, so one that
    /// always fails doesn't keep the others from their turn.
    ///
    /// - `uploads`: items whose local file isn't in the cloud yet (an upload
    ///   running or failed). Read before and after the listings, which may
    ///   have missed one that ended or began meanwhile.
    static func run(
        _ items: Set<String>, domain: String, folderLimit: Int = 20,
        list: (String) async throws -> [FileItem],
        uploads: () -> Set<String>
    ) async -> Outcome {
        let prefix = domain + ":"
        let known = items.filter { $0.hasPrefix(prefix) }
        var outcome = Outcome(settled: items.subtracting(known))
        let uploadsBefore = uploads()
        let folders = Dictionary(grouping: known) { ($0.dropFirst(prefix.count) as NSString).deletingLastPathComponent }
        for (folder, folderItems) in folders.shuffled().prefix(folderLimit) {
            do {
                let present = Set(try await list(folder).map { prefix + $0.path })
                outcome.gone.formUnion(Set(folderItems).subtracting(present))
            } catch where error as? DomainFSRefusal == .unknownFolder
                || ErrorSignals.isDirectoryNotFound(error) || ErrorSignals.isFile(error) {
                // The folder itself is gone, which its parent's scan reports.
            } catch {
                break
            }
            outcome.settled.formUnion(folderItems)
        }
        outcome.gone.subtract(uploadsBefore.union(uploads()))
        return outcome
    }
}
