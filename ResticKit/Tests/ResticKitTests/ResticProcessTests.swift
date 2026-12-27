import Foundation
import Testing
@testable import ResticKit

@Test func readsMoreThanAPipeHoldsOnBothOutputs() async throws {
    let result = try await ResticProcess.run(
        "/bin/sh", ["-c", "i=0; while [ $i -lt 20000 ]; do echo line$i; echo err$i >&2; i=$((i+1)); done; printf end; exit 3"])
    #expect(result.exitCode == 3)
    #expect(result.lines.count == 20001)
    #expect(result.lines.last == "end")
    #expect(result.errorOutput.utf8.count == ResticProcess.errorOutputLimit)
    #expect(result.errorOutput.hasSuffix("err19999\n"))
}

@Test func survivesACommandThatNeverReadsItsInput() async throws {
    let result = try await ResticProcess.run("/bin/sh", ["-c", "exit 0"], input: "secret\n")
    #expect(result.exitCode == 0)
}

@Test func aMissingCommandIsAnError() async {
    await #expect {
        try await ResticProcess.run("/nope/restic", [])
    } throws: { error in
        if case ResticError.couldNotStart = error { true } else { false }
    }
}

@Test func anythingElseIsNotRestic() async {
    await #expect(throws: ResticError.unsupportedVersion(nil)) {
        try await ResticRepository.checkVersion(resticPath: "/bin/echo")
    }
}

@Test func cancellingStopsTheCommand() async throws {
    let started = Date()
    let task = Task { try await ResticProcess.run("/bin/sleep", ["30"]) }
    try await Task.sleep(for: .milliseconds(300))
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(Date().timeIntervalSince(started) < 4)
}
