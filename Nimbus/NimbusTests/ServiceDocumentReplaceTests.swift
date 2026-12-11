import Foundation
import RcloneKit
import Testing
import os
@testable import Nimbus

/// A `ServiceDocumentWriter` that records every effect in order and fails on script.
private final class FakeWriter: ServiceDocumentWriter, @unchecked Sendable {
    private struct State {
        var events: [String] = []
        var trashErrors: [any Error & Sendable] = []
        var stillADocument = true
        var uploadError: (any Error & Sendable)?
        var freeName = "Doc 2.docx"
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var events: [String] { state.withLock { $0.events } }
    func count(_ prefix: String) -> Int { events.filter { $0.hasPrefix(prefix) }.count }
    func failTrash(with errors: [any Error & Sendable]) { state.withLock { $0.trashErrors = errors } }
    func setStillADocument(_ value: Bool) { state.withLock { $0.stillADocument = value } }
    func failUpload(with error: any Error & Sendable) { state.withLock { $0.uploadError = error } }
    func setFreeName(_ name: String) { state.withLock { $0.freeName = name } }

    private func record(_ event: String) { state.withLock { $0.events.append(event) } }

    func retrying(_ operation: String, _ body: @Sendable (Bool) async throws -> Void) async throws {
        try await RetryPolicy.run(
            kind: .write, maxAttempts: 5, operation: operation,
            logger: Logger(subsystem: "test", category: "replace"),
            beforeRetry: { _ in }, sleep: { _ in }
        ) { attempt in try await body(attempt > 0) }
    }

    func holdsServiceDocument(at path: String) async throws -> Bool {
        record("holds \(path)")
        return state.withLock { $0.stillADocument }
    }

    func trashDocument(at path: String) async throws {
        record("trash \(path)")
        try state.withLock { state in
            if !state.trashErrors.isEmpty { throw state.trashErrors.removeFirst() }
        }
    }

    func forgetDownloadedCopies(at paths: [String]) { record("forget \(paths.sorted())") }

    func upload(to path: String) async throws {
        record("upload \(path)")
        if let error = state.withLock({ $0.uploadError }) { throw error }
    }

    func uploadUnderFreeName(requestedPath: String, skipRequested: Bool) async throws -> String {
        record("freeName \(requestedPath) skip=\(skipRequested)")
        if let error = state.withLock({ $0.uploadError }) { throw error }
        return skipRequested ? state.withLock { $0.freeName } : requestedPath
    }

    func uploadConflictCopy(beside path: String) async throws -> String {
        record("conflictCopy \(path)")
        return "Doc (conflicted copy).docx"
    }
    func announceNewFile(at path: String) async { record("announce \(path)") }
    func moveBookkeeping(from oldPath: String, to newPath: String) { record("moved \(oldPath) -> \(newPath)") }
    func uploadFailed(_ error: Error) async { record("failed") }
    func uploadSucceeded(at paths: [String]) { record("succeeded \(paths)") }
}

private func rcError(_ text: String, status: Int = 500) -> RcloneError {
    .requestFailed(status: status, message: text)
}

private func request(
    replaces: Bool = true,
    source: ServiceDocumentTargetSource = .sourceAtCurrentPath,
    current: String = "Doc.docx",
    requested: String? = nil,
    rename: ServiceDocumentRenameKind = .none
) -> ServiceDocumentReplace.Request {
    ServiceDocumentReplace.Request(
        replacesDocument: replaces, targetSource: source, currentPath: current,
        requestedPath: requested ?? current, renameKind: rename)
}

@Suite("ServiceDocumentReplace paths")
struct ServiceDocumentReplacePathsTests {
    struct Row: Sendable {
        let label: String
        let request: ServiceDocumentReplace.Request
        let doc: String
        let upload: String
    }

    @Test func rolesFollowTheRename() {
        let rows = [
            Row(label: "in place", request: request(), doc: "Doc.docx", upload: "Doc.docx"),
            Row(label: "rename within the member",
                request: request(requested: "New.docx", rename: .sameSuffix), doc: "Doc.docx", upload: "New.docx"),
            Row(label: "cross-member keeps the bytes in place",
                request: request(requested: "b/Doc.docx", rename: .crossMember), doc: "Doc.docx", upload: "Doc.docx"),
            Row(label: "a refused suffix keeps the bytes in place",
                request: request(requested: "Doc.txt", rename: .badSuffix), doc: "Doc.docx", upload: "Doc.docx"),
            Row(label: "a junk name keeps the bytes in place",
                request: request(requested: ".DS_Store", rename: .junk), doc: "Doc.docx", upload: "Doc.docx"),
            Row(label: "post-move retry: the document is at the requested path",
                request: request(source: .movedOwnDocumentAtRequestedPath, requested: "New.docx", rename: .sameSuffix), doc: "New.docx", upload: "New.docx"),
        ]
        for row in rows {
            #expect(row.request.sourcePath == "Doc.docx", "\(row.label)")
            #expect(row.request.docPath == row.doc, "\(row.label)")
            #expect(row.request.uploadPath == row.upload, "\(row.label)")
        }
    }
}

@Suite("ServiceDocumentReplace")
struct ServiceDocumentReplaceTests {
    @Test func anUnchangedDocumentIsTrashedThenReplacedInPlace() async throws {
        let writer = FakeWriter()
        let outcome = try await ServiceDocumentReplace.run(request(), writer: writer)
        #expect(outcome == .init(path: "Doc.docx", shouldFetchContent: false))
        #expect(writer.events == [
            "trash Doc.docx",
            "forget [\"Doc.docx\"]",
            "upload Doc.docx",
            "succeeded [\"Doc.docx\"]",
        ])
    }

    @Test func aRenameWithContentsUploadsUnderTheNewName() async throws {
        let writer = FakeWriter()
        let outcome = try await ServiceDocumentReplace.run(
            request(requested: "New.docx", rename: .sameSuffix), writer: writer)
        #expect(outcome == .init(path: "New.docx", shouldFetchContent: false))
        #expect(writer.events == [
            "trash Doc.docx",
            "forget [\"Doc.docx\"]",
            "freeName New.docx skip=false",
            "moved Doc.docx -> New.docx",
            "succeeded [\"Doc.docx\", \"New.docx\"]",
        ])
    }

    @Test func aCrossMemberMoveWithContentsReplacesInPlace() async throws {
        let writer = FakeWriter()
        let outcome = try await ServiceDocumentReplace.run(
            request(requested: "b/Doc.docx", rename: .crossMember), writer: writer)
        #expect(outcome.path == "Doc.docx")
        #expect(writer.events.contains("upload Doc.docx"))
        #expect(writer.count("moved") == 0)
    }

    @Test func aPostMoveRetryReplacesTheDocumentWhereTheEarlierAttemptMovedIt() async throws {
        let writer = FakeWriter()
        let outcome = try await ServiceDocumentReplace.run(
            request(source: .movedOwnDocumentAtRequestedPath, requested: "New.docx", rename: .sameSuffix), writer: writer)
        #expect(outcome.path == "New.docx")
        #expect(writer.events.first == "trash New.docx")
        #expect(writer.events.contains("forget [\"Doc.docx\", \"New.docx\"]"))
        #expect(writer.events.contains("upload New.docx"))
    }

    @Test func aChangedDocumentStaysAndTheFileLandsAsName2() async throws {
        let writer = FakeWriter()
        let outcome = try await ServiceDocumentReplace.run(request(replaces: false), writer: writer)
        #expect(outcome == .init(path: "Doc.docx", shouldFetchContent: true))
        #expect(writer.events == [
            "freeName Doc.docx skip=true",
            "announce Doc 2.docx",
            "succeeded [\"Doc.docx\"]",
        ])
    }

    // MARK: Keep both over somebody else's document

    @Test func anUnrelatedDocumentStaysAndTheUploadIsTheSystemsItem() async throws {
        let writer = FakeWriter()
        let outcome = try await ServiceDocumentReplace.run(
            request(replaces: false, source: .unrelatedAtRequestedPath, current: "a.txt", requested: "Doc.docx"),
            writer: writer)
        #expect(outcome == .init(path: "Doc 2.docx", shouldFetchContent: false))
        #expect(writer.events == [
            "freeName Doc.docx skip=true",
            "moved a.txt -> Doc 2.docx",
            "succeeded [\"a.txt\", \"Doc 2.docx\"]",
        ])
        #expect(writer.count("announce") == 0, "the system gets the item in the reply, not as a new file")
    }

    @Test func aRefusedDeleteKeepsTheDocumentAsTheSystemsItem() async throws {
        // The reverse: the document is the system's own, so it stays the item.
        let writer = FakeWriter()
        writer.failTrash(with: [rcError("can't delete safely - has multiple parents")])
        let outcome = try await ServiceDocumentReplace.run(request(), writer: writer)
        #expect(outcome == .init(path: "Doc.docx", shouldFetchContent: true))
        #expect(writer.count("moved") == 0)
    }

    @Test func keepingBothBesideARenamedDocumentUsesTheNewName() async throws {
        let writer = FakeWriter()
        writer.setFreeName("New 2.docx")
        let outcome = try await ServiceDocumentReplace.run(
            request(replaces: false, requested: "New.docx", rename: .sameSuffix), writer: writer)
        #expect(outcome.path == "Doc.docx")
        #expect(writer.events.first == "freeName New.docx skip=true")
    }

    @Test func keepingBothOverAMovedOwnDocumentMovesBookkeepingToDocPath() async throws {
        let writer = FakeWriter()
        writer.setFreeName("New 2.docx")
        let outcome = try await ServiceDocumentReplace.run(
            request(replaces: false, source: .movedOwnDocumentAtRequestedPath,
                    current: "Doc.docx", requested: "New.docx", rename: .sameSuffix),
            writer: writer)
        #expect(outcome == .init(path: "New.docx", shouldFetchContent: true))
        #expect(writer.events == [
            "freeName New.docx skip=true",
            "announce New 2.docx",
            "moved Doc.docx -> New.docx",
            "succeeded [\"Doc.docx\", \"New.docx\"]",
        ])
    }

    @Test func aRefusedDeleteKeepsBothWithoutRethrowing() async throws {
        let writer = FakeWriter()
        writer.failTrash(with: [rcError("can't delete safely - has multiple parents")])
        let outcome = try await ServiceDocumentReplace.run(request(), writer: writer)
        #expect(outcome == .init(path: "Doc.docx", shouldFetchContent: true))
        #expect(writer.count("trash") == 1, "a refused 500 is attempted exactly once")
        #expect(writer.events.contains("freeName Doc.docx skip=true"))
        #expect(writer.count("forget") == 0)
        #expect(writer.count("failed") == 0)
    }

    @Test func aTransientDeleteFailureIsReportedAndRethrown() async {
        let writer = FakeWriter()
        let failure = rcError("googleapi: Error 503: Service Unavailable, backendError")
        writer.failTrash(with: [failure])
        do {
            _ = try await ServiceDocumentReplace.run(request(), writer: writer)
            Issue.record("expected a throw")
        } catch {
            #expect(ErrorSignals.rcloneText(error) == ErrorSignals.rcloneText(failure))
        }
        #expect(writer.events == ["trash Doc.docx", "failed"])
    }

    @Test func aCancelledDeleteThrowsCancellationAndRecordsNothing() async {
        let writer = FakeWriter()
        writer.failTrash(with: [URLError(.cancelled)])
        await #expect(throws: CancellationError.self) {
            _ = try await ServiceDocumentReplace.run(request(), writer: writer)
        }
        #expect(writer.events == ["trash Doc.docx"])
    }

    @Test func aDocumentAlreadyGoneCountsAsDeleted() async throws {
        let writer = FakeWriter()
        writer.failTrash(with: [rcError("googleapi: Error 404: File not found: X., notFound")])
        let outcome = try await ServiceDocumentReplace.run(request(), writer: writer)
        #expect(outcome == .init(path: "Doc.docx", shouldFetchContent: false))
        #expect(writer.events.contains("upload Doc.docx"))
    }

    @Test func aFailedUploadAfterTheDeleteIsReportedWithTheStoreAlreadyCleaned() async {
        let writer = FakeWriter()
        let failure = rcError("quota exceeded")
        writer.failUpload(with: failure)
        do {
            _ = try await ServiceDocumentReplace.run(request(), writer: writer)
            Issue.record("expected a throw")
        } catch {
            #expect(ErrorSignals.rcloneText(error) == ErrorSignals.rcloneText(failure))
        }
        #expect(writer.events == ["trash Doc.docx", "forget [\"Doc.docx\"]", "upload Doc.docx", "failed"])
    }

    @Test func aDifferingFileInPlaceBecomesAConflictCopy() async throws {
        let writer = FakeWriter()
        writer.failUpload(with: rcError("immutable file modified", status: 409))
        let outcome = try await ServiceDocumentReplace.run(request(), writer: writer)
        #expect(outcome == .init(path: "Doc.docx", shouldFetchContent: true))
        #expect(writer.events.contains("conflictCopy Doc.docx"))
        #expect(writer.events.contains("announce Doc (conflicted copy).docx"), "the copy is announced to the system")
        #expect(writer.count("failed") == 0)
    }

    @Test func aFailedKeepBothUploadIsReported() async {
        let writer = FakeWriter()
        writer.failUpload(with: rcError("no space"))
        await #expect(throws: RcloneError.self) {
            _ = try await ServiceDocumentReplace.run(request(replaces: false), writer: writer)
        }
        #expect(writer.events == ["freeName Doc.docx skip=true", "failed"])
    }

    // MARK: In-call retry

    @Test func aRetryAfterADeleteThatWentThroughDoesNotDeleteTheReplacement() async throws {
        let writer = FakeWriter()
        // The first delete went through, but its reply was lost.
        writer.failTrash(with: [URLError(.networkConnectionLost)])
        writer.setStillADocument(false)
        let outcome = try await ServiceDocumentReplace.run(request(), writer: writer)
        #expect(outcome.path == "Doc.docx")
        #expect(writer.count("trash") == 1)
        #expect(writer.count("holds") == 1)
        #expect(writer.events.contains("upload Doc.docx"))
    }

    @Test func aRetryDeletesAgainWhileTheDocumentIsStillThere() async throws {
        let writer = FakeWriter()
        writer.failTrash(with: [URLError(.networkConnectionLost)])
        writer.setStillADocument(true)
        _ = try await ServiceDocumentReplace.run(request(), writer: writer)
        #expect(writer.count("trash") == 2)
    }
}
