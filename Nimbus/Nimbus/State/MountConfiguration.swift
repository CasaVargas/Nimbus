import Foundation
import Observation

enum VFSMode: String, Codable, CaseIterable {
    case readOnly = "read-only"
    case readWrite = "read-write"
}

enum MountBackend: String, Codable, CaseIterable {
    case nfs
    case fileProvider = "fileprovider"
}

struct MountConfig: Codable, Identifiable {
    var id: String { "\(remote)-\(mountPoint)" }
    let remote: String
    let mountPoint: String
    var vfsMode: VFSMode
    var autoMount: Bool
    var backend: MountBackend
    /// The drive a read-write network volume keeps rclone's cache on, fixed
    /// when the volume was added (`NetworkVolumeCache`). Missing in older
    /// configs, which means this Mac.
    var cacheDrive: DriveAssignments.Drive? = nil

    /// Remote name without the trailing colon (e.g. "GoogleDrive" from "GoogleDrive:")
    var remoteNameOnly: String {
        remote.hasSuffix(":") ? String(remote.dropLast()) : remote
    }
}

@Observable
final class MountConfigStore {
    private(set) var configs: [MountConfig] = []
    private let fileURL: URL

    init(fileURL: URL = MountConfigStore.defaultURL()) {
        self.fileURL = fileURL
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        load()
    }

    /// The user's own file, or a fresh temporary one in a process that only
    /// hosts tests or previews: those share the Mac with the installed app.
    static func defaultURL(context: LaunchContext = .current) -> URL {
        guard context.managesSystemProcesses else {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("Nimbus-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
                .appendingPathComponent("mount-configs-\(UUID().uuidString).json")
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Nimbus", isDirectory: true)
            .appendingPathComponent("mount-configs.json")
    }

    func addConfig(_ config: MountConfig) {
        configs.append(config)
        save()
    }

    func removeConfig(id: String) {
        configs.removeAll { $0.id == id }
        save()
    }

    func toggleAutoMount(id: String) {
        if let index = configs.firstIndex(where: { $0.id == id }) {
            configs[index].autoMount.toggle()
            save()
        }
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            configs = try JSONDecoder().decode([MountConfig].self, from: data)
        } catch {
            configs = []
        }
    }

    private func save() {
        do {
            let data = try JSONEncoder().encode(configs)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Log but don't crash
        }
    }
}
