import Foundation
import Testing
@testable import Nimbus

@Suite("AppSettings")
@MainActor
struct AppSettingsTests {
    private func isolatedDefaults() -> UserDefaults {
        let defaults = ScratchDefaults.make("AppSettings")
        return defaults
    }

    @Test func curatedDefaults() {
        let defaults = isolatedDefaults()
        let settings = AppSettings(defaults: defaults)

        #expect(settings.addNewRemotesToFinder)
        #expect(settings.newMountAccess == .readWrite)
        #expect(settings.newMountAutoMount == false)
        #expect(settings.defaultConflictPolicy == .rename)
        #expect(settings.transferNotificationMode == .failuresOnly)
        #expect(settings.transferHistoryRetention == .sevenDays)
        #expect(settings.bandwidthLimit.isEmpty)
        #expect(settings.concurrentTransfers == 4)
        #expect(settings.showsDockIcon)
        #expect(settings.idleDisconnect == .never)
        #expect(settings.opensAppFromFinder)
    }

    @Test func dockIdleAndFinderPreferencesRoundTrip() {
        let defaults = isolatedDefaults()
        let first = AppSettings(defaults: defaults)
        first.showsDockIcon = false
        first.idleDisconnect = .thirtyMinutes
        first.opensAppFromFinder = false

        let second = AppSettings(defaults: defaults)

        #expect(second.showsDockIcon == false)
        #expect(second.idleDisconnect == .thirtyMinutes)
        #expect(second.opensAppFromFinder == false)
        #expect(DockPolicy.showsDockIcon(defaults: defaults) == false)
    }

    @Test func preferencesRoundTrip() {
        let defaults = isolatedDefaults()
        let first = AppSettings(defaults: defaults)
        first.newMountAccess = .readOnly
        first.transferHistoryRetention = .thirtyDays

        let second = AppSettings(defaults: defaults)

        #expect(second.newMountAccess == .readOnly)
        #expect(second.transferHistoryRetention == .thirtyDays)
    }

    @Test func browserViewOptionsDefaultToListByNameAscending() {
        let settings = AppSettings(defaults: isolatedDefaults())
        #expect(settings.browserViewMode == .list)
        #expect(settings.browserSortField == .name)
        #expect(settings.browserSortAscending)
    }

    @Test func browserViewOptionsRoundTrip() {
        let defaults = isolatedDefaults()
        let first = AppSettings(defaults: defaults)
        first.browserViewMode = .gallery
        first.browserSortField = .modified
        first.browserSortAscending = false

        let second = AppSettings(defaults: defaults)
        #expect(second.browserViewMode == .gallery)
        #expect(second.browserSortField == .modified)
        #expect(second.browserSortAscending == false)
    }

    @Test func unknownBrowserViewOptionsFallBack() {
        let defaults = isolatedDefaults()
        defaults.set("columns", forKey: "browserViewMode")
        defaults.set("Kind", forKey: "browserSortField")
        defaults.set("down", forKey: "browserSortAscending")
        let settings = AppSettings(defaults: defaults)
        #expect(settings.browserViewMode == .list)
        #expect(settings.browserSortField == .name)
        #expect(settings.browserSortAscending)
    }
}
