import Foundation
import RcloneKit
import Testing
@testable import Nimbus

@MainActor
struct BrowserOpenerTests {
    /// Records what the opener asked for.
    @MainActor private final class Recorder {
        var finderPaths: [String] = []
        var copied: [String] = []
        var removedCopies: [URL] = []
        var opened: [URL] = []
        var previewed: [[String]] = []
        var sweeps = 0
        var finderURL: URL?
        /// File names no app opens.
        var withoutApp: Set<String> = []
        /// Files whose copy fails.
        var failingCopies: Set<String> = []
        /// URLs whose opening fails, and with what.
        var failingOpens: [URL: Error] = [:]
        /// Copies wait here, once `suspendCopies` is set, until `release()`.
        var suspendCopies = false
        private var gates: [CheckedContinuation<Void, Never>] = []
        private var arrivals: [CheckedContinuation<Void, Never>] = []

        func opener() -> BrowserOpener {
            BrowserOpener(seams: .init(
                hasApp: { [self] in !withoutApp.contains($0.name) },
                finderURL: { [self] path in
                    finderPaths.append(path)
                    return finderURL
                },
                makeCopy: { [self] file in
                    copied.append(file.path)
                    if suspendCopies {
                        await withCheckedContinuation { gate in
                            gates.append(gate)
                            for arrival in arrivals { arrival.resume() }
                            arrivals = []
                        }
                    }
                    if failingCopies.contains(file.path) { throw CocoaError(.fileReadUnknown) }
                    return Self.copyURL(file.name)
                },
                removeCopy: { [self] in removedCopies.append($0) },
                sweepCopies: { [self] in sweeps += 1 },
                open: { [self] url in
                    if let error = failingOpens[url] { throw error }
                    opened.append(url)
                },
                preview: { [self] in previewed.append($0.map(\.path)) }
            ))
        }

        static func copyURL(_ name: String) -> URL { URL(fileURLWithPath: "/copies/\(name)") }

        /// Returns once `count` copies are suspended.
        func waitForSuspendedCopies(_ count: Int = 1) async {
            while gates.count < count {
                await withCheckedContinuation { arrivals.append($0) }
            }
        }

        func release() {
            for gate in gates { gate.resume() }
            gates = []
        }
    }

    private let web = URL(string: "https://docs.google.com/document/d/1AbC/edit")!

    @Test func aWebRouteOpensTheAddressWithoutCopying() async {
        let recorder = Recorder()
        let failures = await recorder.opener().open([(makeTestFileItem("Doc.docx"), .web(web))])
        #expect(failures.isEmpty)
        #expect(recorder.opened == [web])
        #expect(recorder.copied.isEmpty)
        #expect(recorder.sweeps == 0)
    }

    @Test func aFinderRouteOpensTheFinderURLOfTheFullPath() async {
        let recorder = Recorder()
        recorder.finderURL = URL(fileURLWithPath: "/CloudStorage/c.txt")
        _ = await recorder.opener().open([(makeTestFileItem("a/b/c.txt"), .finder)])
        #expect(recorder.finderPaths == ["a/b/c.txt"])
        #expect(recorder.opened == [recorder.finderURL])
        #expect(recorder.copied.isEmpty)
        #expect(recorder.sweeps == 0)
    }

    @Test func aFinderRouteWithoutAURLOpensACopy() async {
        let recorder = Recorder()
        _ = await recorder.opener().open([(makeTestFileItem("a/b/c.txt"), .finder)])
        #expect(recorder.copied == ["a/b/c.txt"])
        #expect(recorder.opened == [Recorder.copyURL("c.txt")])
    }

    @Test func aFailedFinderOpenIsReturnedWithoutFallingBackToACopy() async {
        let recorder = Recorder()
        let finderURL = URL(fileURLWithPath: "/CloudStorage/gone.txt")
        recorder.finderURL = finderURL
        recorder.failingOpens = [finderURL: CocoaError(.fileNoSuchFile)]
        let file = makeTestFileItem("gone.txt")
        let failures = await recorder.opener().open([(file, .finder)])
        #expect(failures.map(\.file) == [file])
        #expect(recorder.copied.isEmpty)
        #expect(recorder.opened.isEmpty)
        #expect(recorder.removedCopies.isEmpty)
    }

    @Test(arguments: [BrowserOpenRoute.finder, .copy])
    func aFileNoAppCanOpenIsPreviewedWithoutDownloadingIt(route: BrowserOpenRoute) async {
        let recorder = Recorder()
        recorder.withoutApp = ["a.xyz", "b.xyz"]
        _ = await recorder.opener().open([(makeTestFileItem("a.xyz"), route), (makeTestFileItem("b.xyz"), route)])
        #expect(recorder.previewed == [["a.xyz", "b.xyz"]])
        #expect(recorder.copied.isEmpty)
        #expect(recorder.finderPaths.isEmpty)
        #expect(recorder.opened.isEmpty)
    }

    @Test func anAppLaunchServicesCantFindSendsTheFileToQuickLookAndRemovesItsCopy() async {
        let recorder = Recorder()
        recorder.failingOpens = [Recorder.copyURL("odd.dat"): NSError(domain: NSOSStatusErrorDomain, code: -10814)]
        let failures = await recorder.opener().open([(makeTestFileItem("odd.dat"), .copy)])
        #expect(failures.isEmpty)
        #expect(recorder.previewed == [["odd.dat"]])
        #expect(recorder.removedCopies == [Recorder.copyURL("odd.dat")])
    }

    @Test func aCopyThatCantBeOpenedIsRemovedAndReported() async {
        let recorder = Recorder()
        recorder.failingOpens = [Recorder.copyURL("a.txt"): CocoaError(.fileReadCorruptFile)]
        let failures = await recorder.opener().open([(makeTestFileItem("a.txt"), .copy)])
        #expect(failures.count == 1)
        #expect(recorder.removedCopies == [Recorder.copyURL("a.txt")])
    }

    @Test func aMixedBatchOpensInOrderPreviewsOnceAndReturnsTheFailures() async {
        let recorder = Recorder()
        recorder.withoutApp = ["odd.xyz"]
        recorder.failingCopies = ["bad.txt", "worse.txt"]
        let failures = await recorder.opener().open([
            (makeTestFileItem("Doc.docx"), .web(web)),
            (makeTestFileItem("odd.xyz"), .copy),
            (makeTestFileItem("bad.txt"), .copy),
            (makeTestFileItem("good.txt"), .copy),
            (makeTestFileItem("worse.txt"), .copy),
        ])
        #expect(recorder.opened == [web, Recorder.copyURL("good.txt")])
        #expect(recorder.copied == ["bad.txt", "good.txt", "worse.txt"])
        #expect(recorder.previewed == [["odd.xyz"]])
        #expect(failures.map(\.file.path) == ["bad.txt", "worse.txt"])
        #expect((failures.first?.error as? CocoaError)?.code == .fileReadUnknown)
        #expect(recorder.sweeps == 1)
    }

    @Test func openingTheSameFileWhileItsCopyIsBeingMadeMakesNoSecondCopy() async {
        let recorder = Recorder()
        recorder.suspendCopies = true
        let opener = recorder.opener()
        let file = makeTestFileItem("a.txt")
        let first = Task { await opener.open([(file, .copy)]) }
        await recorder.waitForSuspendedCopies()
        #expect(opener.isPreparing)

        let second = await opener.open([(file, .copy)])
        #expect(second.isEmpty)
        #expect(recorder.copied == ["a.txt"])

        recorder.release()
        _ = await first.value
        #expect(!opener.isPreparing)
        #expect(recorder.opened.count == 1)
    }

    @Test func openingAgainAfterTheCopyIsDoneMakesAFreshCopy() async {
        let recorder = Recorder()
        let opener = recorder.opener()
        let route = [(makeTestFileItem("a.txt"), BrowserOpenRoute.copy)]
        _ = await opener.open(route)
        _ = await opener.open(route)
        #expect(recorder.copied == ["a.txt", "a.txt"])
        #expect(recorder.opened.count == 2)
    }

    @Test func aFailedCopyDoesNotBlockOpeningTheFileAgain() async {
        let recorder = Recorder()
        let opener = recorder.opener()
        let route = [(makeTestFileItem("a.txt"), BrowserOpenRoute.copy)]
        recorder.failingCopies = ["a.txt"]
        #expect(await opener.open(route).count == 1)
        #expect(!opener.isPreparing)

        recorder.failingCopies = []
        #expect(await opener.open(route).isEmpty)
        #expect(recorder.opened == [Recorder.copyURL("a.txt")])
    }

    @Test func opensOnDifferentFilesStayPreparingUntilBothEnd() async {
        let recorder = Recorder()
        recorder.suspendCopies = true
        let opener = recorder.opener()
        let first = Task { await opener.open([(makeTestFileItem("a.txt"), .copy)]) }
        let second = Task { await opener.open([(makeTestFileItem("b.txt"), .copy)]) }
        await recorder.waitForSuspendedCopies(2)
        #expect(opener.isPreparing)

        recorder.release()
        _ = await first.value
        _ = await second.value
        #expect(!opener.isPreparing)
        #expect(recorder.opened.count == 2)
    }
}
