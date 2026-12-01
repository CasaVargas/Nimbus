import AppIntents
import Foundation
import UniformTypeIdentifiers

/// **Keep Downloaded**: the same as Finder's action and the inspector's
/// switch.
struct KeepDownloadedIntent: AppIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("Keep Downloaded", comment: "Name of an action: files or folders stay downloaded to this Mac.")
    static let description = IntentDescription(
        "Keeps files or folders in your clouds downloaded on this Mac, so they open offline.",
        categoryName: LocalizedStringResource("Offline", comment: "Category of Shortcuts actions that keep files on this Mac. Adjective: available without a connection."))

    @Parameter(title: LocalizedStringResource("Files", comment: "Files, as a plain noun: the tab of a cloud that lists its files, the label before a count of files, and a Shortcuts parameter."), supportedContentTypes: [.item])
    var files: [IntentFile]

    static var parameterSummary: some ParameterSummary {
        Summary("Keep \(\.$files) downloaded")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let count = try await KeepDownloadedSupport.set(true, files: files)
        return .result(dialog: "\(KeepDownloadedSupport.message(keep: true, count: count))")
    }
}

/// **Allow Removing Download**: undoes Keep Downloaded; macOS may then free
/// the space when it needs to.
struct AllowRemovingDownloadIntent: AppIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("Allow Removing Download", comment: "Name of an action, the opposite of Keep Downloaded: macOS may again remove the downloaded copy from this Mac. The file stays in the cloud.")
    static let description = IntentDescription(
        "Lets macOS remove the downloaded copies of files or folders in your clouds when it needs space.",
        categoryName: LocalizedStringResource("Offline", comment: "Category of Shortcuts actions that keep files on this Mac. Adjective: available without a connection."))

    @Parameter(title: LocalizedStringResource("Files", comment: "Files, as a plain noun: the tab of a cloud that lists its files, the label before a count of files, and a Shortcuts parameter."), supportedContentTypes: [.item])
    var files: [IntentFile]

    static var parameterSummary: some ParameterSummary {
        Summary("Allow removing download of \(\.$files)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let count = try await KeepDownloadedSupport.set(false, files: files)
        return .result(dialog: "\(KeepDownloadedSupport.message(keep: false, count: count))")
    }
}

enum KeepDownloadedSupport {
    /// Resolves every file first, so one file outside Nimbus changes nothing.
    @MainActor
    static func set(_ keep: Bool, files: [IntentFile]) async throws -> Int {
        guard !files.isEmpty else { throw ShortcutError.noFile }
        var targets: [ShortcutTarget] = []
        for file in files {
            guard let url = file.fileURL else { throw ShortcutError.noFile }
            targets.append(try await ShortcutTarget.resolve(url))
        }
        let bridge = try IntentServices.require().fileProviderBridge
        for target in targets {
            do {
                try await bridge.setKeepDownloaded(keep, remote: target.remote, path: target.path)
            } catch {
                throw ShortcutError.service(String(localized: "Couldn't change “\((target.path as NSString).lastPathComponent)”: \(UserFacingError.text(error))",
                                                   comment: "Why keeping a file downloaded failed. First: the file's name. Second: the reason."))
            }
        }
        return targets.count
    }

    static func message(keep: Bool, count: Int) -> String {
        keep
            ? String(localized: "Keeping \(count) items downloaded.",
                     comment: "Shown after the Keep Downloaded action. The number is how many files or folders.")
            : String(localized: "macOS may now remove the download of \(count) items.",
                     comment: "Shown after the Allow Removing Download action. The number is how many files or folders.")
    }
}
