import Testing
import Foundation
@testable import Nimbus

@Suite("OpenFolderRefresher")
@MainActor
struct OpenFolderRefresherTests {
    @MainActor
    private final class Fake {
        var enabled = true
        var asleep = false
        var urls: [URL] = []
        var error: FinderQueryError?
        var time = Date(timeIntervalSince1970: 1_000_000)
        var refreshed: [String] = []
        var wakes = 0

        func refresher() -> OpenFolderRefresher {
            OpenFolderRefresher(
                isEnabled: { self.enabled },
                isAsleep: { self.asleep },
                openFolders: { try await self.answer() },
                resolve: { url in
                    url.path.contains("/Nimbus-s3")
                        ? OpenFolder(remote: "s3", container: "s3:\(url.lastPathComponent)") : nil
                },
                refresh: { remote, containers in await self.record(remote, containers) },
                wake: { self.wakes += 1 },
                now: { self.time }
            )
        }

        func answer() throws -> [URL] {
            if let error { throw error }
            return urls
        }

        func record(_ remote: String, _ containers: [String]) {
            refreshed.append("\(remote) \(containers.joined(separator: ","))")
        }
    }

    private let cloud = URL(fileURLWithPath: "/Users/me/Library/CloudStorage/Nimbus-s3/photos")
    private let local = URL(fileURLWithPath: "/Users/me/Documents")

    @Test func refreshesOnlyNimbusFolders() async {
        let fake = Fake()
        fake.urls = [local, cloud]
        await fake.refresher().tick()
        #expect(fake.refreshed == ["s3 s3:photos"])
        #expect(fake.wakes == 1)
    }

    @Test func doesNothingWhenOff() async {
        let fake = Fake()
        fake.enabled = false
        fake.urls = [cloud]
        await fake.refresher().tick()
        #expect(fake.refreshed.isEmpty)
    }

    @Test func repeatsDoNotWakeASleepingEngine() async {
        let fake = Fake()
        fake.urls = [cloud]
        let refresher = fake.refresher()
        await refresher.tick()
        fake.asleep = true
        fake.time += 20
        await refresher.tick()
        #expect(fake.refreshed.count == 1)
        #expect(fake.wakes == 1)
    }

    @Test func reportsMissingPermissionUntilFinderAnswers() async {
        let fake = Fake()
        fake.error = .notPermitted
        let refresher = fake.refresher()
        await refresher.tick()
        #expect(refresher.needsPermission)
        fake.error = nil
        await refresher.tick()
        #expect(!refresher.needsPermission)
    }
}
