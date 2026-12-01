import Foundation
import Testing

@testable import Nimbus

/// #206 part 2b: network volumes keep rclone's cache on the drive chosen when
/// they were added, wait for it, and never fall back to this Mac.
@Suite("Network volume cache")
struct NetworkVolumeCacheTests {
    private let drive = DriveAssignments.Drive(path: "/Volumes/Photos SSD", volumeUUID: "E9A0-C4")

    private func config(_ mode: VFSMode = .readWrite, drive: DriveAssignments.Drive? = nil) -> MountConfig {
        MountConfig(remote: "gdrive:", mountPoint: "/Users/me/gdrive", vfsMode: mode,
                    autoMount: true, backend: .nfs, cacheDrive: drive)
    }

    @Test func readOnlyArgumentsAreUnchanged() {
        let plain = MountManager.nfsArguments(remote: "gdrive:", port: 19049, readOnly: true)
        let withDrive = MountManager.nfsArguments(remote: "gdrive:", port: 19049, readOnly: true,
                                                  cacheDirectory: "/Volumes/X/.Nimbus/id/rclone-cache")
        #expect(plain == ["serve", "nfs", "gdrive:", "--addr", "localhost:19049", "--read-only"])
        #expect(withDrive == plain)
    }

    @Test func readWriteArgumentsGainTheCacheDirectory() {
        #expect(MountManager.nfsArguments(remote: "gdrive:", port: 19049, readOnly: false)
            == ["serve", "nfs", "gdrive:", "--addr", "localhost:19049", "--vfs-cache-mode", "writes"])
        #expect(MountManager.nfsArguments(remote: "gdrive:", port: 19049, readOnly: false, cacheDirectory: "/c")
            == ["serve", "nfs", "gdrive:", "--addr", "localhost:19049", "--vfs-cache-mode", "writes", "--cache-dir", "/c"])
    }

    @Test func anOldConfigStillDecodesAsThisMac() throws {
        let json = #"[{"remote":"gdrive:","mountPoint":"/Users/me/gdrive","vfsMode":"read-write","autoMount":true,"backend":"nfs"}]"#
        let decoded = try JSONDecoder().decode([MountConfig].self, from: Data(json.utf8))
        #expect(decoded.first?.cacheDrive == nil)
        #expect(NetworkVolumeCache.plan(for: decoded[0], installID: "id", mounted: { $0 }) == .thisMac)
    }

    @Test func aConfigKeepsItsDrive() throws {
        let data = try JSONEncoder().encode([config(drive: drive)])
        let decoded = try JSONDecoder().decode([MountConfig].self, from: data)
        #expect(decoded.first?.cacheDrive == drive)
    }

    @Test func noFallbackToThisMacWhileTheDriveIsMissing() {
        #expect(NetworkVolumeCache.plan(for: config(drive: drive), installID: "id", mounted: { _ in nil })
            == .waiting(driveName: "Photos SSD"))
    }

    @Test func aMountedDriveGetsTheCacheUnderItsCurrentPath() {
        let renamed = DriveAssignments.Drive(path: "/Volumes/Photos SSD 1", volumeUUID: "E9A0-C4")
        #expect(NetworkVolumeCache.plan(for: config(drive: drive), installID: "abc", mounted: { _ in renamed })
            == .drive(cacheDirectory: "/Volumes/Photos SSD 1/.Nimbus/abc/rclone-cache"))
    }

    @Test func readOnlyNeedsNoDrive() {
        #expect(NetworkVolumeCache.plan(for: config(.readOnly, drive: drive), installID: "id", mounted: { _ in nil })
            == .readOnly)
    }

    @Test func waitingVolumesSurviveAnotherMount() {
        #expect(NetworkVolumeCache.idsToRestore(mounted: ["b"], waiting: ["a"]) == ["a", "b"])
        #expect(NetworkVolumeCache.idsToRestore(mounted: ["a"], waiting: ["a"]) == ["a"])
    }

    @Test func cacheFoldersAreCreatedPrivate() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("nvc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = NetworkVolumeCache.cacheDirectory(root: root.path, installID: "id")
        try NetworkVolumeCache.prepare(dir)
        for path in [root.appendingPathComponent(".Nimbus").path, root.appendingPathComponent(".Nimbus/id").path, dir] {
            let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
            #expect(mode == 0o700, "\(path)")
        }
    }

    @Test func aNewVolumeTakesOnlyAnEligibleDrive() {
        let defaults = UserDefaults(suiteName: "nvc-\(UUID().uuidString)")!
        #expect(NetworkVolumeCache.driveForNewVolume(readOnly: false, defaults: defaults) == nil)
        defaults.set("/Volumes/Photos SSD", forKey: ExternalStorage.settingKey)
        #expect(NetworkVolumeCache.driveForNewVolume(readOnly: false, defaults: defaults, check: { _ in .notConnected }) == nil)
        #expect(NetworkVolumeCache.driveForNewVolume(readOnly: true, defaults: defaults, check: { _ in .eligible }) == nil)
        #expect(NetworkVolumeCache.driveForNewVolume(readOnly: false, defaults: defaults, check: { _ in .eligible })?.path
            == "/Volumes/Photos SSD")
    }

    @Test func drivesMatchByUUIDFirst() {
        let renamed = DriveAssignments.Drive(path: "/Volumes/Other", volumeUUID: "e9a0-c4")
        #expect(MountManager.isSameDrive(drive, renamed))
        #expect(!MountManager.isSameDrive(drive, DriveAssignments.Drive(path: "/Volumes/Photos SSD", volumeUUID: "X")))
        #expect(MountManager.isSameDrive(DriveAssignments.Drive(path: "/V/a", volumeUUID: nil),
                                         DriveAssignments.Drive(path: "/V/a", volumeUUID: "Y")))
    }
}
