import Testing
import Foundation
import os
@testable import Nimbus

@Suite("Thumbnail batches")
struct ThumbnailBatchTests {
    private struct Failure: Error {}
    private struct Mapped: Error, Equatable {}

    private final class Recorder: @unchecked Sendable {
        let state = OSAllocatedUnfairLock(initialState: (items: [String](), finishes: [(any Error)?]()))
        var items: [String] { state.withLock { $0.items } }
        var finishes: [(any Error)?] { state.withLock { $0.finishes } }

        func gate() -> ThumbnailCompletionGate<String> {
            ThumbnailCompletionGate(
                perItem: { id, _, _ in self.state.withLock { $0.items.append(id) } },
                finish: { error in self.state.withLock { $0.finishes.append(error) } })
        }
    }

    @Test func resolvesOnceForTheWholeBatch() async {
        let recorder = Recorder()
        let resolves = OSAllocatedUnfairLock(initialState: 0)
        await ThumbnailBatch.run(
            ["a", "b", "c"],
            gate: recorder.gate(),
            resolve: { resolves.withLock { $0 += 1 }; return "fs" },
            mapError: { $0 },
            thumbnail: { resolved, id in (Data("\(resolved)-\(id)".utf8), nil) }
        )
        #expect(resolves.withLock { $0 } == 1)
        #expect(recorder.items.sorted() == ["a", "b", "c"])
        #expect(recorder.finishes.count == 1)
        #expect(recorder.finishes.first.map { $0 == nil } == true)
    }

    @Test func aFailedResolveCompletesOnceWithTheMappedError() async {
        let recorder = Recorder()
        let calls = OSAllocatedUnfairLock(initialState: 0)
        await ThumbnailBatch.run(
            ["a", "b"],
            gate: recorder.gate(),
            resolve: { () throws -> String in throw Failure() },
            mapError: { _ in Mapped() },
            thumbnail: { _, _ in calls.withLock { $0 += 1 }; return (nil, nil) }
        )
        #expect(calls.withLock { $0 } == 0)
        #expect(recorder.items.isEmpty)
        #expect(recorder.finishes.count == 1)
        #expect((recorder.finishes.first ?? nil) is Mapped)
    }

    @Test func aCancelledRequestFinishesOnce() async {
        let recorder = Recorder()
        let gate = recorder.gate()
        gate.finish(CocoaError(.userCancelled))
        await ThumbnailBatch.run(["a"], gate: gate, resolve: { "fs" }, mapError: { $0 }, thumbnail: { _, _ in (nil, nil) })
        #expect(recorder.items.isEmpty)
        #expect(recorder.finishes.count == 1)
    }
}
