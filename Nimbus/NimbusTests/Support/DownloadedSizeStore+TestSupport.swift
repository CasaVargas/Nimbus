import Foundation
@testable import Nimbus

extension DownloadedSizeStore {
    /// Records a dummy file of `size` bytes under `identifier`, removing the
    /// temporary file before returning. For tests that only check store
    /// pruning (`moved`, `removed`, `removeAll`) and don't inspect file bytes.
    func recordSample(
        _ identifier: String,
        contentVersion: Data,
        size: Int,
        domain: String
    ) throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("DownloadedSizeStoreSample-\(UUID().uuidString)")
        try Data(repeating: 0x41, count: size).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        try record(identifier, contentVersion: contentVersion, contentsAt: url, domain: domain)
    }
}
