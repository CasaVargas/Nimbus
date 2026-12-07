import Foundation
import RcloneKit

/// Downloads browser items into a folder on this Mac through rclone. Each
/// item becomes one rclone job, registered with `TransferStore` like any
/// other copy, so it shows in Transfers with its progress.
///
/// A file goes through `operations/copyfile`, a folder through `sync/copy`
/// (`sync/copy` refuses a single file as its source). Both take the
/// existing-files choice the same way Copy Between Clouds does: Keep Both is
/// rclone's `Suffix`, Skip is `IgnoreExisting`, each in `_config`.
@MainActor
final class MacDownloader {
    /// Test seam: the rclone calls a download needs. Production conformance
    /// lives on `RcloneClientAdapter`.
    @MainActor
    protocol RcloneInterface: AnyObject {
        func startCopyFile(_ request: FileRequest) async throws -> Int
        func startSync(_ request: SyncRequest) async throws -> Int
    }

    /// One `operations/copyfile` call that writes a cloud file into a folder
    /// on this Mac.
    struct FileRequest: Equatable, Sendable {
        var srcFs: String
        var srcRemote: String
        var dstFs: String
        var dstRemote: String
        var suffix: String?
        var ignoreExisting: Bool

        /// The RC body. Async, so the job shows in Transfers.
        var parameters: [String: any Sendable] {
            var params: [String: any Sendable] = [
                "srcFs": srcFs,
                "srcRemote": srcRemote,
                "dstFs": dstFs,
                "dstRemote": dstRemote,
                "_async": true,
            ]
            var config: [String: any Sendable] = [:]
            if let suffix { config["Suffix"] = suffix }
            if ignoreExisting { config["IgnoreExisting"] = true }
            if !config.isEmpty { params["_config"] = config }
            return params
        }
    }

    /// What one item becomes.
    enum Step: Equatable {
        case file(FileRequest)
        case folder(SyncRequest)

        /// The transfer row's source and destination.
        var srcFs: String {
            switch self {
            case .file(let r): r.srcFs + r.srcRemote
            case .folder(let r): r.srcFs
            }
        }

        var dstFs: String {
            switch self {
            case .file(let r): TransferEndpoint.local(path: r.dstFs).appending(r.dstRemote).fs
            case .folder(let r): r.dstFs
            }
        }
    }

    private let transferStore: TransferStore
    private let rclone: RcloneInterface

    init(transferStore: TransferStore, rclone: RcloneInterface) {
        self.transferStore = transferStore
        self.rclone = rclone
    }

    /// The rclone call for `ref`. A file is written into `folder` as `name`
    /// (its own name unless a drop asked for another); a folder becomes
    /// `folder/name` with its contents.
    static func step(
        for ref: NimbusFileRef,
        into folder: String,
        name: String? = nil,
        policy: ConflictPolicy,
        nimbusUUID: UUID
    ) -> Step {
        let leaf = name ?? (ref.path as NSString).lastPathComponent
        let destination = TransferEndpoint.local(path: folder)
        if ref.isDir {
            return .folder(CopySyncRequest.make(
                operation: .copy,
                source: .cloud(remote: ref.remoteName, path: ref.path),
                destination: destination.appending(leaf),
                options: CopySyncOptions(conflictPolicy: policy),
                nimbusUUID: nimbusUUID,
                stamp: ""
            ))
        }
        return .file(FileRequest(
            srcFs: "\(ref.remoteName):",
            srcRemote: ref.path,
            dstFs: destination.fs,
            dstRemote: leaf,
            suffix: policy.suffix(nimbusUUID: nimbusUUID),
            ignoreExisting: policy.ignoresExisting
        ))
    }

    /// The names among `refs` that are already in `folder`, in order.
    static func existingNames(
        of refs: [NimbusFileRef],
        in folder: URL,
        fileManager: FileManager = .default
    ) -> [String] {
        refs.map { ($0.path as NSString).lastPathComponent }.filter { name in
            fileManager.fileExists(atPath: folder.appending(path: name).path(percentEncoded: false))
        }
    }

    /// The folder path rclone takes, without a trailing slash.
    static func folderPath(_ url: URL) -> String {
        var path = url.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// Starts one job per item and returns their ids.
    @discardableResult
    func download(_ refs: [NimbusFileRef], to folder: URL, policy: ConflictPolicy) async throws -> [Int] {
        var jobs: [Int] = []
        for ref in refs {
            jobs.append(try await start(ref, into: Self.folderPath(folder), name: nil, policy: policy))
        }
        return jobs
    }

    private func start(_ ref: NimbusFileRef, into folder: String, name: String?, policy: ConflictPolicy) async throws -> Int {
        let nimbusUUID = UUID()
        let step = Self.step(for: ref, into: folder, name: name, policy: policy, nimbusUUID: nimbusUUID)
        let jobId: Int
        switch step {
        case .file(let request): jobId = try await rclone.startCopyFile(request)
        case .folder(let request): jobId = try await rclone.startSync(request)
        }
        transferStore.addTransfer(
            jobId: jobId,
            operation: .copy,
            srcFs: step.srcFs,
            dstFs: step.dstFs,
            nimbusUUID: nimbusUUID
        )
        return jobId
    }
}
