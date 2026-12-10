import Foundation
import RcloneKit

/// Read-only copies of cloud files, made for opening them in an app when the
/// file isn't reachable through Finder. Each copy gets its own folder, so two
/// files with the same name never collide, and is locked (the immutable flag)
/// so apps show it as "Locked" instead of saving over a throwaway.
struct OpenCopyStore: Sendable {
    let root: URL

    /// `~/Library/Caches/<bundle id>/Open Copies`.
    static var standard: OpenCopyStore {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return OpenCopyStore(
            root: caches
                .appendingPathComponent(Bundle.main.bundleIdentifier ?? "app.casavargas.nimbus", isDirectory: true)
                .appendingPathComponent("Open Copies", isDirectory: true)
        )
    }

    /// Downloads `file` from `remote` into a fresh folder under `root` and
    /// locks it. A failed download leaves no folder behind.
    func makeCopy(of file: FileItem, remote: String, client: any RcloneClientProtocol) async throws -> URL {
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            let url = try await client.download(remote: remote, path: file.path, into: folder)
            try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: url.path)
            return url
        } catch {
            discard(folder)
            throw error
        }
    }

    /// Removes `copy`, a URL `makeCopy` returned, and its folder.
    func remove(_ copy: URL) {
        discard(copy.deletingLastPathComponent())
    }

    /// Removes copies made more than `age` seconds before `now`.
    func sweep(olderThan age: TimeInterval = 86_400, now: Date = .now) {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey]
        )) ?? []
        let cutoff = now.addingTimeInterval(-age)
        for folder in folders {
            let values = try? folder.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
            guard let date = values?.contentModificationDate ?? values?.creationDate, date < cutoff else { continue }
            discard(folder)
        }
    }

    /// Locked files can't be deleted, so the flag is cleared first.
    private func discard(_ folder: URL) {
        let fileManager = FileManager.default
        for file in (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? [] {
            try? fileManager.setAttributes([.immutable: false], ofItemAtPath: folder.appendingPathComponent(file).path)
        }
        try? fileManager.removeItem(at: folder)
    }
}
