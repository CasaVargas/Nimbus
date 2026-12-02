import FileProvider
import Foundation
import Testing

@testable import Nimbus

/// #209: downloads the system starts on its own wait on a hotspot.
@Suite("Fetch hold")
@MainActor
struct FetchHoldTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "FetchHoldTests-\(UUID().uuidString)")! }

    private func decide(system: Bool = true, viewer: Bool = false, holding: Bool = true, requested: Bool = false) -> Bool {
        FetchHold.shouldDefer(isSystemRequest: system, isFileViewerRequest: viewer,
                              holdUntil: holding ? now.addingTimeInterval(60) : nil,
                              explicitlyRequested: requested, now: now)
    }

    @Test func defersOnlySystemFetchesDuringAHold() {
        #expect(decide())
        #expect(!decide(system: false))
        #expect(!decide(holding: false))
        #expect(!decide(system: false, holding: false))
    }

    @Test func aFileViewerOrAKeepDownloadedRequestIsNeverDeferred() {
        #expect(!decide(viewer: true))
        #expect(!decide(requested: true))
    }

    @Test func aHoldNotRenewedRunsOut() {
        let shared = defaults()
        FetchHold.publish(holding: true, to: shared, now: now)
        let until = FetchHold.holdUntil(in: shared)
        #expect(FetchHold.shouldDefer(isSystemRequest: true, isFileViewerRequest: false, holdUntil: until,
                                      explicitlyRequested: false, now: now.addingTimeInterval(60)))
        #expect(!FetchHold.shouldDefer(isSystemRequest: true, isFileViewerRequest: false, holdUntil: until,
                                       explicitlyRequested: false, now: now.addingTimeInterval(FetchHold.holdLifetime)))
        FetchHold.publish(holding: false, to: shared, now: now)
        #expect(FetchHold.holdUntil(in: shared) == nil)
    }

    @Test func aKeptFolderCoversItsFilesForAWhile() {
        let shared = defaults()
        FetchHold.markRequested(["g:Photos"], in: shared, now: now)
        #expect(FetchHold.isRequested("g:Photos", in: shared, now: now))
        #expect(FetchHold.isRequested("g:Photos/2026/a.jpg", in: shared, now: now.addingTimeInterval(60)))
        #expect(!FetchHold.isRequested("g:Photoshop.psd", in: shared, now: now))
        #expect(!FetchHold.isRequested("g:Photos/a.jpg", in: shared, now: now.addingTimeInterval(FetchHold.requestLifetime)))
    }

    /// Measured: Finder's Keep Downloaded on the drive itself records the
    /// root container, and the fetches it causes are system requests.
    @Test func keepingTheWholeDriveCoversEveryItem() {
        let shared = defaults()
        FetchHold.markRequested([FetchHold.rootIdentifier], in: shared, now: now)
        #expect(FetchHold.isRequested("t:Behalten/a.txt", in: shared, now: now))
        #expect(NSFileProviderItemIdentifier.rootContainer.rawValue == FetchHold.rootIdentifier)
    }

    @Test func theAppPublishesTheHoldForTheExtension() {
        let shared = defaults()
        let hold = BackgroundWorkHold(settings: AppSettings(defaults: defaults()), shared: shared)
        hold.update(expensive: true, constrained: false)
        #expect(FetchHold.holdUntil(in: shared) != nil)
        hold.update(expensive: false, constrained: false)
        #expect(FetchHold.holdUntil(in: shared) == nil)
    }

    @Test func turningTheSwitchOffEndsTheHoldForTheExtension() async {
        let shared = defaults()
        let settings = AppSettings(defaults: defaults())
        let hold = BackgroundWorkHold(settings: settings, shared: shared)
        hold.watchSetting()
        hold.update(expensive: true, constrained: false)
        settings.holdsBackgroundWorkOnMeteredNetworks = false
        for _ in 0..<100 where FetchHold.holdUntil(in: shared) != nil { await Task.yield() }
        #expect(FetchHold.holdUntil(in: shared) == nil)
    }
}
