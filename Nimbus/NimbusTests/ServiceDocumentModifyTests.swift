import FileProvider
import Foundation
import RcloneKit
import Testing
import os
@testable import Nimbus

/// Recording `DomainRclone` fake for `ServiceDocumentModifyStep`, stat-count
/// baselines, and `modifyItem` flow tests.
private final class RecordingDomainRclone: DomainRclone, @unchecked Sendable {
    struct Call: Equatable, Sendable {
        let kind: String
        let fs: String
        let remote: String
        let hashTypes: [String]
    }

    private struct State {
        var items: [String: FileItem] = [:]
        var itemsByFs: [String: [String: FileItem]] = [:]
        var lists: [String: [FileItem]] = [:]
        var calls: [Call] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func stubItem(_ remote: String, _ item: FileItem?) {
        state.withLock { $0.items[remote] = item }
    }

    func stubItem(fs: String, remote: String, _ item: FileItem?) {
        state.withLock { $0.itemsByFs[fs, default: [:]][remote] = item }
    }

    func stubList(_ remote: String, _ items: [FileItem]) {
        state.withLock { $0.lists[remote] = items }
    }

    var calls: [Call] { state.withLock { $0.calls } }

    func listFiles(fs: String, remote: String, recurse: Bool, filesOnly: Bool, hashTypes: [String], timeout: TimeInterval?) async throws -> [FileItem] {
        state.withLock {
            $0.calls.append(Call(kind: "list", fs: fs, remote: remote, hashTypes: hashTypes))
            return $0.lists[remote] ?? []
        }
    }

    func item(fs: String, remote: String, hashTypes: [String]) async throws -> FileItem? {
        state.withLock {
            $0.calls.append(Call(kind: "item", fs: fs, remote: remote, hashTypes: hashTypes))
            if let perFs = $0.itemsByFs[fs] {
                return perFs[remote]
            }
            return $0.items[remote]
        }
    }

    func search(fs: String, query: String, hashTypes: [String]) async throws -> [FileItem] { [] }
    func combineUpstreams(fs: String) async throws -> [CombineUpstream]? { nil }
    func publicLinkLocation(fs: String, remote: String) async throws -> (fs: String, remote: String) { (fs, remote) }
}

private enum ModifyFixtures {
    static let t1 = Date(timeIntervalSince1970: 1_700_000_000)
    static let t2 = Date(timeIntervalSince1970: 1_700_000_600)
    static let docxMime = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"

    static func typed(_ type: String, alias: String? = nil) -> CloudCapabilities.Entry {
        .init(shareLinks: type == "drive", backendType: type, aliasTarget: alias, schemaVersion: 1)
    }

    static func combine(_ targets: [String: String]) -> CloudCapabilities.Entry {
        .init(shareLinks: false, fixedTopLevel: true, memberTargets: targets, backendType: "combine", schemaVersion: 1)
    }

    static func file(
        path: String,
        size: Int64,
        mimeType: String = docxMime,
        modTime: Date? = t1,
        isDir: Bool = false,
        fileID: String? = "docID_1",
        hashes: [String: String]? = nil
    ) -> FileItem {
        FileItem(
            path: path,
            name: (path as NSString).lastPathComponent,
            size: size,
            mimeType: mimeType,
            modTime: modTime,
            isDir: isDir,
            fileID: fileID,
            qualifiedRemotePath: path,
            hashes: hashes
        )
    }

    /// Drives the shared decisions `modifyItem` makes before its first write,
    /// in its order: `ServiceDocumentModifyStep.run`, the Mac junk return
    /// (`ModifyItemPreparation.isJunkRename`), then `ModifyItemPreparation.prepare`.
    /// The writes themselves, the fixed-top-level check, `resolveDestination`'s
    /// collision stats and the final stat stay in `Extension.swift` and are
    /// not run here, so recorded rc calls are the reads before the first write.
    struct FlowResult {
        enum Outcome: Equatable {
            case handBack(path: String, shouldFetch: Bool, clearUploadFailure: Bool)
            case writeContents(ServiceDocumentReplace.Request)
            case excludedFromSync
            /// `modifyItem` goes on to write: `move` is what the rename/move
            /// does, `uploadsContents` whether contents are still to upload.
            case prepared(move: ModifyItemPreparation.Move?, uploadsContents: Bool, matchedDownloadedCopy: Bool)
        }

        let outcome: Outcome
        let hashCountByIdentifier: [String: Int]
    }

    /// The write `ServiceDocumentModifyStep` asks for a service document.
    static func writeRequest(
        replaces: Bool,
        source: ServiceDocumentTargetSource = .sourceAtCurrentPath,
        current: String,
        requested: String? = nil,
        renameKind: ServiceDocumentRenameKind = .none
    ) -> ServiceDocumentReplace.Request {
        ServiceDocumentReplace.Request(
            replacesDocument: replaces, targetSource: source, currentPath: current,
            requestedPath: requested ?? current, renameKind: renameKind)
    }

    static func runModifyFlow(
        domainFS: DomainFS,
        currentPath: String,
        newParentPath: String,
        newFilename: String,
        isDirectory: Bool = false,
        changedFields: NSFileProviderItemFields,
        contentsURL: URL? = nil,
        baseContentVersion: Data,
        store: DownloadedSizeStore? = nil,
        runServiceDocStep: Bool = true
    ) async throws -> FlowResult {
        let remoteName = domainFS.remoteName
        let requestedPath = newParentPath.isEmpty ? newFilename : "\(newParentPath)/\(newFilename)"
        let isRenameOrMove = ServiceDocumentPlan.isRenameOrMove(
            changedFields: changedFields, currentPath: currentPath, requestedPath: requestedPath
        )
        var echoRecognizer = DownloadedCopyRecognizer(
            contentsToUpload: changedFields.contains(.contents) ? contentsURL : nil
        )
        var hashCounts: [String: Int] = [:]
        let matchesCopy: (String, URL) throws -> Bool = { id, url in
            hashCounts[id, default: 0] += 1
            guard let store else { return false }
            return try store.matches(id, contentVersion: baseContentVersion, contentsAt: url, domain: remoteName)
        }
        let read: (String) async throws -> FileItem? = { try await domainFS.item($0) }
        func result(_ outcome: FlowResult.Outcome) -> FlowResult {
            FlowResult(outcome: outcome, hashCountByIdentifier: hashCounts)
        }

        var lookup = ModifyItemLookup()
        if runServiceDocStep {
            switch try await ServiceDocumentModifyStep.run(
                domainFS: domainFS,
                currentPath: currentPath,
                requestedPath: requestedPath,
                newFilename: newFilename,
                isDirectory: isDirectory,
                changedFields: changedFields,
                isRenameOrMove: isRenameOrMove,
                baseContentVersion: baseContentVersion,
                echoRecognizer: &echoRecognizer,
                read: read,
                matchesDownloadedCopy: matchesCopy
            ) {
            case .proceed(let stepLookup):
                lookup = stepLookup
            case .handBack(_, let path, _, let shouldFetch, let clearUploadFailure):
                return result(.handBack(path: path, shouldFetch: shouldFetch, clearUploadFailure: clearUploadFailure))
            case .writeContents(let request, _):
                return result(.writeContents(request))
            }
        }

        if ModifyItemPreparation.isJunkRename(changedFields: changedFields, newFilename: newFilename) {
            return result(.excludedFromSync)
        }

        let preparation = try await ModifyItemPreparation.prepare(
            lookup: lookup,
            systemIdentifier: "\(remoteName):\(currentPath)",
            remoteName: remoteName,
            currentPath: currentPath,
            requestedPath: requestedPath,
            newFilename: newFilename,
            isDirectory: isDirectory,
            isRenameOrMove: isRenameOrMove,
            baseContentVersion: baseContentVersion,
            baseIsBeforeFirstSync: false,
            echoRecognizer: &echoRecognizer,
            matchesDownloadedCopy: matchesCopy,
            onEchoMatch: { _ in },
            read: read
        )
        return result(.prepared(
            move: preparation.move,
            uploadsContents: echoRecognizer.contentsToUpload != nil,
            matchedDownloadedCopy: echoRecognizer.matchedDownloadedCopy
        ))
    }
}

// MARK: - ServiceDocumentPlan table

@Suite("ServiceDocumentPlan")
struct ServiceDocumentPlanTests {
    struct Row: Sendable {
        let label: String
        let isServiceDoc: Bool
        let targetSource: ServiceDocumentTargetSource
        let renameKind: ServiceDocumentRenameKind
        let hasNonEchoContents: Bool
        let serverChangedSinceBase: Bool
        var canDeleteDocument = true
        let expected: ServiceDocumentPlan
    }

    @Test func decisionTableCoversEveryRow() {
        let rows: [Row] = [
            Row(label: "ordinary file proceeds",
                isServiceDoc: false, targetSource: .sourceAtCurrentPath, renameKind: .badSuffix,
                hasNonEchoContents: true, serverChangedSinceBase: false,
                expected: .proceed),
            Row(label: "missing target proceeds",
                isServiceDoc: true, targetSource: .missing, renameKind: .badSuffix,
                hasNonEchoContents: false, serverChangedSinceBase: false,
                expected: .proceed),
            Row(label: "unrelated service doc at requestedPath + contents keeps both",
                isServiceDoc: true, targetSource: .unrelatedAtRequestedPath, renameKind: .sameSuffix,
                hasNonEchoContents: true, serverChangedSinceBase: true,
                expected: .keepBoth),
            Row(label: "unrelated service doc at a junk name + contents proceeds (stays on this Mac)",
                isServiceDoc: true, targetSource: .unrelatedAtRequestedPath, renameKind: .junk,
                hasNonEchoContents: true, serverChangedSinceBase: true,
                expected: .proceed),
            Row(label: "unrelated service doc at requestedPath without contents proceeds",
                isServiceDoc: true, targetSource: .unrelatedAtRequestedPath, renameKind: .sameSuffix,
                hasNonEchoContents: false, serverChangedSinceBase: true,
                expected: .proceed),
            Row(label: "allowed same-suffix rename without contents proceeds",
                isServiceDoc: true, targetSource: .sourceAtCurrentPath, renameKind: .sameSuffix,
                hasNonEchoContents: false, serverChangedSinceBase: false,
                expected: .proceed),
            Row(label: "allowed rename + non-echo contents on an unchanged document replaces",
                isServiceDoc: true, targetSource: .sourceAtCurrentPath, renameKind: .sameSuffix,
                hasNonEchoContents: true, serverChangedSinceBase: false,
                expected: .replace),
            Row(label: "post-move retry own doc + allowed rename + echo (no non-echo contents) proceeds",
                isServiceDoc: true, targetSource: .movedOwnDocumentAtRequestedPath, renameKind: .sameSuffix,
                hasNonEchoContents: false, serverChangedSinceBase: false,
                expected: .proceed),
            Row(label: "post-move retry own doc + non-echo contents replaces",
                isServiceDoc: true, targetSource: .movedOwnDocumentAtRequestedPath, renameKind: .sameSuffix,
                hasNonEchoContents: true, serverChangedSinceBase: false,
                expected: .replace),
            Row(label: "in-place non-echo contents on an unchanged document replaces",
                isServiceDoc: true, targetSource: .sourceAtCurrentPath, renameKind: .none,
                hasNonEchoContents: true, serverChangedSinceBase: false,
                expected: .replace),
            Row(label: "in-place non-echo contents on a changed document keeps both",
                isServiceDoc: true, targetSource: .sourceAtCurrentPath, renameKind: .none,
                hasNonEchoContents: true, serverChangedSinceBase: true,
                expected: .keepBoth),
            Row(label: "post-move retry own doc changed since base + contents keeps both",
                isServiceDoc: true, targetSource: .movedOwnDocumentAtRequestedPath, renameKind: .sameSuffix,
                hasNonEchoContents: true, serverChangedSinceBase: true,
                expected: .keepBoth),
            Row(label: "unresolved backend + contents keeps both, never a delete",
                isServiceDoc: true, targetSource: .sourceAtCurrentPath, renameKind: .none,
                hasNonEchoContents: true, serverChangedSinceBase: false, canDeleteDocument: false,
                expected: .keepBoth),
            Row(label: "unresolved backend without contents still hands back",
                isServiceDoc: true, targetSource: .sourceAtCurrentPath, renameKind: .none,
                hasNonEchoContents: false, serverChangedSinceBase: false, canDeleteDocument: false,
                expected: .handBack(shouldFetch: false)),
            Row(label: "Unlock (flags-only) or echo-only hands back",
                isServiceDoc: true, targetSource: .sourceAtCurrentPath, renameKind: .none,
                hasNonEchoContents: false, serverChangedSinceBase: false,
                expected: .handBack(shouldFetch: false)),
            Row(label: "echo-only with newer server version sets shouldFetch",
                isServiceDoc: true, targetSource: .sourceAtCurrentPath, renameKind: .none,
                hasNonEchoContents: false, serverChangedSinceBase: true,
                expected: .handBack(shouldFetch: true)),
            Row(label: "bad suffix rename hands back",
                isServiceDoc: true, targetSource: .sourceAtCurrentPath, renameKind: .badSuffix,
                hasNonEchoContents: false, serverChangedSinceBase: false,
                expected: .handBack(shouldFetch: false)),
            Row(label: "cross-member move hands back",
                isServiceDoc: true, targetSource: .sourceAtCurrentPath, renameKind: .crossMember,
                hasNonEchoContents: false, serverChangedSinceBase: true,
                expected: .handBack(shouldFetch: true)),
            Row(label: "refused rename + non-echo contents replaces",
                isServiceDoc: true, targetSource: .sourceAtCurrentPath, renameKind: .badSuffix,
                hasNonEchoContents: true, serverChangedSinceBase: false,
                expected: .replace),
            Row(label: "cross-member move + non-echo contents replaces",
                isServiceDoc: true, targetSource: .sourceAtCurrentPath, renameKind: .crossMember,
                hasNonEchoContents: true, serverChangedSinceBase: false,
                expected: .replace),
            Row(label: "junk rename hands back",
                isServiceDoc: true, targetSource: .sourceAtCurrentPath, renameKind: .junk,
                hasNonEchoContents: false, serverChangedSinceBase: false,
                expected: .handBack(shouldFetch: false)),
            Row(label: "junk + echo hands back with version check",
                isServiceDoc: true, targetSource: .sourceAtCurrentPath, renameKind: .junk,
                hasNonEchoContents: false, serverChangedSinceBase: true,
                expected: .handBack(shouldFetch: true)),
            Row(label: "junk + non-echo contents replaces",
                isServiceDoc: true, targetSource: .sourceAtCurrentPath, renameKind: .junk,
                hasNonEchoContents: true, serverChangedSinceBase: false,
                expected: .replace),
        ]

        for row in rows {
            let actual = ServiceDocumentPlan.decide(
                isServiceDocument: row.isServiceDoc,
                targetSource: row.targetSource,
                renameKind: row.renameKind,
                hasNonEchoContents: row.hasNonEchoContents,
                serverChangedSinceBase: row.serverChangedSinceBase,
                canDeleteDocument: row.canDeleteDocument
            )
            #expect(actual == row.expected, "\(row.label)")
        }
    }

    @Test func plannerHandsBackOnlyFromSourceAndNeverReplacesWithoutProof() {
        let sources: [ServiceDocumentTargetSource] = [
            .sourceAtCurrentPath, .movedOwnDocumentAtRequestedPath, .unrelatedAtRequestedPath, .missing,
        ]
        let renames: [ServiceDocumentRenameKind] = [.none, .sameSuffix, .badSuffix, .crossMember, .junk]
        let flags = [false, true]
        for isDoc in flags {
            for source in sources {
                for rename in renames {
                    for contents in flags {
                        for changed in flags {
                            for canDelete in flags {
                                let plan = ServiceDocumentPlan.decide(
                                    isServiceDocument: isDoc,
                                    targetSource: source,
                                    renameKind: rename,
                                    hasNonEchoContents: contents,
                                    serverChangedSinceBase: changed,
                                    canDeleteDocument: canDelete
                                )
                                if source != .sourceAtCurrentPath, case .handBack = plan {
                                    Issue.record("planner must never return .handBack unless targetSource is .sourceAtCurrentPath")
                                }
                                let staysOnThisMac = source == .unrelatedAtRequestedPath && rename == .junk
                                if isDoc, contents, source != .missing, !staysOnThisMac {
                                    #expect(plan == .replace || plan == .keepBoth,
                                            "contents never go over a document without a Replace or keeping both")
                                }
                                if plan == .replace {
                                    #expect(isDoc && contents && !changed && canDelete && source != .unrelatedAtRequestedPath,
                                            "a Replace needs our own, unchanged document on a resolved backend")
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @Test func targetSourceRefusesAdoptionForServiceDocOnRefusedRenames() {
        // Source present always wins.
        #expect(ServiceDocumentPlan.targetSource(
            hasSourceAtCurrentPath: true, hasExistingAtRequested: true,
            existingVersionMatchesBase: true, isServiceDocument: true, renameKind: .crossMember
        ) == .sourceAtCurrentPath)

        // Nothing at either path -> missing.
        #expect(ServiceDocumentPlan.targetSource(
            hasSourceAtCurrentPath: false, hasExistingAtRequested: false,
            existingVersionMatchesBase: false, isServiceDocument: false, renameKind: .sameSuffix
        ) == .missing)

        // Allowed rename of a service doc with matching version -> own earlier move.
        #expect(ServiceDocumentPlan.targetSource(
            hasSourceAtCurrentPath: false, hasExistingAtRequested: true,
            existingVersionMatchesBase: true, isServiceDocument: true, renameKind: .sameSuffix
        ) == .movedOwnDocumentAtRequestedPath)

        // Refused renames/moves of a service doc never adopt existingAtRequested even when versions match.
        for refused in [ServiceDocumentRenameKind.crossMember, .badSuffix, .junk] {
            #expect(ServiceDocumentPlan.targetSource(
                hasSourceAtCurrentPath: false, hasExistingAtRequested: true,
                existingVersionMatchesBase: true, isServiceDocument: true, renameKind: refused
            ) == .unrelatedAtRequestedPath, "Refused rename \(refused) must never adopt requestedPath")
        }

        // Version mismatch -> unrelated even for an allowed rename.
        #expect(ServiceDocumentPlan.targetSource(
            hasSourceAtCurrentPath: false, hasExistingAtRequested: true,
            existingVersionMatchesBase: false, isServiceDocument: true, renameKind: .sameSuffix
        ) == .unrelatedAtRequestedPath)

        // Ordinary files may still adopt on cross-member or extension-changing moves.
        for kind in [ServiceDocumentRenameKind.sameSuffix, .crossMember, .badSuffix] {
            #expect(ServiceDocumentPlan.targetSource(
                hasSourceAtCurrentPath: false, hasExistingAtRequested: true,
                existingVersionMatchesBase: true, isServiceDocument: false, renameKind: kind
            ) == .movedOwnDocumentAtRequestedPath)
        }
    }
}

// MARK: - Rename rules & isSameMember

@Suite("ServiceDocument Rename & Member Rules")
struct ServiceDocumentRenameTests {
    @Test func suffixAndAllowsRenameRules() {
        let docx = ModifyFixtures.docxMime
        #expect(ServiceDocumentPolicy.requiredSuffix(filename: "Doc.docx", mimeType: docx) == ".docx")
        #expect(ServiceDocumentPolicy.allowsRename(from: "Doc.docx", to: "Renamed.docx", mimeType: docx))
        #expect(ServiceDocumentPolicy.allowsRename(from: "Doc.docx", to: "doc.docx", mimeType: docx))

        // Case change, different extension, dropped extension, empty stem rejected.
        #expect(!ServiceDocumentPolicy.allowsRename(from: "Doc.docx", to: "Doc.DOCX", mimeType: docx))
        #expect(!ServiceDocumentPolicy.allowsRename(from: "Doc.docx", to: "Doc.txt", mimeType: docx))
        #expect(!ServiceDocumentPolicy.allowsRename(from: "Doc.docx", to: "Doc", mimeType: docx))
        #expect(!ServiceDocumentPolicy.allowsRename(from: "Doc.docx", to: ".docx", mimeType: docx))
        #expect(!ServiceDocumentPolicy.allowsRename(from: "Doc.docx", to: "", mimeType: docx))

        // .link.html requires the full two-part suffix.
        #expect(ServiceDocumentPolicy.requiredSuffix(filename: "Doc.link.html", mimeType: "application/x-link-html") == ".link.html")
        #expect(ServiceDocumentPolicy.allowsRename(from: "Doc.link.html", to: "New.link.html", mimeType: "application/x-link-html"))
        #expect(!ServiceDocumentPolicy.allowsRename(from: "Doc.link.html", to: "Doc.html", mimeType: "application/x-link-html"))
        #expect(!ServiceDocumentPolicy.allowsRename(from: "Doc.link.html", to: ".link.html", mimeType: "application/x-link-html"))

        // show_all_gdocs (application/vnd.google-apps.*): no export extension, titles with dots rename freely.
        #expect(ServiceDocumentPolicy.requiredSuffix(filename: "Q1.2026", mimeType: "application/vnd.google-apps.document") == "")
        #expect(ServiceDocumentPolicy.allowsRename(from: "Q1.2026", to: "Q2", mimeType: "application/vnd.google-apps.document"))
        #expect(!ServiceDocumentPolicy.allowsRename(from: "Q1.2026", to: "", mimeType: "application/vnd.google-apps.document"))
    }

    @Test func isSameMemberTable() throws {
        let entries: [String: CloudCapabilities.Entry] = [
            "gdrive": ModifyFixtures.typed("drive"),
            "myalias": ModifyFixtures.typed("alias", alias: "gdrive:Base"),
            "comb": ModifyFixtures.combine([
                "work": "gdrive:Work",
                "personal": "gdrive:Personal",
                "aliased": "myalias:",
                "shared": "gdrive,shared_with_me=true:",
                "root": "gdrive:",
                "gone": "deleted:",
            ]),
        ]
        let combRouter = MemberRouter(remoteName: "comb", entries: entries)
        let workLeaf = combRouter.routing("work/Doc.docx").leaf
        let personalLeaf = combRouter.routing("personal/Doc.docx").leaf
        let aliasLeaf = combRouter.routing("aliased/Doc.docx").leaf
        let sharedLeaf = combRouter.routing("shared/Doc.docx").leaf
        let rootLeaf = combRouter.routing("root/Doc.docx").leaf
        let goneLeaf = combRouter.routing("gone/Doc.docx").leaf

        #expect(ServiceDocumentPolicy.isSameMember(workLeaf, personalLeaf))
        #expect(ServiceDocumentPolicy.isSameMember(aliasLeaf, workLeaf))
        #expect(!ServiceDocumentPolicy.isSameMember(sharedLeaf, rootLeaf))
        #expect(!ServiceDocumentPolicy.isSameMember(workLeaf, goneLeaf))
        #expect(!ServiceDocumentPolicy.isSameMember(goneLeaf, workLeaf))
        #expect(!ServiceDocumentPolicy.isSameMember(.unresolved, .unresolved))
        #expect(!ServiceDocumentPolicy.isSameMember(.combine, .combine))

        // Standalone Drive remote moving Work/Doc.docx -> Personal/Doc.docx has srcFs == dstFs.
        let driveFS = DomainFS(client: NoopDomainRclone(), remoteName: "gdrive", entries: entries)
        #expect(try driveFS.location("Work/Doc.docx").fs == driveFS.location("Personal/Doc.docx").fs)
    }

    @Test func deletedMemberMoveHandsBackWhileOtherMembersMoveNormally() async throws {
        let entries: [String: CloudCapabilities.Entry] = [
            "gdrive": ModifyFixtures.typed("drive"),
            "comb": ModifyFixtures.combine([
                "work": "gdrive:Work",
                "personal": "gdrive:Personal",
                "gone": "deleted:",
            ]),
        ]
        let doc = ModifyFixtures.file(path: "Doc.docx", size: -1)
        let fake = RecordingDomainRclone()
        fake.stubItem("Doc.docx", doc)
        let domainFS = DomainFS(client: fake, remoteName: "comb", entries: entries)

        // Move under deleted member -> hand back, no move.
        let toDeleted = try await ModifyFixtures.runModifyFlow(
            domainFS: domainFS,
            currentPath: "work/Doc.docx",
            newParentPath: "gone",
            newFilename: "Doc.docx",
            changedFields: [.parentItemIdentifier],
            baseContentVersion: doc.contentVersion
        )
        #expect(toDeleted.outcome == .handBack(path: "work/Doc.docx", shouldFetch: false, clearUploadFailure: false))

        // Move between the cloud's other same-Drive members -> proceeds as on main.
        let toPersonal = try await ModifyFixtures.runModifyFlow(
            domainFS: domainFS,
            currentPath: "work/Doc.docx",
            newParentPath: "personal",
            newFilename: "Doc.docx",
            changedFields: [.parentItemIdentifier],
            baseContentVersion: doc.contentVersion
        )
        #expect(toPersonal.outcome == .prepared(
            move: .file(protectedSuffix: ".docx"), uploadsContents: false, matchedDownloadedCopy: false
        ))
    }

    @Test func unresolvedBackendRenameInPlaceFollowsSuffixOnlyWhileFolderMoveHandsBack() async throws {
        let doc = ModifyFixtures.file(path: "Work/Doc.docx", size: -1)
        let fake = RecordingDomainRclone()
        fake.stubItem("Work/Doc.docx", doc)
        let domainFS = DomainFS(client: fake, remoteName: "mystery", entries: [:])

        // Rename in place keeping extension -> proceeds.
        let okRename = try await ModifyFixtures.runModifyFlow(
            domainFS: domainFS,
            currentPath: "Work/Doc.docx",
            newParentPath: "Work",
            newFilename: "Renamed.docx",
            changedFields: [.filename],
            baseContentVersion: doc.contentVersion
        )
        #expect(okRename.outcome == .prepared(
            move: .file(protectedSuffix: ".docx"), uploadsContents: false, matchedDownloadedCopy: false
        ))

        // Rename in place dropping extension -> hands back.
        let badRename = try await ModifyFixtures.runModifyFlow(
            domainFS: domainFS,
            currentPath: "Work/Doc.docx",
            newParentPath: "Work",
            newFilename: "Renamed.txt",
            changedFields: [.filename],
            baseContentVersion: doc.contentVersion
        )
        #expect(badRename.outcome == .handBack(path: "Work/Doc.docx", shouldFetch: false, clearUploadFailure: false))

        // Move between folders while unresolved -> conservative hand-back (could be an unrouted combine).
        let folderMove = try await ModifyFixtures.runModifyFlow(
            domainFS: domainFS,
            currentPath: "Work/Doc.docx",
            newParentPath: "Personal",
            newFilename: "Doc.docx",
            changedFields: [.parentItemIdentifier],
            baseContentVersion: doc.contentVersion
        )
        #expect(folderMove.outcome == .handBack(path: "Work/Doc.docx", shouldFetch: false, clearUploadFailure: false))
    }
}

// MARK: - Step order, pair lookup, stat counts, modifyItem flow, and case-audit rows

@Suite("ServiceDocumentModifyStep Flow & Stat Counts")
struct ServiceDocumentModifyFlowTests {
    private static let entries: [String: CloudCapabilities.Entry] = [
        "gdrive": ModifyFixtures.typed("drive"),
        "s3": ModifyFixtures.typed("s3"),
        "sftp": ModifyFixtures.typed("sftp"),
        "dropbox": ModifyFixtures.typed("dropbox"),
        "comb": ModifyFixtures.combine([
            "g": "gdrive:",
            "s": "s3:b",
        ]),
    ]

    private static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nimbus-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func postMoveRetryWithEchoProceedsAsAlreadyMovedAndHashesOncePerIdentifier() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("local.docx")
        try Data("exported bytes".utf8).write(to: fileURL)

        let docAtRequested = ModifyFixtures.file(path: "New.docx", size: -1)
        let baseVersion = docAtRequested.contentVersion
        let store = DownloadedSizeStore(directory: dir.appendingPathComponent("store", isDirectory: true))
        // Earlier attempt already moved the file and its store entry to `New.docx`.
        try store.record("gdrive:New.docx", contentVersion: baseVersion, contentsAt: fileURL, domain: "gdrive")

        let fake = RecordingDomainRclone()
        fake.stubItem("Doc.docx", nil)
        fake.stubItem("New.docx", docAtRequested)
        let domainFS = DomainFS(client: fake, remoteName: "gdrive", entries: Self.entries)

        let result = try await ModifyFixtures.runModifyFlow(
            domainFS: domainFS,
            currentPath: "Doc.docx",
            newParentPath: "",
            newFilename: "New.docx",
            changedFields: [.filename, .contents],
            contentsURL: fileURL,
            baseContentVersion: baseVersion,
            store: store
        )

        #expect(result.outcome == .prepared(move: .alreadyMoved, uploadsContents: false, matchedDownloadedCopy: true))
        // Even though `prepare`'s two echo checks still execute after the
        // step, each identifier was checked at most once.
        #expect(result.hashCountByIdentifier["gdrive:Doc.docx"] == 1)
        #expect(result.hashCountByIdentifier["gdrive:New.docx"] == 1)
    }

    @Test func pairLookupClassifiesOwnMovedDocVsUnrelatedDocAtRequestedPath() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let editedURL = dir.appendingPathComponent("edited.docx")
        try Data("new bytes".utf8).write(to: editedURL)

        func runStep(atRequested: FileItem, contents: URL?, base: Data) async throws -> ServiceDocumentModifyStep.Action {
            let fake = RecordingDomainRclone()
            fake.stubItem("Doc.docx", nil)
            fake.stubItem("New.docx", atRequested)
            let fs = DomainFS(client: fake, remoteName: "gdrive", entries: Self.entries)
            var echo = DownloadedCopyRecognizer(contentsToUpload: contents)
            return try await ServiceDocumentModifyStep.run(
                domainFS: fs,
                currentPath: "Doc.docx",
                requestedPath: "New.docx",
                newFilename: "New.docx",
                isDirectory: false,
                changedFields: contents == nil ? [.filename] : [.filename, .contents],
                isRenameOrMove: true,
                baseContentVersion: base,
                echoRecognizer: &echo,
                read: { try await fs.item($0) },
                matchesDownloadedCopy: { _, _ in false }
            )
        }

        // 1. Own moved doc at requestedPath on an allowed rename (version == base) may be adopted.
        let ownDoc = ModifyFixtures.file(path: "New.docx", size: -1, modTime: ModifyFixtures.t1)
        let baseVersion = ownDoc.contentVersion
        guard case .proceed(let ownLookup) = try await runStep(atRequested: ownDoc, contents: nil, base: baseVersion) else {
            Issue.record("Expected .proceed for allowed post-move retry")
            return
        }
        #expect(ownLookup.canAdoptExistingAtRequested)

        // 2. The same retry with non-echo contents replaces our own document where the earlier attempt moved it.
        guard case .writeContents(let replace, _) = try await runStep(atRequested: ownDoc, contents: editedURL, base: baseVersion) else {
            Issue.record("Expected .writeContents for non-echo contents on an already-moved service document")
            return
        }
        #expect(replace == ModifyFixtures.writeRequest(
            replaces: true, source: .movedOwnDocumentAtRequestedPath,
            current: "Doc.docx", requested: "New.docx", renameKind: .sameSuffix))
        #expect(replace.docPath == "New.docx" && replace.uploadPath == "New.docx")

        // 3. An unrelated service document at requestedPath (version != base) + contents keeps both: never an upload onto it.
        let unrelatedDoc = ModifyFixtures.file(path: "New.docx", size: -1, modTime: ModifyFixtures.t2)
        guard case .writeContents(let keepBoth, _) = try await runStep(atRequested: unrelatedDoc, contents: editedURL, base: baseVersion) else {
            Issue.record("Expected .writeContents(.keepBoth) for an unrelated service document at requestedPath")
            return
        }
        #expect(keepBoth.action == .keepAsNewItem, "the file under the free name is the item, not the other document")
        #expect(keepBoth.docPath == "New.docx")

        // 4. Without contents it proceeds, without adopting the unrelated document.
        guard case .proceed(let unrelatedLookup) = try await runStep(atRequested: unrelatedDoc, contents: nil, base: baseVersion) else {
            Issue.record("Expected .proceed for an unrelated service document at requestedPath without contents")
            return
        }
        #expect(!unrelatedLookup.canAdoptExistingAtRequested)
    }

    @Test func refusedRenamesNeverAdoptDocumentAtRequestedPathWhenSourceIsMissing() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let editedURL = dir.appendingPathComponent("edited.docx")
        try Data("user edits".utf8).write(to: editedURL)

        let multiDriveEntries: [String: CloudCapabilities.Entry] = [
            "gdrive1": ModifyFixtures.typed("drive"),
            "gdrive2": ModifyFixtures.typed("drive"),
            "comb": ModifyFixtures.combine(["g1": "gdrive1:", "g2": "gdrive2:"]),
        ]

        struct RefusedCase {
            let label: String
            let remote: String
            let entries: [String: CloudCapabilities.Entry]
            let currentPath: String
            let newParent: String
            let newFilename: String
            let fields: NSFileProviderItemFields
            let stubRequestedFile: FileItem
            /// Stubs the source as gone and `stubRequestedFile` at the requested path.
            let stub: (RecordingDomainRclone) -> Void
            let isJunk: Bool
            let renameKind: ServiceDocumentRenameKind
        }

        let crossDoc = ModifyFixtures.file(path: "Doc.docx", size: -1, modTime: ModifyFixtures.t1)
        let txtDoc = ModifyFixtures.file(path: "New.txt", size: -1, mimeType: "text/plain", modTime: ModifyFixtures.t1)
        let junkDoc = ModifyFixtures.file(path: ".DS_Store", size: -1, modTime: ModifyFixtures.t1)
        let base = crossDoc.contentVersion

        let cases: [RefusedCase] = [
            RefusedCase(
                label: "cross-member move",
                remote: "comb", entries: multiDriveEntries,
                currentPath: "g1/Doc.docx", newParent: "g2", newFilename: "Doc.docx",
                fields: [.parentItemIdentifier], stubRequestedFile: crossDoc,
                // Distinct fs ("gdrive1:" vs "gdrive2:"), same relative path "Doc.docx".
                stub: { fake in
                    fake.stubItem(fs: "gdrive1:", remote: "Doc.docx", nil)
                    fake.stubItem(fs: "gdrive2:", remote: "Doc.docx", crossDoc)
                },
                isJunk: false, renameKind: .crossMember
            ),
            RefusedCase(
                label: "bad suffix rename",
                remote: "gdrive", entries: Self.entries,
                currentPath: "Doc.docx", newParent: "", newFilename: "New.txt",
                fields: [.filename], stubRequestedFile: txtDoc,
                stub: { fake in
                    fake.stubItem("Doc.docx", nil)
                    fake.stubItem("New.txt", txtDoc)
                },
                isJunk: false, renameKind: .badSuffix
            ),
            RefusedCase(
                label: "junk rename",
                remote: "gdrive", entries: Self.entries,
                currentPath: "Doc.docx", newParent: "", newFilename: ".DS_Store",
                fields: [.filename], stubRequestedFile: junkDoc,
                stub: { fake in
                    fake.stubItem("Doc.docx", nil)
                    fake.stubItem(".DS_Store", junkDoc)
                },
                isJunk: true, renameKind: .junk
            ),
        ]

        for c in cases {
            let requestedPath = c.newParent.isEmpty ? c.newFilename : "\(c.newParent)/\(c.newFilename)"

            // 1. Step: never returns .handBack(path: requestedPath) and marks
            //    existingAtRequested non-adoptable.
            let stepFS = DomainFS(client: RecordingDomainRclone(), remoteName: c.remote, entries: c.entries)
            var echo = DownloadedCopyRecognizer(contentsToUpload: nil)
            let action = try await ServiceDocumentModifyStep.run(
                domainFS: stepFS,
                currentPath: c.currentPath,
                requestedPath: requestedPath,
                newFilename: c.newFilename,
                isDirectory: false,
                changedFields: c.fields,
                isRenameOrMove: true,
                baseContentVersion: base,
                echoRecognizer: &echo,
                read: { path in path == requestedPath ? c.stubRequestedFile : nil },
                matchesDownloadedCopy: { _, _ in false }
            )
            if case .handBack(_, let path, _, _, _) = action {
                Issue.record("\(c.label): must never return .handBack (got path \(path)) when source is missing")
            }
            guard case .proceed(let lookup) = action else {
                Issue.record("\(c.label): expected .proceed with canAdoptExistingAtRequested == false")
                continue
            }
            #expect(!lookup.canAdoptExistingAtRequested, "\(c.label): must not allow adopting requestedPath")

            // 2. Without contents (source gone, a document with the base version at
            //    requestedPath): never adopted as our own earlier move.
            let fakeNoContents = RecordingDomainRclone()
            c.stub(fakeNoContents)
            let resNoContents = try await ModifyFixtures.runModifyFlow(
                domainFS: DomainFS(client: fakeNoContents, remoteName: c.remote, entries: c.entries),
                currentPath: c.currentPath, newParentPath: c.newParent, newFilename: c.newFilename,
                changedFields: c.fields, baseContentVersion: base
            )
            #expect(resNoContents.outcome == (c.isJunk
                ? .excludedFromSync
                : .prepared(move: .sourceMissing, uploadsContents: false, matchedDownloadedCopy: false)),
                "\(c.label) without contents")

            // 3. With non-echo contents: kept beside the unrelated document instead of
            //    adopting it (a junk name stays on this Mac), and no second echo hash on requestedPath.
            let fakeWithContents = RecordingDomainRclone()
            c.stub(fakeWithContents)
            let resWithContents = try await ModifyFixtures.runModifyFlow(
                domainFS: DomainFS(client: fakeWithContents, remoteName: c.remote, entries: c.entries),
                currentPath: c.currentPath, newParentPath: c.newParent, newFilename: c.newFilename,
                changedFields: c.fields.union(.contents), contentsURL: editedURL, baseContentVersion: base
            )
            #expect(resWithContents.hashCountByIdentifier["\(c.remote):\(requestedPath)"] == nil,
                    "\(c.label): must not run second echo check on requestedPath")
            #expect(resWithContents.outcome == (c.isJunk
                ? .excludedFromSync
                : .writeContents(ModifyFixtures.writeRequest(
                    replaces: false, source: .unrelatedAtRequestedPath,
                    current: c.currentPath, requested: requestedPath, renameKind: c.renameKind
                ))),
                "\(c.label) with contents")
        }
    }

    @Test func stepComputesProtectedSuffixForServiceDocsAndNilForOthers() async throws {
        let cases: [(label: String, file: FileItem, newName: String, expectedSuffix: String?)] = [
            (
                "Drive .docx export",
                ModifyFixtures.file(path: "Spec.docx", size: -1, mimeType: ModifyFixtures.docxMime),
                "Renamed.docx",
                ".docx"
            ),
            (
                "Drive positive-size .link.html export (no MD5)",
                ModifyFixtures.file(path: "Form.link.html", size: 214, mimeType: "application/x-link-html", hashes: nil),
                "Renamed.link.html",
                ".link.html"
            ),
            (
                "Drive show_all_gdocs (no export suffix)",
                ModifyFixtures.file(path: "Q1.2026", size: -1, mimeType: "application/vnd.google-apps.document"),
                "Q2",
                nil
            ),
            (
                "Drive ordinary file",
                ModifyFixtures.file(path: "Report.pdf", size: 512, mimeType: "application/pdf", hashes: ["md5": "abc"]),
                "Summary.pdf",
                nil
            ),
            (
                "Drive plain .webloc with MD5",
                ModifyFixtures.file(path: "Bookmark.webloc", size: 214, mimeType: "application/x-link-webloc", hashes: ["md5": "abc"]),
                "Bookmark.txt",
                nil
            ),
        ]

        for c in cases {
            let fake = RecordingDomainRclone()
            fake.stubItem(c.file.path, c.file)
            let result = try await ModifyFixtures.runModifyFlow(
                domainFS: DomainFS(client: fake, remoteName: "gdrive", entries: Self.entries),
                currentPath: c.file.path, newParentPath: "", newFilename: c.newName,
                changedFields: [.filename], baseContentVersion: c.file.contentVersion
            )
            // The suffix reaches the move's collision naming (`resolveDestination`).
            #expect(result.outcome == .prepared(
                move: .file(protectedSuffix: c.expectedSuffix), uploadsContents: false, matchedDownloadedCopy: false
            ), "\(c.label)")
        }
    }

    @Test func positiveSizeLinkExportVsPlainWeblocWithMD5ThroughStep() async throws {
        // 1. Positive-size .link.html without MD5 on Drive is a service document.
        let linkExport = ModifyFixtures.file(
            path: "Form.link.html", size: 214, mimeType: "application/x-link-html", hashes: nil
        )
        let fakeLink = RecordingDomainRclone()
        fakeLink.stubItem("Form.link.html", linkExport)
        let linkRes = try await ModifyFixtures.runModifyFlow(
            domainFS: DomainFS(client: fakeLink, remoteName: "gdrive", entries: Self.entries),
            currentPath: "Form.link.html", newParentPath: "", newFilename: "Form.html",
            changedFields: [.filename], baseContentVersion: linkExport.contentVersion
        )
        #expect(linkRes.outcome == .handBack(path: "Form.link.html", shouldFetch: false, clearUploadFailure: false))
        #expect(fakeLink.calls.first?.hashTypes == ["md5"])

        // 2. Plain uploaded .webloc with MD5 on Drive stays an ordinary writable file.
        let plainWebloc = ModifyFixtures.file(
            path: "Bookmark.webloc", size: 214, mimeType: "application/x-link-webloc",
            hashes: ["md5": "d41d8cd98f00b204e9800998ecf8427e"]
        )
        let fakePlain = RecordingDomainRclone()
        fakePlain.stubItem("Bookmark.webloc", plainWebloc)
        let plainRes = try await ModifyFixtures.runModifyFlow(
            domainFS: DomainFS(client: fakePlain, remoteName: "gdrive", entries: Self.entries),
            currentPath: "Bookmark.webloc", newParentPath: "", newFilename: "Bookmark.txt",
            changedFields: [.filename], baseContentVersion: plainWebloc.contentVersion
        )
        #expect(plainRes.outcome == .prepared(
            move: .file(protectedSuffix: nil), uploadsContents: false, matchedDownloadedCopy: false
        ))
        #expect(fakePlain.calls.first?.hashTypes == ["md5"])
    }

    @Test func directoryModifyOnDriveSkipsStepWithZeroRPCs() async throws {
        let fake = RecordingDomainRclone()
        let fs = DomainFS(client: fake, remoteName: "gdrive", entries: Self.entries)
        var echo = DownloadedCopyRecognizer(contentsToUpload: nil)
        let action = try await ServiceDocumentModifyStep.run(
            domainFS: fs,
            currentPath: "Docs",
            requestedPath: "RenamedDocs",
            newFilename: "RenamedDocs",
            isDirectory: true,
            changedFields: [.filename, .parentItemIdentifier, .fileSystemFlags],
            isRenameOrMove: true,
            baseContentVersion: Data([0]),
            echoRecognizer: &echo,
            read: { try await fs.item($0) },
            matchesDownloadedCopy: { _, _ in false }
        )
        guard case .proceed(let lookup) = action else {
            Issue.record("Expected directory modify to proceed")
            return
        }
        #expect(!lookup.hasReadSource)
        #expect(lookup.protectedSuffix == nil)
        #expect(fake.calls.isEmpty)
    }

    @Test func filenameNoOpCoalescedWithContentsStaysInPlace() async throws {
        #expect(!ServiceDocumentPlan.isRenameOrMove(
            changedFields: [.filename, .contents],
            currentPath: "Doc.docx",
            requestedPath: "Doc.docx"
        ))

        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let echoURL = dir.appendingPathComponent("echo.docx")
        let editURL = dir.appendingPathComponent("edit.docx")
        try Data("downloaded".utf8).write(to: echoURL)
        try Data("edited".utf8).write(to: editURL)

        let doc = ModifyFixtures.file(path: "Doc.docx", size: -1)
        let base = doc.contentVersion
        let store = DownloadedSizeStore(directory: dir.appendingPathComponent("store", isDirectory: true))
        try store.record("gdrive:Doc.docx", contentVersion: base, contentsAt: echoURL, domain: "gdrive")

        // Non-echo contents + .filename no-op -> in-place contents, not a rename:
        // a Replace like any save over the document.
        let fakeEdit = RecordingDomainRclone()
        fakeEdit.stubItem("Doc.docx", doc)
        let editRes = try await ModifyFixtures.runModifyFlow(
            domainFS: DomainFS(client: fakeEdit, remoteName: "gdrive", entries: Self.entries),
            currentPath: "Doc.docx", newParentPath: "", newFilename: "Doc.docx",
            changedFields: [.filename, .contents], contentsURL: editURL,
            baseContentVersion: base, store: store
        )
        #expect(editRes.outcome == .writeContents(ModifyFixtures.writeRequest(replaces: true, current: "Doc.docx")))

        // Echoed contents + .filename no-op -> hands back without uploading or moving.
        let fakeEcho = RecordingDomainRclone()
        fakeEcho.stubItem("Doc.docx", doc)
        let echoRes = try await ModifyFixtures.runModifyFlow(
            domainFS: DomainFS(client: fakeEcho, remoteName: "gdrive", entries: Self.entries),
            currentPath: "Doc.docx", newParentPath: "", newFilename: "Doc.docx",
            changedFields: [.filename, .contents], contentsURL: echoURL,
            baseContentVersion: base, store: store
        )
        #expect(echoRes.outcome == .handBack(path: "Doc.docx", shouldFetch: false, clearUploadFailure: true))
    }

    @Test func junkRenameHandlingAcrossDriveDocDriveOrdinaryAndS3() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("bytes.docx")
        try Data("doc".utf8).write(to: fileURL)

        // 1. Drive service doc renamed to .DS_Store -> handBack (never .excludedFromSync).
        let doc = ModifyFixtures.file(path: "Doc.docx", size: -1)
        let fakeDoc = RecordingDomainRclone()
        fakeDoc.stubItem("Doc.docx", doc)
        let docRes = try await ModifyFixtures.runModifyFlow(
            domainFS: DomainFS(client: fakeDoc, remoteName: "gdrive", entries: Self.entries),
            currentPath: "Doc.docx", newParentPath: "", newFilename: ".DS_Store",
            changedFields: [.filename], baseContentVersion: doc.contentVersion
        )
        #expect(docRes.outcome == .handBack(path: "Doc.docx", shouldFetch: false, clearUploadFailure: false))

        // 2. Drive service doc renamed to .DS_Store + non-echo contents -> replaced in place.
        let fakeDocContents = RecordingDomainRclone()
        fakeDocContents.stubItem("Doc.docx", doc)
        let docContentsRes = try await ModifyFixtures.runModifyFlow(
            domainFS: DomainFS(client: fakeDocContents, remoteName: "gdrive", entries: Self.entries),
            currentPath: "Doc.docx", newParentPath: "", newFilename: ".DS_Store",
            changedFields: [.filename, .contents], contentsURL: fileURL,
            baseContentVersion: doc.contentVersion
        )
        #expect(docContentsRes.outcome == .writeContents(ModifyFixtures.writeRequest(
            replaces: true, current: "Doc.docx", requested: ".DS_Store", renameKind: .junk)))

        // 2b. Drive service doc renamed to .DS_Store + echoed contents -> handBack, clears upload failure,
        //     and sets shouldFetch when server version advanced.
        let echoStore = DownloadedSizeStore(directory: dir.appendingPathComponent("junk-echo-store", isDirectory: true))
        let docBase = doc.contentVersion
        try echoStore.record("gdrive:Doc.docx", contentVersion: docBase, contentsAt: fileURL, domain: "gdrive")

        let fakeDocEchoSame = RecordingDomainRclone()
        fakeDocEchoSame.stubItem("Doc.docx", doc)
        let docEchoSameRes = try await ModifyFixtures.runModifyFlow(
            domainFS: DomainFS(client: fakeDocEchoSame, remoteName: "gdrive", entries: Self.entries),
            currentPath: "Doc.docx", newParentPath: "", newFilename: ".DS_Store",
            changedFields: [.filename, .contents], contentsURL: fileURL,
            baseContentVersion: docBase, store: echoStore
        )
        #expect(docEchoSameRes.outcome == .handBack(path: "Doc.docx", shouldFetch: false, clearUploadFailure: true))

        let newerDoc = ModifyFixtures.file(path: "Doc.docx", size: -1, modTime: ModifyFixtures.t2)
        let fakeDocEchoNewer = RecordingDomainRclone()
        fakeDocEchoNewer.stubItem("Doc.docx", newerDoc)
        let docEchoNewerRes = try await ModifyFixtures.runModifyFlow(
            domainFS: DomainFS(client: fakeDocEchoNewer, remoteName: "gdrive", entries: Self.entries),
            currentPath: "Doc.docx", newParentPath: "", newFilename: ".DS_Store",
            changedFields: [.filename, .contents], contentsURL: fileURL,
            baseContentVersion: docBase, store: echoStore
        )
        #expect(docEchoNewerRes.outcome == .handBack(path: "Doc.docx", shouldFetch: true, clearUploadFailure: true))

        // 3. Ordinary Drive file renamed to .DS_Store -> still returns .excludedFromSync.
        let plain = ModifyFixtures.file(path: "notes.txt", size: 50, mimeType: "text/plain", hashes: ["md5": "abc"])
        let fakePlain = RecordingDomainRclone()
        fakePlain.stubItem("notes.txt", plain)
        let plainRes = try await ModifyFixtures.runModifyFlow(
            domainFS: DomainFS(client: fakePlain, remoteName: "gdrive", entries: Self.entries),
            currentPath: "notes.txt", newParentPath: "", newFilename: ".DS_Store",
            changedFields: [.filename], baseContentVersion: plain.contentVersion
        )
        #expect(plainRes.outcome == .excludedFromSync)
        #expect(fakePlain.calls.count == 1)

        // 4. Junk rename on S3 makes zero RPC calls (step doesn't run).
        let fakeS3 = RecordingDomainRclone()
        let s3Res = try await ModifyFixtures.runModifyFlow(
            domainFS: DomainFS(client: fakeS3, remoteName: "s3", entries: Self.entries),
            currentPath: "notes.txt", newParentPath: "", newFilename: ".DS_Store",
            changedFields: [.filename], baseContentVersion: plain.contentVersion
        )
        #expect(s3Res.outcome == .excludedFromSync)
        #expect(fakeS3.calls.isEmpty)
    }

    /// Reads before `modifyItem`'s first write, with and without the step
    /// (the run without it is the baseline the deltas are counted against).
    /// The writes, `resolveDestination` and the final stat aren't run; they
    /// are the same on both sides.
    @Test func statCountsAddOnlyTheDocumentedStepDeltas() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("edit.txt")
        try Data("edited".utf8).write(to: fileURL)

        let ordinary = ModifyFixtures.file(path: "a.txt", size: 42, mimeType: "text/plain", hashes: ["md5": "abc"])
        let movedOrdinary = ModifyFixtures.file(path: "b.txt", size: 42, mimeType: "text/plain", hashes: ["md5": "abc"])
        let base = ordinary.contentVersion

        struct Case {
            let label: String
            let remote: String
            let currentPath: String
            let newFilename: String
            let fields: NSFileProviderItemFields
            let contents: URL?
            let stubSource: FileItem?
            let stubRequested: FileItem?
            let expectedDelta: Int
        }

        let cases: [Case] = [
            Case(label: "S3 rename", remote: "s3", currentPath: "a.txt", newFilename: "b.txt",
                 fields: [.filename], contents: nil, stubSource: ordinary, stubRequested: nil, expectedDelta: 0),
            Case(label: "S3 contents", remote: "s3", currentPath: "a.txt", newFilename: "a.txt",
                 fields: [.contents], contents: fileURL, stubSource: ordinary, stubRequested: nil, expectedDelta: 0),
            Case(label: "S3 mtime-only", remote: "s3", currentPath: "a.txt", newFilename: "a.txt",
                 fields: [.contentModificationDate], contents: nil, stubSource: ordinary, stubRequested: nil, expectedDelta: 0),
            Case(label: "SFTP rename", remote: "sftp", currentPath: "a.txt", newFilename: "b.txt",
                 fields: [.filename], contents: nil, stubSource: ordinary, stubRequested: nil, expectedDelta: 0),
            Case(label: "Drive mtime-only", remote: "gdrive", currentPath: "a.txt", newFilename: "a.txt",
                 fields: [.contentModificationDate], contents: nil, stubSource: ordinary, stubRequested: nil, expectedDelta: 0),
            Case(label: "Drive ordinary rename", remote: "gdrive", currentPath: "a.txt", newFilename: "b.txt",
                 fields: [.filename], contents: nil, stubSource: ordinary, stubRequested: nil, expectedDelta: 0),
            Case(label: "Drive ordinary contents", remote: "gdrive", currentPath: "a.txt", newFilename: "a.txt",
                 fields: [.contents], contents: fileURL, stubSource: ordinary, stubRequested: nil, expectedDelta: 0),
            Case(label: "Drive ordinary rename + contents", remote: "gdrive", currentPath: "a.txt", newFilename: "b.txt",
                 fields: [.filename, .contents], contents: fileURL, stubSource: ordinary, stubRequested: nil, expectedDelta: 0),
            Case(label: "Drive post-move retry (source gone)", remote: "gdrive", currentPath: "a.txt", newFilename: "b.txt",
                 fields: [.filename], contents: nil, stubSource: nil, stubRequested: movedOrdinary, expectedDelta: 0),
            Case(label: "Drive junk rename of ordinary file", remote: "gdrive", currentPath: "a.txt", newFilename: ".DS_Store",
                 fields: [.filename], contents: nil, stubSource: ordinary, stubRequested: nil, expectedDelta: 1),
            Case(label: "S3 junk rename", remote: "s3", currentPath: "a.txt", newFilename: ".DS_Store",
                 fields: [.filename], contents: nil, stubSource: ordinary, stubRequested: nil, expectedDelta: 0),
            Case(label: "Dropbox flags-only (Unlock) on ordinary file", remote: "dropbox", currentPath: "a.txt", newFilename: "a.txt",
                 fields: [.fileSystemFlags], contents: nil, stubSource: ordinary, stubRequested: nil, expectedDelta: 1),
            Case(label: "Unresolved remote flags-only (Unlock) on ordinary file", remote: "mystery", currentPath: "a.txt", newFilename: "a.txt",
                 fields: [.fileSystemFlags], contents: nil, stubSource: ordinary, stubRequested: nil, expectedDelta: 1),
            Case(label: "Drive flags-only (Unlock) on ordinary file", remote: "gdrive", currentPath: "a.txt", newFilename: "a.txt",
                 fields: [.fileSystemFlags], contents: nil, stubSource: ordinary, stubRequested: nil, expectedDelta: 1),
        ]

        for c in cases {
            let mainFake = RecordingDomainRclone()
            mainFake.stubItem(c.currentPath, c.stubSource)
            if let req = c.stubRequested { mainFake.stubItem(c.newFilename, req) }
            let mainFS = DomainFS(client: mainFake, remoteName: c.remote, entries: Self.entries)
            _ = try await ModifyFixtures.runModifyFlow(
                domainFS: mainFS, currentPath: c.currentPath, newParentPath: "", newFilename: c.newFilename,
                changedFields: c.fields, contentsURL: c.contents, baseContentVersion: base,
                runServiceDocStep: false
            )

            let stepFake = RecordingDomainRclone()
            stepFake.stubItem(c.currentPath, c.stubSource)
            if let req = c.stubRequested { stepFake.stubItem(c.newFilename, req) }
            let stepFS = DomainFS(client: stepFake, remoteName: c.remote, entries: Self.entries)
            _ = try await ModifyFixtures.runModifyFlow(
                domainFS: stepFS, currentPath: c.currentPath, newParentPath: "", newFilename: c.newFilename,
                changedFields: c.fields, contentsURL: c.contents, baseContentVersion: base,
                runServiceDocStep: true
            )

            #expect(
                stepFake.calls.count == mainFake.calls.count + c.expectedDelta,
                "\(c.label): step=\(stepFake.calls.count), main=\(mainFake.calls.count), expected delta=\(c.expectedDelta)"
            )
        }
    }

    @Test func modifyItemFlowForServiceDocuments() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let echoURL = dir.appendingPathComponent("echo.docx")
        let editURL = dir.appendingPathComponent("edit.docx")
        try Data("downloaded export".utf8).write(to: echoURL)
        try Data("user edited bytes".utf8).write(to: editURL)

        let doc = ModifyFixtures.file(path: "Spec.docx", size: -1, modTime: ModifyFixtures.t1)
        let newerDoc = ModifyFixtures.file(path: "Spec.docx", size: -1, modTime: ModifyFixtures.t2)
        let base = doc.contentVersion
        let store = DownloadedSizeStore(directory: dir.appendingPathComponent("store", isDirectory: true))
        try store.record("gdrive:Spec.docx", contentVersion: base, contentsAt: echoURL, domain: "gdrive")

        // 1. Refused rename hands back with no rclone write.
        let fake1 = RecordingDomainRclone()
        fake1.stubItem("Spec.docx", doc)
        let res1 = try await ModifyFixtures.runModifyFlow(
            domainFS: DomainFS(client: fake1, remoteName: "gdrive", entries: Self.entries),
            currentPath: "Spec.docx", newParentPath: "", newFilename: "Spec.txt",
            changedFields: [.filename], baseContentVersion: base
        )
        #expect(res1.outcome == .handBack(path: "Spec.docx", shouldFetch: false, clearUploadFailure: false))

        // 2. Unlock (flags-only) sends no write and returns fresh server item.
        let fake2 = RecordingDomainRclone()
        fake2.stubItem("Spec.docx", doc)
        let res2 = try await ModifyFixtures.runModifyFlow(
            domainFS: DomainFS(client: fake2, remoteName: "gdrive", entries: Self.entries),
            currentPath: "Spec.docx", newParentPath: "", newFilename: "Spec.docx",
            changedFields: [.fileSystemFlags], baseContentVersion: base
        )
        #expect(res2.outcome == .handBack(path: "Spec.docx", shouldFetch: false, clearUploadFailure: false))
        #expect(fake2.calls.count == 1)

        // 3. Echo-only change hands back, sends no write, clears upload failure.
        let fake3 = RecordingDomainRclone()
        fake3.stubItem("Spec.docx", doc)
        let res3 = try await ModifyFixtures.runModifyFlow(
            domainFS: DomainFS(client: fake3, remoteName: "gdrive", entries: Self.entries),
            currentPath: "Spec.docx", newParentPath: "", newFilename: "Spec.docx",
            changedFields: [.contents], contentsURL: echoURL, baseContentVersion: base, store: store
        )
        #expect(res3.outcome == .handBack(path: "Spec.docx", shouldFetch: false, clearUploadFailure: true))

        // 4. Echo + refused rename clears the failure and sets shouldFetchContent on a version change.
        let fake4 = RecordingDomainRclone()
        fake4.stubItem("Spec.docx", newerDoc)
        let res4 = try await ModifyFixtures.runModifyFlow(
            domainFS: DomainFS(client: fake4, remoteName: "gdrive", entries: Self.entries),
            currentPath: "Spec.docx", newParentPath: "", newFilename: "Spec.DOCX",
            changedFields: [.filename, .contents], contentsURL: echoURL, baseContentVersion: base, store: store
        )
        #expect(res4.outcome == .handBack(path: "Spec.docx", shouldFetch: true, clearUploadFailure: true))

        // 5. Saving over the unchanged document is a Replace, decided after the step's single read of it.
        let fake5 = RecordingDomainRclone()
        fake5.stubItem("Spec.docx", doc)
        let res5 = try await ModifyFixtures.runModifyFlow(
            domainFS: DomainFS(client: fake5, remoteName: "gdrive", entries: Self.entries),
            currentPath: "Spec.docx", newParentPath: "", newFilename: "Spec.docx",
            changedFields: [.contents], contentsURL: editURL, baseContentVersion: base, store: store
        )
        #expect(res5.outcome == .writeContents(ModifyFixtures.writeRequest(replaces: true, current: "Spec.docx")))
        #expect(fake5.calls == [.init(kind: "item", fs: "gdrive:", remote: "Spec.docx", hashTypes: ["md5"])])

        // 6. An allowed rename coalesced with a save replaces the document and uploads under the new name.
        let fake6 = RecordingDomainRclone()
        fake6.stubItem("Spec.docx", doc)
        let res6 = try await ModifyFixtures.runModifyFlow(
            domainFS: DomainFS(client: fake6, remoteName: "gdrive", entries: Self.entries),
            currentPath: "Spec.docx", newParentPath: "", newFilename: "Renamed.docx",
            changedFields: [.filename, .contents], contentsURL: editURL, baseContentVersion: base, store: store
        )
        #expect(res6.outcome == .writeContents(ModifyFixtures.writeRequest(
            replaces: true, current: "Spec.docx", requested: "Renamed.docx", renameKind: .sameSuffix)))
        #expect(fake6.calls.count == 1)
    }

    @Test func caseAuditRowsForReadOnlyDocuments() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let echoURL = dir.appendingPathComponent("echo.docx")
        try Data("export".utf8).write(to: echoURL)

        let doc = ModifyFixtures.file(path: "Doc.docx", size: -1)
        let base = doc.contentVersion
        let store = DownloadedSizeStore(directory: dir.appendingPathComponent("store", isDirectory: true))
        try store.record("gdrive:Doc.docx", contentVersion: base, contentsAt: echoURL, domain: "gdrive")

        // Row 2: item is read-only (no write, no delete, -r--).
        let state = ServiceDocumentItemState(file: doc, backendType: "drive", md5Requested: true)
        #expect(state.fileCapabilities == [.allowsReading, .allowsRenaming])
        #expect(state.fileSystemFlags == [.userReadable])

        struct AuditCase {
            let row: String
            let remote: String
            let currentPath: String
            let newParent: String
            let newFilename: String
            let fields: NSFileProviderItemFields
            let contents: URL?
            let expected: ModifyFixtures.FlowResult.Outcome
        }

        let rows: [AuditCase] = [
            AuditCase(row: "Row 2 (Unlock flags-only)", remote: "gdrive",
                      currentPath: "Doc.docx", newParent: "", newFilename: "Doc.docx",
                      fields: [.fileSystemFlags], contents: nil,
                      expected: .handBack(path: "Doc.docx", shouldFetch: false, clearUploadFailure: false)),
            AuditCase(row: "Row 4 (macOS echoes download #278)", remote: "gdrive",
                      currentPath: "Doc.docx", newParent: "", newFilename: "Doc.docx",
                      fields: [.contents], contents: echoURL,
                      expected: .handBack(path: "Doc.docx", shouldFetch: false, clearUploadFailure: true)),
            AuditCase(row: "Row 9 (Rename keeping extension)", remote: "gdrive",
                      currentPath: "Doc.docx", newParent: "", newFilename: "Renamed.docx",
                      fields: [.filename], contents: nil,
                      expected: .prepared(move: .file(protectedSuffix: ".docx"), uploadsContents: false, matchedDownloadedCopy: false)),
            AuditCase(row: "Row 10 (Rename dropping extension)", remote: "gdrive",
                      currentPath: "Doc.docx", newParent: "", newFilename: "Renamed",
                      fields: [.filename], contents: nil,
                      expected: .handBack(path: "Doc.docx", shouldFetch: false, clearUploadFailure: false)),
            AuditCase(row: "Row 11 (Move within same cloud)", remote: "gdrive",
                      currentPath: "Doc.docx", newParent: "Folder", newFilename: "Doc.docx",
                      fields: [.parentItemIdentifier], contents: nil,
                      expected: .prepared(move: .file(protectedSuffix: ".docx"), uploadsContents: false, matchedDownloadedCopy: false)),
            AuditCase(row: "Row 12 (Cross-member move in combine)", remote: "comb",
                      currentPath: "g/Doc.docx", newParent: "s", newFilename: "Doc.docx",
                      fields: [.parentItemIdentifier], contents: nil,
                      expected: .handBack(path: "g/Doc.docx", shouldFetch: false, clearUploadFailure: false)),
            AuditCase(row: "Row 17 (Metadata-only / mtime untouched)", remote: "gdrive",
                      currentPath: "Doc.docx", newParent: "", newFilename: "Doc.docx",
                      fields: [.contentModificationDate], contents: nil,
                      expected: .prepared(move: nil, uploadsContents: false, matchedDownloadedCopy: false)),
        ]

        for row in rows {
            let fake = RecordingDomainRclone()
            fake.stubItem("Doc.docx", doc)
            let domainFS = DomainFS(client: fake, remoteName: row.remote, entries: Self.entries)
            let result = try await ModifyFixtures.runModifyFlow(
                domainFS: domainFS,
                currentPath: row.currentPath,
                newParentPath: row.newParent,
                newFilename: row.newFilename,
                changedFields: row.fields,
                contentsURL: row.contents,
                baseContentVersion: base,
                store: store
            )
            #expect(result.outcome == row.expected, "\(row.row)")
        }
    }

    // MARK: A move onto a document from a backend that holds none

    @Test func aMoveFromS3OntoAGoogleDocumentNeverUploadsOverIt() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let contents = dir.appendingPathComponent("a.docx")
        try Data("mine".utf8).write(to: contents)
        let fake = RecordingDomainRclone()
        fake.stubItem("a.docx", nil)
        let document = ModifyFixtures.file(path: "Doc.docx", size: -1, modTime: ModifyFixtures.t2)
        fake.stubItem("Doc.docx", document)
        let entries: [String: CloudCapabilities.Entry] = [
            "comb": ModifyFixtures.combine(["s": "s3:b", "g": "gdrive:"]),
            "s3": ModifyFixtures.typed("s3"),
            "gdrive": ModifyFixtures.typed("drive"),
        ]
        let domainFS = DomainFS(client: fake, remoteName: "comb", entries: entries)
        let result = try await ModifyFixtures.runModifyFlow(
            domainFS: domainFS, currentPath: "s/a.docx", newParentPath: "g", newFilename: "Doc.docx",
            changedFields: [.parentItemIdentifier, .filename, .contents], contentsURL: contents,
            baseContentVersion: Data([1]))
        #expect(result.outcome == .writeContents(ModifyFixtures.writeRequest(
            replaces: false, source: .unrelatedAtRequestedPath,
            current: "s/a.docx", requested: "g/Doc.docx", renameKind: .crossMember)))
    }

    @Test func aMoveBetweenTwoS3MembersCostsNoExtraCall() async throws {
        let fake = RecordingDomainRclone()
        let entries: [String: CloudCapabilities.Entry] = [
            "comb": ModifyFixtures.combine(["s": "s3:b", "t": "s3:c"]),
            "s3": ModifyFixtures.typed("s3"),
        ]
        let domainFS = DomainFS(client: fake, remoteName: "comb", entries: entries)
        var echo = DownloadedCopyRecognizer(contentsToUpload: nil)
        let action = try await ServiceDocumentModifyStep.run(
            domainFS: domainFS, currentPath: "s/a.txt", requestedPath: "t/a.txt", newFilename: "a.txt",
            isDirectory: false, changedFields: [.parentItemIdentifier], isRenameOrMove: true,
            baseContentVersion: Data([1]), echoRecognizer: &echo,
            read: { try await domainFS.item($0) }, matchesDownloadedCopy: { _, _ in false })
        guard case .proceed = action else {
            Issue.record("Expected .proceed")
            return
        }
        #expect(fake.calls.isEmpty)
    }

    // MARK: Case audit: replacing a document

    /// Rows 3, 4, 5, 6, 12, 15 and 16 of the audit, as far as `modifyItem`'s
    /// decisions go; the delete rows (5, 12) and the create rows (4, 15) run
    /// in `DeleteGateServiceDocumentTests` and `WriteConflictsTests`.
    @Test func caseAuditRowsForReplace() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let editURL = dir.appendingPathComponent("edit.docx")
        try Data("edit".utf8).write(to: editURL)
        let doc = ModifyFixtures.file(path: "Doc.docx", size: -1)
        let base = doc.contentVersion

        struct AuditCase {
            let row: String
            let server: FileItem
            let newFilename: String
            let fields: NSFileProviderItemFields
            let baseVersion: Data
            let expected: ModifyFixtures.FlowResult.Outcome
        }
        let rows = [
            AuditCase(row: "Row 3 (an app saves over it)", server: doc, newFilename: "Doc.docx",
                      fields: [.contents], baseVersion: base,
                      expected: .writeContents(ModifyFixtures.writeRequest(replaces: true, current: "Doc.docx"))),
            AuditCase(row: "Row 3 (the same, renamed on the way)", server: doc, newFilename: "New.docx",
                      fields: [.contents, .filename], baseVersion: base,
                      expected: .writeContents(ModifyFixtures.writeRequest(
                          replaces: true, current: "Doc.docx", requested: "New.docx", renameKind: .sameSuffix))),
            AuditCase(row: "Row 16 (the document changed since the base: kept beside it)", server: doc,
                      newFilename: "Doc.docx", fields: [.contents], baseVersion: Data([7]),
                      expected: .writeContents(ModifyFixtures.writeRequest(replaces: false, current: "Doc.docx"))),
        ]
        for row in rows {
            let fake = RecordingDomainRclone()
            fake.stubItem("Doc.docx", row.server)
            let result = try await ModifyFixtures.runModifyFlow(
                domainFS: DomainFS(client: fake, remoteName: "gdrive", entries: Self.entries),
                currentPath: "Doc.docx", newParentPath: "", newFilename: row.newFilename,
                changedFields: row.fields, contentsURL: editURL, baseContentVersion: row.baseVersion)
            #expect(result.outcome == row.expected, "\(row.row)")
        }
    }
}
