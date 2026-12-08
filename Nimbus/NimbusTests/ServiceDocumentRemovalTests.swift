import FileProvider
import Foundation
import RcloneKit
import Testing
import os
@testable import Nimbus

/// What rclone's rc really sends: HTTP 500 plus rclone's own text.
private func rcError(_ text: String, status: Int = 500) -> RcloneError {
    .requestFailed(status: status, message: text)
}

@Suite("ServiceDocumentRemoval")
struct ServiceDocumentRemovalTests {
    struct Row: Sendable, CustomTestStringConvertible {
        let label: String
        let error: any Error & Sendable
        let expected: ServiceDocumentRemoval.Outcome
        var testDescription: String { label }
    }

    static let rows: [Row] = [
        Row(label: "rclone's 404", error: rcError("object not found", status: 404), expected: .alreadyGone),
        Row(label: "Drive's own 404 text", error: rcError("googleapi: Error 404: File not found: 1AbC., notFound"),
            expected: .alreadyGone),
        Row(label: "multiple parents", error: rcError("can't delete safely - has multiple parents"), expected: .refused),
        Row(label: "no permission",
            error: rcError("googleapi: Error 403: The user does not have sufficient permissions for this file., insufficientFilePermissions"),
            expected: .refused),
        Row(label: "sign-in text", error: rcError("oauth2: cannot fetch token: 400 Bad Request: invalid_grant"), expected: .refused),
        Row(label: "a Dropbox Paper 500 with unknown text", error: rcError("remove failed: unknown"), expected: .refused),
        Row(label: "bad parameters", error: rcError("bad request", status: 400), expected: .refused),
        Row(label: "decoding failure", error: RcloneError.decodingError("x"), expected: .refused),
        Row(label: "a permanent URLError", error: URLError(.badURL), expected: .refused),
        Row(label: "user rate limit",
            error: rcError("googleapi: Error 403: User Rate Limit Exceeded, userRateLimitExceeded"), expected: .transient),
        Row(label: "backend error", error: rcError("googleapi: Error 503: Service Unavailable, backendError"),
            expected: .transient),
        Row(label: "connection reset",
            error: rcError("Post \"https://www.googleapis.com/drive/v3/files/1\": read tcp 10.0.0.2:5: connection reset by peer"),
            expected: .transient),
        Row(label: "i/o timeout", error: rcError("dial tcp 1.2.3.4:443: i/o timeout"), expected: .transient),
        Row(label: "deadline exceeded", error: rcError("context deadline exceeded"), expected: .transient),
        Row(label: "dropbox rate limit", error: rcError("too_many_requests/.."), expected: .transient),
        Row(label: "server not running", error: RcloneError.serverNotRunning, expected: .transient),
        Row(label: "a credential rotation", error: rcError("unauthorized", status: 401), expected: .transient),
        Row(label: "connection refused", error: URLError(.cannotConnectToHost), expected: .transient),
        Row(label: "client timeout", error: URLError(.timedOut), expected: .transient),
        Row(label: "invalid response", error: RcloneError.invalidResponse, expected: .transient),
        Row(label: "a lost job", error: RcloneJobLostError(jobID: 3), expected: .transient),
        Row(label: "CancellationError", error: CancellationError(), expected: .cancelled),
        Row(label: "a cancelled call", error: URLError(.cancelled), expected: .cancelled),
    ]

    @Test(arguments: rows)
    func outcome(row: Row) {
        #expect(ServiceDocumentRemoval.outcome(of: row.error) == row.expected)
    }
}

@Suite("ServiceDocumentScan outcome")
struct ServiceDocumentScanOutcomeTests {
    struct Row: Sendable, CustomTestStringConvertible {
        let label: String
        let error: any Error & Sendable
        let expected: ServiceDocumentScan.ScanOutcome
        var testDescription: String { label }
    }

    static let rows: [Row] = [
        Row(label: "client timeout", error: URLError(.timedOut), expected: .tooLarge),
        Row(label: "server not running", error: RcloneError.serverNotRunning, expected: .retryInCall),
        Row(label: "connection refused", error: URLError(.cannotConnectToHost), expected: .retryInCall),
        Row(label: "a credential rotation", error: rcError("unauthorized", status: 401), expected: .retryInCall),
        Row(label: "the scanned folder is gone", error: rcError("directory not found", status: 404),
            expected: .removal(.alreadyGone)),
        Row(label: "Drive's 404 text can be a subfolder",
            error: rcError("googleapi: Error 404: File not found: X., notFound"), expected: .removal(.refused)),
        Row(label: "permission text",
            error: rcError("googleapi: Error 403: no access, insufficientFilePermissions"), expected: .removal(.refused)),
        Row(label: "rate limit", error: rcError("googleapi: Error 403: Rate Limit Exceeded, rateLimitExceeded"),
            expected: .removal(.transient)),
        Row(label: "connection lost", error: URLError(.networkConnectionLost), expected: .removal(.transient)),
        Row(label: "a lost job", error: RcloneJobLostError(jobID: 1), expected: .removal(.transient)),
        Row(label: "a cancelled call", error: URLError(.cancelled), expected: .removal(.cancelled)),
    ]

    @Test(arguments: rows)
    func outcome(row: Row) {
        #expect(ServiceDocumentScan.outcome(of: row.error) == row.expected)
    }
}

/// A client whose recursive listings can be scripted: errors first, then a tree.
private final class ScanClient: DomainRclone, @unchecked Sendable {
    /// The arguments of one `listFiles` call.
    struct Listing: Equatable {
        let fs: String
        let remote: String
        let recurse: Bool
        let filesOnly: Bool
        let hashTypes: [String]
        let timeout: TimeInterval?
    }

    private struct State {
        var listings: [Listing] = []
        var items: [String: FileItem] = [:]
        var tree: [FileItem] = []
        var errors: [any Error & Sendable] = []
        var recursiveListings = 0
        var shallowListings = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func stubItem(_ path: String, _ item: FileItem) { state.withLock { $0.items[path] = item } }
    func stubTree(_ files: [FileItem]) { state.withLock { $0.tree = files } }
    func failNext(_ errors: [any Error & Sendable]) { state.withLock { $0.errors = errors } }
    var listings: [Listing] { state.withLock { $0.listings } }
    var recursiveListings: Int { state.withLock { $0.recursiveListings } }
    var shallowListings: Int { state.withLock { $0.shallowListings } }

    func listFiles(
        fs: String, remote: String, recurse: Bool, filesOnly: Bool, hashTypes: [String], timeout: TimeInterval?
    ) async throws -> [FileItem] {
        try state.withLock { state in
            state.listings.append(Listing(
                fs: fs, remote: remote, recurse: recurse, filesOnly: filesOnly, hashTypes: hashTypes, timeout: timeout))
            guard recurse else {
                state.shallowListings += 1
                return []
            }
            state.recursiveListings += 1
            if !state.errors.isEmpty { throw state.errors.removeFirst() }
            return state.tree
        }
    }

    func item(fs: String, remote: String, hashTypes: [String]) async throws -> FileItem? {
        state.withLock { $0.items[remote] }
    }
    func search(fs: String, query: String, hashTypes: [String]) async throws -> [FileItem] { [] }
    func combineUpstreams(fs: String) async throws -> [CombineUpstream]? { nil }
    func publicLinkLocation(fs: String, remote: String) async throws -> (fs: String, remote: String) { (fs, remote) }
}

private func file(_ path: String, size: Int64, mime: String = "text/plain", md5: String? = nil) -> FileItem {
    FileItem(path: path, name: (path as NSString).lastPathComponent, size: size, mimeType: mime, modTime: nil,
             isDir: false, fileID: nil, qualifiedRemotePath: path, hashes: md5.map { ["md5": $0] })
}

private let driveEntries: [String: CloudCapabilities.Entry] = [
    "gdrive": .init(shareLinks: true, backendType: "drive", schemaVersion: 1),
    "s3": .init(shareLinks: false, backendType: "s3", schemaVersion: 1),
]

private final class RetryLog: @unchecked Sendable {
    private let beforeRetries = OSAllocatedUnfairLock(initialState: [Int]())
    var count: Int { beforeRetries.withLock { $0.count } }
    func record(_ attempt: Int) { beforeRetries.withLock { $0.append(attempt) } }
}

/// The write retry loop `withWriteRetry` runs, with no sleeping and a recording `beforeRetry`.
private func writeRetry<T: Sendable>(
    _ log: RetryLog, _ body: @Sendable () async throws -> T
) async throws -> T {
    try await RetryPolicy.run(
        kind: .write, maxAttempts: 5, operation: "test.scan",
        logger: Logger(subsystem: "test", category: "scan"),
        beforeRetry: { log.record($0) }, sleep: { _ in }
    ) { _ in try await body() }
}

@Suite("ServiceDocumentScan")
struct ServiceDocumentScanTests {
    private func domainFS(_ client: ScanClient, remote: String = "gdrive") -> DomainFS {
        DomainFS(client: client, remoteName: remote, entries: driveEntries)
    }

    @Test func aDocumentInTheTreeBlocks() async throws {
        let client = ScanClient()
        client.stubTree([file("d/a.txt", size: 3, md5: "x"), file("d/sub/Doc.docx", size: -1)])
        let verdict = try await ServiceDocumentScan.check(domainFS: domainFS(client), path: "d")
        #expect(verdict == .blocked(.holdsDocument))
    }

    @Test func plainFilesAreClean() async throws {
        let client = ScanClient()
        client.stubTree([file("d/a.txt", size: 3, md5: "x")])
        #expect(try await ServiceDocumentScan.check(domainFS: domainFS(client), path: "d") == .clean)
    }

    @Test func aPlainWeblocWithAnMD5IsNotADocument() async throws {
        let client = ScanClient()
        client.stubTree([file("d/Safari.webloc", size: 120, mime: "application/x-link-webloc", md5: "abc")])
        #expect(try await ServiceDocumentScan.check(domainFS: domainFS(client), path: "d") == .clean)
        let form = file("d/Form.webloc", size: 120, mime: "application/x-link-webloc")
        client.stubTree([form])
        #expect(try await ServiceDocumentScan.check(domainFS: domainFS(client), path: "d") == .blocked(.holdsDocument))
    }

    @Test func listsOnceRecursively() async throws {
        let client = ScanClient()
        _ = try await ServiceDocumentScan.check(domainFS: domainFS(client), path: "d")
        #expect(client.recursiveListings == 1)
        #expect(client.shallowListings == 0)
    }

    @Test func errorsSettleIntoVerdicts() async throws {
        let cases: [(error: any Error & Sendable, verdict: ServiceDocumentScan.Verdict)] = [
            (URLError(.timedOut), .blocked(.tooLarge)),
            (rcError("googleapi: Error 403: no access, insufficientFilePermissions"), .blocked(.unreadable)),
            (rcError("googleapi: Error 404: File not found: X., notFound"), .blocked(.unreadable)),
            (rcError("directory not found", status: 404), .gone),
        ]
        for (error, verdict) in cases {
            let client = ScanClient()
            client.failNext([error])
            #expect(try await ServiceDocumentScan.check(domainFS: domainFS(client), path: "d") == verdict, "\(error)")
        }
    }

    @Test func notSentIsRethrownUnchanged() async {
        let client = ScanClient()
        client.failNext([RcloneError.serverNotRunning])
        await #expect(throws: RcloneError.self) {
            try await ServiceDocumentScan.check(domainFS: domainFS(client), path: "d")
        }
    }

    @Test func transientBecomesServerUnreachable() async {
        let client = ScanClient()
        client.failNext([rcError("write tcp: network is unreachable")])
        var thrown: NSFileProviderError?
        do {
            _ = try await ServiceDocumentScan.check(domainFS: domainFS(client), path: "d")
        } catch let error as NSFileProviderError {
            thrown = error
        } catch {}
        #expect(thrown?.code == .serverUnreachable)
    }

    @Test func cancelledStaysCancelled() async {
        let client = ScanClient()
        client.failNext([URLError(.cancelled)])
        await #expect(throws: CancellationError.self) {
            try await ServiceDocumentScan.check(domainFS: domainFS(client), path: "d")
        }
    }

    // MARK: Under the write retry loop

    @Test func aTimeoutIsListedOnceNotRetried() async throws {
        let client = ScanClient()
        client.failNext([URLError(.timedOut), URLError(.timedOut)])
        let log = RetryLog()
        let verdict = try await writeRetry(log) { try await ServiceDocumentScan.check(domainFS: domainFS(client), path: "d") }
        #expect(verdict == .blocked(.tooLarge))
        #expect(client.recursiveListings == 1)
        #expect(log.count == 0)
    }

    @Test func offlineIsServerUnreachableAfterOneListing() async {
        let client = ScanClient()
        client.failNext([rcError("... network is unreachable"), rcError("... network is unreachable")])
        let log = RetryLog()
        var thrown: NSFileProviderError?
        do {
            _ = try await writeRetry(log) { try await ServiceDocumentScan.check(domainFS: domainFS(client), path: "d") }
        } catch let error as NSFileProviderError {
            thrown = error
        } catch {}
        #expect(thrown?.code == .serverUnreachable)
        #expect(client.recursiveListings == 1)
        #expect(log.count == 0)
    }

    @Test func aCredentialRotationIsRetriedOnceInTheCall() async throws {
        let client = ScanClient()
        client.stubTree([file("d/a.txt", size: 3, md5: "x")])
        client.failNext([rcError("unauthorized", status: 401)])
        let log = RetryLog()
        let verdict = try await writeRetry(log) { try await ServiceDocumentScan.check(domainFS: domainFS(client), path: "d") }
        #expect(verdict == .clean)
        #expect(client.recursiveListings == 2)
        #expect(log.count == 1)
    }

    @Test func aPermissionFailureIsListedOnce() async throws {
        let client = ScanClient()
        client.failNext([rcError("googleapi: Error 403: ..., insufficientFilePermissions")])
        let log = RetryLog()
        let verdict = try await writeRetry(log) { try await ServiceDocumentScan.check(domainFS: domainFS(client), path: "d") }
        #expect(verdict == .blocked(.unreadable))
        #expect(client.recursiveListings == 1)
        #expect(log.count == 0)
    }

    // MARK: What the listing asks rclone for

    @Test func theScanListsRecursivelyForFilesOnlyWithTheDriveHashAndTheListTimeout() async throws {
        let client = ScanClient()
        _ = try await ServiceDocumentScan.check(domainFS: domainFS(client), path: "d")
        let listing = try #require(client.listings.first)
        #expect(client.listings.count == 1)
        #expect(listing.recurse && listing.filesOnly)
        #expect(listing.hashTypes == ["md5"])
        #expect(listing.timeout == DomainFS.listTimeout)
        #expect(listing.remote == "d")
    }

    @Test func otherBackendsAskForNoHash() async throws {
        let client = ScanClient()
        let entries: [String: CloudCapabilities.Entry] = [
            "dbx": .init(shareLinks: false, backendType: "dropbox", schemaVersion: 1),
        ]
        _ = try await DomainFS(client: client, remoteName: "dbx", entries: entries).listTree("d")
        #expect(client.listings.first?.hashTypes == [])
    }

    @Test func aFolderThatRoutesNowhereIsRefusedBeforeAnyListing() async {
        let client = ScanClient()
        let entries: [String: CloudCapabilities.Entry] = [
            "comb": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["g": "gdrive:"],
                          backendType: "combine", schemaVersion: 1),
        ]
        await #expect(throws: DomainFSRefusal.self) {
            _ = try await DomainFS(client: client, remoteName: "comb", entries: entries).listTree("nope/d")
        }
        #expect(client.listings.isEmpty)
    }

    // MARK: Where a document is deleted

    @Test func theTrashLocationForcesTheTrashEvenOverUseTrashFalse() throws {
        let entries: [String: CloudCapabilities.Entry] = [
            "gdrive": .init(shareLinks: true, backendType: "drive", schemaVersion: 1),
        ]
        let domainFS = DomainFS(client: ScanClient(), remoteName: "gdrive", entries: entries, applyingOverrides: true)
        let location = try ServiceDocumentRemoval.trashLocation(domainFS: domainFS, path: "Doc.docx")
        #expect(location.fs.contains("use_trash='true'"))
        #expect(location.remote == "Doc.docx")
    }

    @Test func theTrashLocationThroughAnAliasLandsOnTheDriveLeaf() throws {
        let entries: [String: CloudCapabilities.Entry] = [
            "gdrive": .init(shareLinks: true, backendType: "drive", schemaVersion: 1),
            "myalias": .init(shareLinks: true, backendType: "alias", aliasTarget: "gdrive,use_trash=false:Base", schemaVersion: 1),
        ]
        let domainFS = DomainFS(client: ScanClient(), remoteName: "myalias", entries: entries, applyingOverrides: true)
        let location = try ServiceDocumentRemoval.trashLocation(domainFS: domainFS, path: "Doc.docx")
        #expect(location.fs.hasPrefix("gdrive,"))
        #expect(location.fs.contains("use_trash='true'"))
        #expect(!location.fs.contains("use_trash=false"))
        #expect(!location.fs.contains("myalias"))
        #expect(location.qualified.hasSuffix(":Base/Doc.docx"))
    }

    // MARK: Which moves are scanned

    @Test func onlyAMoveAcrossMembersOutOfABackendThatCanHoldDocumentsIsScanned() {
        let drive = MemberLeaf(backendType: "drive", identity: "gdrive")
        let otherDrive = MemberLeaf(backendType: "drive", identity: "gdrive,shared_with_me")
        let s3 = MemberLeaf(backendType: "s3", identity: "s3")
        func needed(_ from: String, _ to: String, _ source: MemberLeaf, _ destination: MemberLeaf) -> Bool {
            ServiceDocumentScan.isNeeded(forMoveFrom: from, to: to, sourceLeaf: source, destinationLeaf: destination)
        }
        #expect(needed("a/x", "b/x", drive, otherDrive))
        #expect(needed("a/x", "b/x", drive, s3))
        #expect(needed("a/x", "b/x", .unresolved, drive))
        #expect(!needed("a/x", "b/x", drive, drive))
        #expect(!needed("a/x", "a/y", drive, otherDrive))
        #expect(!needed("a/x", "b/x", s3, drive))
    }

    @Test func aliasOverTheSameDriveIsTheSameMember() throws {
        let entries: [String: CloudCapabilities.Entry] = [
            "gdrive": .init(shareLinks: true, backendType: "drive", schemaVersion: 1),
            "myalias": .init(shareLinks: true, backendType: "alias", aliasTarget: "gdrive:Base", schemaVersion: 1),
            "comb": .init(shareLinks: false, fixedTopLevel: true,
                          memberTargets: ["a": "myalias:", "w": "gdrive:Work"], backendType: "combine", schemaVersion: 1),
        ]
        let router = MemberRouter(remoteName: "comb", entries: entries)
        #expect(!ServiceDocumentScan.isNeeded(
            forMoveFrom: "a/F", to: "w/F",
            sourceLeaf: router.routing("a/F").leaf, destinationLeaf: router.routing("w/F").leaf))
    }
}

// MARK: - Folder moves

@Suite("ServiceDocumentScan folder move")
struct FolderMoveScanTests {
    private static let entries: [String: CloudCapabilities.Entry] = [
        "gdrive": .init(shareLinks: true, backendType: "drive", schemaVersion: 1),
        "comb": .init(shareLinks: false, fixedTopLevel: true,
                      memberTargets: ["g": "gdrive:", "h": "gdrive,shared_with_me=true:", "s": "s3:b", "t": "s3:c"],
                      backendType: "combine", schemaVersion: 1),
        "s3": .init(shareLinks: false, backendType: "s3", schemaVersion: 1),
    ]

    private struct Run {
        let verdict: ServiceDocumentScan.MoveVerdict?
        let thrown: (any Error)?
        let client: ScanClient
        let retries: RetryLog
        let finishedAsked: OSAllocatedUnfairLock<Int>
    }

    /// Runs `checkFolderMove` as `scanFolderMove` does: the scan under the
    /// write retry loop. `finished` is what the resume check answers.
    private func run(
        from: String = "g/Folder", to: String = "h/Folder", pending: String? = nil, finished: Bool = false,
        client: ScanClient = ScanClient()
    ) async -> Run {
        let retries = RetryLog()
        let asked = OSAllocatedUnfairLock(initialState: 0)
        let domainFS = DomainFS(client: client, remoteName: "comb", entries: Self.entries)
        var verdict: ServiceDocumentScan.MoveVerdict?
        var thrown: (any Error)?
        do {
            verdict = try await ServiceDocumentScan.checkFolderMove(
                from: from, to: to, resumingTo: pending, domainFS: domainFS,
                finished: { _ in asked.withLock { $0 += 1 }; return finished },
                retryingScan: { scan in try await writeRetry(retries) { try await scan() } })
        } catch {
            thrown = error
        }
        return Run(verdict: verdict, thrown: thrown, client: client, retries: retries, finishedAsked: asked)
    }

    @Test func aFolderHoldingADocumentIsBlocked() async {
        let client = ScanClient()
        client.stubTree([file("Folder/Doc.docx", size: -1)])
        let result = await run(client: client)
        #expect(result.verdict == .blocked(.holdsDocument))
    }

    @Test(arguments: [
        ("a timeout", URLError(.timedOut) as any Error & Sendable, ServiceDocumentScan.MoveVerdict.blocked(.tooLarge)),
        ("a refusal", rcError("googleapi: Error 403: x, insufficientFilePermissions"), .blocked(.unreadable)),
        ("Drive's 404 text", rcError("googleapi: Error 404: File not found: X., notFound"), .blocked(.unreadable)),
    ])
    func aFailedScanHandsBackAfterOneListing(
        _ label: String, _ error: any Error & Sendable, _ verdict: ServiceDocumentScan.MoveVerdict
    ) async {
        let client = ScanClient()
        client.failNext([error, error])
        let result = await run(client: client)
        #expect(result.verdict == verdict, "\(label)")
        #expect(client.recursiveListings == 1, "\(label)")
        #expect(result.retries.count == 0, "\(label)")
    }

    @Test func rclonesStatus404MeansTheFolderIsGone() async {
        let client = ScanClient()
        client.failNext([rcError("directory not found", status: 404)])
        #expect(await run(client: client).verdict == .gone)
    }

    @Test func aTransientFailureIsServerUnreachableAfterOneListing() async {
        let client = ScanClient()
        client.failNext([rcError("... network is unreachable"), rcError("... network is unreachable")])
        let result = await run(client: client)
        #expect((result.thrown as? NSFileProviderError)?.code == .serverUnreachable)
        #expect(client.recursiveListings == 1)
        #expect(result.retries.count == 0)
    }

    @Test func anEngineThatWasAsleepIsRetriedOnceInTheCall() async {
        let client = ScanClient()
        client.stubTree([file("Folder/a.txt", size: 3, md5: "x")])
        client.failNext([RcloneError.serverNotRunning])
        let result = await run(client: client)
        #expect(result.verdict == .proceed)
        #expect(result.retries.count == 1)
        #expect(client.recursiveListings == 2)
    }

    @Test func aResumedMoveThatFinishedIsNotScanned() async {
        let result = await run(pending: "h/Folder", finished: true)
        #expect(result.verdict == .alreadyMoved(to: "h/Folder"))
        #expect(result.client.listings.isEmpty)
    }

    @Test func aResumedMoveThatIsNotFinishedIsScanned() async {
        let result = await run(pending: "h/Folder 2", finished: false)
        #expect(result.verdict == .proceed)
        #expect(result.finishedAsked.withLock { $0 } == 1)
        #expect(result.client.recursiveListings == 1)
    }

    @Test func ordinaryAndSameMemberMovesAreNotScanned() async {
        let cases = [
            (from: "s/Folder", to: "t/Folder"),  // S3 holds no documents
            (from: "g/Folder", to: "g/Other"),  // same member
            (from: "g/a/Folder", to: "g/b/Folder"),
        ]
        for move in cases {
            let result = await run(from: move.from, to: move.to, pending: "x", finished: true)
            #expect(result.verdict == .proceed, "\(move)")
            #expect(result.client.listings.isEmpty, "\(move)")
            #expect(result.finishedAsked.withLock { $0 } == 0, "\(move): no resume check without a scan")
        }
    }
}

// MARK: - DeleteGate

private final class GateCalls: @unchecked Sendable {
    private struct State {
        var deletedFs: [String] = []
        var purges: [String] = []
        var blocked: [ServiceDocumentScan.Reason] = []
        var deleteErrors: [any Error & Sendable] = []
        var purgeErrors: [any Error & Sendable] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    var deletedFs: [String] { state.withLock { $0.deletedFs } }
    var purges: [String] { state.withLock { $0.purges } }
    var blocked: [ServiceDocumentScan.Reason] { state.withLock { $0.blocked } }
    func failDeletes(with error: any Error & Sendable) { state.withLock { $0.deleteErrors = [error] } }
    func delete(_ location: MemberLocation) throws {
        try state.withLock {
            $0.deletedFs.append(location.qualified)
            if let error = $0.deleteErrors.first { throw error }
        }
    }
    /// The next purges fail with these errors, one each.
    func failPurges(with errors: [any Error & Sendable]) { state.withLock { $0.purgeErrors = errors } }
    func purge(_ location: MemberLocation) throws {
        try state.withLock {
            $0.purges.append(location.remote)
            if !$0.purgeErrors.isEmpty { throw $0.purgeErrors.removeFirst() }
        }
    }
    func block(_ reason: ServiceDocumentScan.Reason) { state.withLock { $0.blocked.append(reason) } }
}

@Suite("DeleteGate service documents")
struct DeleteGateServiceDocumentTests {
    private static let entries: [String: CloudCapabilities.Entry] = [
        "gdrive": .init(shareLinks: true, backendType: "drive", schemaVersion: 1),
        "myalias": .init(shareLinks: true, backendType: "alias", aliasTarget: "gdrive:Base", schemaVersion: 1),
        "plainfs": .init(shareLinks: false, backendType: "s3", schemaVersion: 1),
    ]
    private static let t = Date(timeIntervalSince1970: 1_700_000_000)

    private static func doc(_ path: String, modTime: Date? = t) -> FileItem {
        FileItem(path: path, name: (path as NSString).lastPathComponent, size: -1, mimeType: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
                 modTime: modTime, isDir: false, fileID: "id", qualifiedRemotePath: path)
    }

    private static func folder(_ path: String) -> FileItem {
        FileItem(path: path, name: (path as NSString).lastPathComponent, size: -1, mimeType: "inode/directory",
                 modTime: t, isDir: true, fileID: nil, qualifiedRemotePath: path)
    }

    private struct Result {
        var thrown: (any Error)?
        let calls: GateCalls
        let retries = RetryLog()
    }

    private func run(
        _ client: ScanClient, remote: String = "gdrive", path: String, base: Data,
        calls: GateCalls = GateCalls(), once: FolderScanOnce = FolderScanOnce(), snapshot: [SyncedItemRecord]? = nil
    ) async -> Result {
        let domainFS = DomainFS(client: client, remoteName: remote, entries: Self.entries, applyingOverrides: true)
        let deletion = ServiceDocumentDeletion(onBlocked: { calls.block($0) }, scanOnce: once)
        var result = Result(calls: calls)
        do {
            // As `deleteItem` runs it, under the write retry loop.
            try await writeRetry(result.retries) {
                try await DeleteGate.run(
                    domainFS: domainFS, path: path, baseContentVersion: base, snapshot: { snapshot },
                    serviceDocuments: deletion, deleteFile: { try calls.delete($0) }, purge: { try calls.purge($0) })
            }
        } catch {
            result.thrown = error
        }
        return result
    }

    @Test func aFreshDocumentGoesToTheTrashOnTheForcedTrashFs() async {
        let client = ScanClient()
        let document = Self.doc("Base/Doc.docx")
        client.stubItem("Base/Doc.docx", document)
        let result = await run(client, path: "Base/Doc.docx", base: document.contentVersion)
        #expect(result.thrown == nil)
        #expect(result.calls.deletedFs.count == 1)
        #expect(result.calls.deletedFs[0].contains("use_trash='true'"))
        #expect(result.calls.deletedFs[0].hasSuffix(":Base/Doc.docx"))
    }

    @Test func throughAnAliasTheTrashParameterLandsOnTheDriveLeaf() async {
        let client = ScanClient()
        let document = Self.doc("Doc.docx")
        client.stubItem("Doc.docx", document)
        let result = await run(client, remote: "myalias", path: "Doc.docx", base: document.contentVersion)
        #expect(result.thrown == nil)
        let deleted = result.calls.deletedFs
        #expect(deleted.count == 1)
        #expect(deleted[0].hasPrefix("gdrive,"))
        #expect(deleted[0].contains("use_trash='true'"))
        #expect(deleted[0].hasSuffix(":Base/Doc.docx"))
        #expect(!deleted[0].contains("myalias"))
    }

    @Test func aStaleDocumentIsRejectedWithTheItem() async {
        let client = ScanClient()
        let base = Self.doc("Doc.docx")
        client.stubItem("Doc.docx", Self.doc("Doc.docx", modTime: Self.t.addingTimeInterval(60)))
        let result = await run(client, path: "Doc.docx", base: base.contentVersion)
        #expect((result.thrown as? DeleteRejected)?.item.path == "Doc.docx")
        #expect(result.calls.deletedFs.isEmpty)
    }

    @Test func anUnresolvedBackendIsRejectedWithoutADelete() async {
        let client = ScanClient()
        let document = Self.doc("Doc.docx")
        client.stubItem("Doc.docx", document)
        let result = await run(client, remote: "unknown", path: "Doc.docx", base: document.contentVersion)
        #expect((result.thrown as? DeleteRejected)?.item.path == "Doc.docx")
        #expect(result.calls.deletedFs.isEmpty)
    }

    @Test func aRefusedDeleteIsRejectedWithTheItemAfterOneAttempt() async {
        let client = ScanClient()
        let document = Self.doc("Doc.docx")
        client.stubItem("Doc.docx", document)
        let calls = GateCalls()
        calls.failDeletes(with: rcError("can't delete safely - has multiple parents"))
        let result = await run(client, path: "Doc.docx", base: document.contentVersion, calls: calls)
        #expect((result.thrown as? DeleteRejected)?.item.path == "Doc.docx")
        #expect(calls.deletedFs.count == 1)
        #expect(result.retries.count == 0)
    }

    @Test func drivesNotFoundTextIsSuccess() async {
        let client = ScanClient()
        let document = Self.doc("Doc.docx")
        client.stubItem("Doc.docx", document)
        let calls = GateCalls()
        calls.failDeletes(with: rcError("googleapi: Error 404: File not found: X., notFound"))
        let result = await run(client, path: "Doc.docx", base: document.contentVersion, calls: calls)
        #expect(result.thrown == nil)
    }

    @Test func aTransientFailureIsRethrownUnchanged() async throws {
        let client = ScanClient()
        let document = Self.doc("Doc.docx")
        client.stubItem("Doc.docx", document)
        let calls = GateCalls()
        let failure = rcError("googleapi: Error 503: Service Unavailable, backendError")
        calls.failDeletes(with: failure)
        let result = await run(client, path: "Doc.docx", base: document.contentVersion, calls: calls)
        #expect(ErrorSignals.rcloneText(try #require(result.thrown)) == ErrorSignals.rcloneText(failure))
        #expect(calls.deletedFs.count == 1, "a 500 is never retried by a write")
        #expect(result.retries.count == 0)
    }

    @Test func aCancelledDeleteIsCancellation() async {
        let client = ScanClient()
        let document = Self.doc("Doc.docx")
        client.stubItem("Doc.docx", document)
        let calls = GateCalls()
        calls.failDeletes(with: URLError(.cancelled))
        let result = await run(client, path: "Doc.docx", base: document.contentVersion, calls: calls)
        #expect(result.thrown is CancellationError)
    }

    // MARK: Folders

    @Test func aFolderWithADocumentIsRejectedAndNeverPurged() async {
        let client = ScanClient()
        let dir = Self.folder("d")
        client.stubItem("d", dir)
        client.stubTree([Self.doc("d/Doc.docx")])
        let result = await run(client, path: "d", base: dir.contentVersion)
        #expect((result.thrown as? DeleteRejected)?.item.path == "d")
        #expect(result.calls.purges.isEmpty)
        #expect(result.calls.blocked == [.holdsDocument])
    }

    @Test func aCleanFolderIsPurged() async {
        let client = ScanClient()
        let dir = Self.folder("d")
        client.stubItem("d", dir)
        client.stubTree([file("d/a.txt", size: 3, md5: "x"), file("d/Safari.webloc", size: 9, mime: "application/x-link-webloc", md5: "y")])
        let result = await run(client, path: "d", base: dir.contentVersion)
        #expect(result.thrown == nil)
        #expect(result.calls.purges == ["d"])
    }

    @Test func foldersOnOtherBackendsAreNotScanned() async {
        let client = ScanClient()
        let dir = Self.folder("d")
        client.stubItem("d", dir)
        let result = await run(client, remote: "plainfs", path: "d", base: dir.contentVersion)
        #expect(result.thrown == nil)
        #expect(client.recursiveListings == 0)
        #expect(result.calls.purges == ["d"])
    }

    @Test func aScanThatTimesOutRejectsTheFolderAfterOneListing() async {
        let client = ScanClient()
        let dir = Self.folder("d")
        client.stubItem("d", dir)
        client.failNext([URLError(.timedOut)])
        let result = await run(client, path: "d", base: dir.contentVersion)
        #expect((result.thrown as? DeleteRejected)?.item.path == "d")
        #expect(result.calls.blocked == [.tooLarge])
        #expect(result.calls.purges.isEmpty)
        #expect(client.recursiveListings == 1)
        #expect(result.retries.count == 0)
    }

    @Test func anUnreadableSubfolderRejectsTheFolder() async {
        let client = ScanClient()
        let dir = Self.folder("d")
        client.stubItem("d", dir)
        client.failNext([rcError("googleapi: Error 403: x, insufficientFilePermissions")])
        let result = await run(client, path: "d", base: dir.contentVersion)
        #expect((result.thrown as? DeleteRejected)?.item.path == "d")
        #expect(result.calls.blocked == [.unreadable])
        #expect(result.calls.purges.isEmpty)
    }

    @Test func drivesNotFoundTextInAScanRejectsInsteadOfPurging() async {
        let client = ScanClient()
        let dir = Self.folder("d")
        client.stubItem("d", dir)
        client.failNext([rcError("googleapi: Error 404: File not found: X., notFound")])
        let result = await run(client, path: "d", base: dir.contentVersion)
        #expect((result.thrown as? DeleteRejected)?.item.path == "d")
        #expect(result.calls.purges.isEmpty)
    }

    @Test func aMissingFolderInTheScanIsSuccessWithoutPurging() async {
        let client = ScanClient()
        let dir = Self.folder("d")
        client.stubItem("d", dir)
        client.failNext([rcError("directory not found", status: 404)])
        let result = await run(client, path: "d", base: dir.contentVersion)
        #expect(result.thrown == nil)
        #expect(result.calls.purges.isEmpty)
    }

    @Test func offlineDuringTheScanIsServerUnreachable() async {
        let client = ScanClient()
        let dir = Self.folder("d")
        client.stubItem("d", dir)
        client.failNext([rcError("... network is unreachable")])
        let result = await run(client, path: "d", base: dir.contentVersion)
        #expect((result.thrown as? NSFileProviderError)?.code == .serverUnreachable)
        #expect(result.calls.purges.isEmpty)
        #expect(client.recursiveListings == 1)
        #expect(result.retries.count == 0)
    }

    @Test func aCancelledScanIsCancellation() async {
        let client = ScanClient()
        let dir = Self.folder("d")
        client.stubItem("d", dir)
        client.failNext([URLError(.cancelled)])
        let result = await run(client, path: "d", base: dir.contentVersion)
        #expect(result.thrown is CancellationError)
    }

    @Test func aCleanScanIsNotRepeatedWhenAPurgeJobIsLostAndRetried() async {
        let client = ScanClient()
        let dir = Self.folder("d")
        client.stubItem("d", dir)
        let calls = GateCalls()
        // The first purge job is lost after a clean scan.
        calls.failPurges(with: [RcloneJobLostError(jobID: 1)])
        let result = await run(client, path: "d", base: dir.contentVersion, calls: calls)
        #expect(result.thrown == nil)
        #expect(calls.purges == ["d", "d"])
        #expect(result.retries.count == 1)
        #expect(client.recursiveListings == 1)
    }

    @Test func aCredentialRotationDuringThePurgeIsRetriedOnceWithoutAnotherScan() async {
        let client = ScanClient()
        let dir = Self.folder("d")
        client.stubItem("d", dir)
        let calls = GateCalls()
        calls.failPurges(with: [rcError("unauthorized", status: 401)])
        let result = await run(client, path: "d", base: dir.contentVersion, calls: calls)
        #expect(result.thrown == nil)
        #expect(calls.purges == ["d", "d"])
        #expect(result.retries.count == 1)
        #expect(client.recursiveListings == 1)
    }

    @Test func aCredentialRotationBeforeTheScanRepeatsTheScanAndThenPurges() async {
        let client = ScanClient()
        let dir = Self.folder("d")
        client.stubItem("d", dir)
        client.failNext([rcError("unauthorized", status: 401)])
        let result = await run(client, path: "d", base: dir.contentVersion)
        #expect(result.thrown == nil)
        #expect(client.recursiveListings == 2)
        #expect(result.retries.count == 1)
        #expect(result.calls.purges == ["d"])
    }

    @Test func aBaseBeforeFirstSyncSkipsTheStaleCheckForADocument() async {
        let client = ScanClient()
        client.stubItem("Doc.docx", Self.doc("Doc.docx"))
        let result = await run(client, path: "Doc.docx", base: NSFileProviderItemVersion.beforeFirstSyncComponent)
        #expect(result.thrown == nil)
        #expect(result.calls.deletedFs.count == 1)
    }
}
