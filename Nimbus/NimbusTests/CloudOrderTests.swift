import Testing
import Foundation
import RcloneKit
@testable import Nimbus

@Suite("CloudOrder")
@MainActor
struct CloudOrderTests {
    private func remotes(_ names: String...) -> [Remote] {
        names.map { Remote(name: $0, type: "alias", config: [:]) }
    }

    @Test func withoutASavedOrderCloudsAreAToZ() {
        let sorted = CloudOrder.sorted(remotes("pCloud", "Dropbox", "cloud 10", "cloud 2", "Box"), by: [])
        #expect(sorted.map(\.name) == ["Box", "cloud 2", "cloud 10", "Dropbox", "pCloud"])
    }

    @Test func savedOrderComesFirstAndNewCloudsFollowAToZ() {
        let sorted = CloudOrder.sorted(remotes("A", "B", "C", "Zeta", "Alpha"), by: ["C", "A", "B"])
        #expect(sorted.map(\.name) == ["C", "A", "B", "Alpha", "Zeta"])
    }

    @Test func namesOfRemovedCloudsAreSkipped() {
        let sorted = CloudOrder.sorted(remotes("A", "B"), by: ["Gone", "B", "A"])
        #expect(sorted.map(\.name) == ["B", "A"])
    }

    @Test func movedOrderIsAppliedAndKeptForTheNextLaunch() async {
        let defaults = ScratchDefaults.make("CloudOrder")
        let list = remotes("B", "A", "C")
        let status = RemoteStatusService(client: MockRcloneClient(), defaults: ScratchDefaults.make("CloudOrderStatus"))
        let monitor = CloudMonitor(loadRemotes: { list }, status: status, order: CloudOrder(defaults: defaults))
        await monitor.refresh()
        #expect(monitor.remotes.map(\.name) == ["A", "B", "C"])

        // Drag C to the top.
        monitor.moveRemotes(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(monitor.remotes.map(\.name) == ["C", "A", "B"])
        #expect(CloudOrder(defaults: defaults).names == ["C", "A", "B"])

        // A new monitor, as after a relaunch, reads the same order.
        let next = CloudMonitor(loadRemotes: { list + self.remotes("AA") }, status: status, order: CloudOrder(defaults: defaults))
        await next.refresh()
        #expect(next.remotes.map(\.name) == ["C", "A", "B", "AA"])
    }
}
