import Foundation
import Testing
@testable import Nimbus

@Suite("BackgroundWorkHold")
@MainActor
struct BackgroundWorkHoldTests {
    private func settings() -> (AppSettings, UserDefaults) {
        let defaults = UserDefaults(suiteName: "BackgroundWorkHoldTests-\(UUID().uuidString)")!
        return (AppSettings(defaults: defaults), defaults)
    }

    @Test func holdsBackOnlyOnAMeteredNetworkWithTheSwitchOn() {
        #expect(BackgroundWorkHold.holdsBack(enabled: true, expensive: true, constrained: false))
        #expect(BackgroundWorkHold.holdsBack(enabled: true, expensive: false, constrained: true))
        #expect(!BackgroundWorkHold.holdsBack(enabled: true, expensive: false, constrained: false))
        #expect(!BackgroundWorkHold.holdsBack(enabled: false, expensive: true, constrained: true))
    }

    @Test func theSwitchIsOnByDefaultAndPersists() {
        let (settings, defaults) = settings()
        #expect(settings.holdsBackgroundWorkOnMeteredNetworks)
        settings.holdsBackgroundWorkOnMeteredNetworks = false
        #expect(!AppSettings(defaults: defaults).holdsBackgroundWorkOnMeteredNetworks)
    }

    @Test func leavingTheHotspotReleasesHeldWorkOnce() {
        let (settings, _) = settings()
        let hold = BackgroundWorkHold(settings: settings)
        var releases = 0
        hold.onRelease = { releases += 1 }

        hold.update(expensive: true, constrained: false)
        #expect(hold.isHoldingBack)
        hold.update(expensive: false, constrained: true)
        #expect(hold.isHoldingBack)
        #expect(releases == 0)

        hold.update(expensive: false, constrained: false)
        #expect(!hold.isHoldingBack)
        #expect(releases == 1)
        hold.update(expensive: false, constrained: false)
        #expect(releases == 1)
    }

    @Test func turningTheSwitchOffReleasesHeldWork() async {
        let (settings, _) = settings()
        let hold = BackgroundWorkHold(settings: settings)
        var releases = 0
        hold.onRelease = { releases += 1 }
        hold.watchSetting()
        hold.update(expensive: true, constrained: false)

        settings.holdsBackgroundWorkOnMeteredNetworks = false
        for _ in 0..<1_000 where releases == 0 { await Task.yield() }
        #expect(!hold.isHoldingBack)
        #expect(releases == 1)
    }
}
