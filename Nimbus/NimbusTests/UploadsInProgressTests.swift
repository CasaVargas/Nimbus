import Testing
import Foundation
@testable import Nimbus

/// #269: a Finder mode switch waits for uploads the extension is running.
@Suite("UploadsInProgress")
struct UploadsInProgressTests {
    let container = FileManager.default.temporaryDirectory
        .appendingPathComponent("UploadsInProgress-\(UUID().uuidString)", isDirectory: true)

    private func cleanUp() { try? FileManager.default.removeItem(at: container) }

    @Test func aRunningUploadIsListedUntilItEnds() throws {
        defer { cleanUp() }
        let marker = try UploadsInProgress.begin(identifier: "#clouds:Google Drive/a.bin", domain: "#clouds", in: container)
        #expect(UploadsInProgress.running(domain: "#clouds", in: container) == ["#clouds:Google Drive/a.bin"])
        #expect(UploadsInProgress.running(domain: "Google Drive", in: container).isEmpty)
        UploadsInProgress.end(marker)
        #expect(UploadsInProgress.running(domain: "#clouds", in: container).isEmpty)
    }

    @Test func anUntouchedMarkerIsDeadAndRemoved() throws {
        defer { cleanUp() }
        let marker = try UploadsInProgress.begin(identifier: "Google Drive:a.bin", domain: "Google Drive", in: container)
        let later = Date().addingTimeInterval(UploadsInProgress.liveFor + 5)
        #expect(UploadsInProgress.running(domain: "Google Drive", in: container, now: later).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func aTouchedMarkerStaysLive() throws {
        defer { cleanUp() }
        let marker = try UploadsInProgress.begin(identifier: "Google Drive:a.bin", domain: "Google Drive", in: container)
        let later = Date().addingTimeInterval(UploadsInProgress.liveFor + 5)
        UploadsInProgress.touch(marker, now: later)
        #expect(UploadsInProgress.running(domain: "Google Drive", in: container, now: later.addingTimeInterval(1)).count == 1)
    }

    @Test func markingListsTheUploadOnlyWhileItRuns() async throws {
        defer { cleanUp() }
        let seen = try await UploadsInProgress.marking(identifier: "OneDrive:x", domain: "OneDrive", in: container) {
            UploadsInProgress.running(domain: "OneDrive", in: container)
        }
        #expect(seen == ["OneDrive:x"])
        #expect(UploadsInProgress.running(domain: "OneDrive", in: container).isEmpty)
    }

    @Test func aFailedUploadLeavesNoMarker() async throws {
        defer { cleanUp() }
        struct Failed: Error {}
        await #expect(throws: Failed.self) {
            try await UploadsInProgress.marking(identifier: "OneDrive:x", domain: "OneDrive", in: container) {
                throw Failed()
            }
        }
        #expect(UploadsInProgress.running(domain: "OneDrive", in: container).isEmpty)
    }
}
