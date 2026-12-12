import AppKit
import Foundation
import Observation
import RcloneKit
import UniformTypeIdentifiers

/// Carries out `BrowserOpenRoute`s for Open in the browser: Google documents
/// open on the web, files open from their Finder URL or from a read-only
/// copy, and a file no app can open falls back to Quick Look. The outside
/// world is reached through `Seams`, so tests can record what happens.
@MainActor @Observable
final class BrowserOpener {
    struct Seams {
        /// Whether some app can open `file`, judged by its name before anything is downloaded.
        var hasApp: @MainActor (FileItem) -> Bool
        /// The file's File Provider URL, nil when Finder can't supply it.
        var finderURL: @MainActor (_ path: String) async -> URL?
        var makeCopy: @MainActor (FileItem) async throws -> URL
        /// Removes a copy `makeCopy` returned, folder and all.
        var removeCopy: @MainActor (URL) -> Void
        /// Removes copies old enough to be forgotten; starts no later work.
        var sweepCopies: @MainActor () -> Void
        /// Opens the URL (a web address or a local file); throws when it can't be opened.
        var open: @MainActor (URL) async throws -> Void
        var preview: @MainActor ([FileItem]) -> Void
    }

    /// A file that couldn't be opened, and why.
    struct Failure {
        let file: FileItem
        let error: Error
    }

    private let seams: Seams
    /// Paths whose copy is downloading, so opening one again meanwhile doesn't start a second.
    private var copying: Set<String> = []

    /// True while any copy downloads.
    var isPreparing: Bool { !copying.isEmpty }

    init(seams: Seams) {
        self.seams = seams
    }

    /// Whether an app is installed that opens files like `file`: by the type
    /// its extension names, or plain data when it has none. Deliberately the
    /// same as an unknown extension, whose dynamic type is plain data too: a
    /// README opens in whatever claims data, else in Quick Look.
    static func hasApp(for file: FileItem) -> Bool {
        let type = UTType(filenameExtension: (file.name as NSString).pathExtension) ?? .data
        return NSWorkspace.shared.urlForApplication(toOpen: type) != nil
    }

    /// LaunchServices found no app for the file, whatever `hasApp` guessed.
    private static func isNoApplication(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == NSOSStatusErrorDomain && error.code == Int(kLSApplicationNotFoundErr)
    }

    /// Opens each routed file in order. Files no app can open are shown in
    /// one Quick Look at the end, without being downloaded when that was
    /// known beforehand. A file that fails doesn't stop the rest; the
    /// failures are returned.
    func open(_ routes: [(file: FileItem, route: BrowserOpenRoute)]) async -> [Failure] {
        var failures: [Failure] = []
        var withoutApp: [FileItem] = []
        var sweepPending = true
        for (file, route) in routes {
            do {
                switch route {
                case .web(let url):
                    try await seams.open(url)
                case .finder, .copy:
                    guard seams.hasApp(file) else {
                        withoutApp.append(file)
                        continue
                    }
                    try await openLocally(file, route: route, sweepPending: &sweepPending)
                }
            } catch where Self.isNoApplication(error) {
                withoutApp.append(file)
            } catch {
                failures.append(Failure(file: file, error: error))
            }
        }
        if !withoutApp.isEmpty { seams.preview(withoutApp) }
        return failures
    }

    /// Opens `file` from its Finder URL when the route wants it and Finder can
    /// supply one, else from a read-only copy, which is removed again if it
    /// can't be opened. Does nothing when another Open is already making the
    /// file's copy and will open it itself. `sweepPending` is cleared when
    /// old copies were swept for this call, which happens before its first copy.
    private func openLocally(_ file: FileItem, route: BrowserOpenRoute, sweepPending: inout Bool) async throws {
        if route == .finder, let url = await seams.finderURL(file.path) {
            try await seams.open(url)
            return
        }
        guard copying.insert(file.path).inserted else { return }
        defer { copying.remove(file.path) }
        if sweepPending {
            seams.sweepCopies()
            sweepPending = false
        }
        let copy = try await seams.makeCopy(file)
        do {
            try await seams.open(copy)
        } catch {
            seams.removeCopy(copy)
            throw error
        }
    }
}
