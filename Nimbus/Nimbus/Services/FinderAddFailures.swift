import Foundation

/// Why clouds couldn't be added to Finder, by cloud, until they are.
/// Onboarding and the launch sync have nowhere to show the error, so Home
/// does (`CloudSummary.Suggestion.finderUnavailable`).
struct FinderAddFailures: Equatable, Sendable {
    struct Failure: Equatable, Sendable {
        var message: String
        /// macOS refused access to the drive (Cocoa 513): choosing the drive
        /// again in Settings › Storage grants it.
        var noAccess = false
        /// The drive the cloud was to be put on; nil for this Mac.
        var drive: DriveAssignments.Drive?

        init(message: String, noAccess: Bool = false, drive: DriveAssignments.Drive? = nil) {
            self.message = message
            self.noAccess = noAccess
            self.drive = drive
        }

        init(_ error: Error, drive: DriveAssignments.Drive? = nil) {
            let ns = error as NSError
            noAccess = ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteNoPermissionError
            // `FileProviderErrorText` is for logs: it names domains and codes.
            message = UserFacingError.text(error)
            self.drive = drive
        }
    }

    private(set) var byCloud: [String: Failure] = [:]

    mutating func record(_ failure: Failure, for cloud: String) {
        byCloud[cloud] = failure
    }

    /// The cloud was added, hidden, or no longer exists.
    mutating func clear(_ cloud: String) {
        byCloud[cloud] = nil
    }

    /// These clouds are in Finder, so whatever kept them out is over.
    mutating func clear(inFinder clouds: Set<String>) {
        byCloud = byCloud.filter { !clouds.contains($0.key) }
    }

    /// A drive was chosen, which grants access to it; the next add tells.
    mutating func driveWasChosen() {
        for cloud in byCloud.keys { byCloud[cloud]?.noAccess = false }
    }

    /// Whether macOS refused access to `drive` the last time a cloud was to
    /// be put on it. Another drive's refusal doesn't count.
    func hasNoAccess(to drive: DriveAssignments.Drive) -> Bool {
        byCloud.values.contains { $0.noAccess && $0.drive?.isSame(as: drive) == true }
    }

    /// For Home, which says they are tried again: not those of `hidden`
    /// clouds, which aren't.
    func messages(hidden: Set<String>) -> [String: String] {
        byCloud.filter { !hidden.contains($0.key) }.mapValues(\.message)
    }
}
