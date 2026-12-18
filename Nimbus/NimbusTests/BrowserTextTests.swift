import Foundation
import RcloneKit
import Testing
@testable import Nimbus

/// The exact English of the browser's and Finder's sentences, so moving them
/// into the String Catalogs can't change what a user reads.
@Suite("Browser and Finder text")
struct BrowserTextTests {
    // MARK: Shortcuts errors

    @Test func shortcutErrorSentences() {
        let cases: [(ShortcutError, String)] = [
            (.notRunning, "Nimbus isn't ready yet. Open Nimbus and try again."),
            (.engineNotReady, "Nimbus couldn't start its rclone engine. Open Nimbus to see what's wrong."),
            (.backupsNotLoaded, "Nimbus couldn't read your backups. Open Backups in Nimbus to see what's wrong."),
            (.backup(.notApproved), "Preview this backup once in Nimbus before it can run."),
            (.backup(.alreadyQueuedOrRunning), "This backup is already running."),
            (.backup(.storeReadOnly), "Your backups were saved by a newer Nimbus, so this one can't run them."),
            (.backup(.daemonNotConnected), "Nimbus couldn't start its rclone engine. Open Nimbus to see what's wrong."),
            (.backup(.unknownJob), "That backup no longer exists."),
            (.noFile, "Choose a file or folder in one of your clouds in Finder."),
            (.notInCloud(name: "a.txt"), "“a.txt” isn't in a Nimbus cloud in Finder."),
            (.topFolder, "Choose a file or folder inside the cloud, not the cloud itself."),
            (.cannotShare(cloud: "Dropbox"), "Dropbox's service doesn't make share links."),
            (.noLink, "The service didn't return a link."),
            (.service("Couldn't make a link: boom"), "Couldn't make a link: boom"),
        ]
        for (error, english) in cases {
            #expect(error.message == english)
            #expect(String(localized: error.localizedStringResource) == english)
        }
    }

    // MARK: Keep Downloaded

    @Test(arguments: [
        (0, "Keeping 0 items downloaded.", "macOS may now remove the download of 0 items."),
        (1, "Keeping 1 item downloaded.", "macOS may now remove the download of 1 item."),
        (2, "Keeping 2 items downloaded.", "macOS may now remove the download of 2 items."),
    ])
    func keepDownloadedDialog(count: Int, keeping: String, allowing: String) {
        #expect(KeepDownloadedSupport.message(keep: true, count: count) == keeping)
        #expect(KeepDownloadedSupport.message(keep: false, count: count) == allowing)
    }

    // MARK: Share links

    @Test func expiryTitles() {
        #expect(ShareLinkSupport.Expiry.never.title == "Never")
        #expect(ShareLinkSupport.Expiry.day.title == "1 day")
        #expect(ShareLinkSupport.Expiry.week.title == "7 days")
        #expect(ShareLinkSupport.Expiry.month.title == "30 days")
    }

    @Test func copiedCaptionPerExpiry() {
        #expect(ShareLinkSupport.copiedCaption(expiry: nil) == "Link copied.")
        #expect(ShareLinkSupport.copiedCaption(expiry: .never) == "Link copied.")
        #expect(ShareLinkSupport.copiedCaption(expiry: .day) == "Link copied. It stops working after 1 day.")
        #expect(ShareLinkSupport.copiedCaption(expiry: .week) == "Link copied. It stops working after 7 days.")
        #expect(ShareLinkSupport.copiedCaption(expiry: .month) == "Link copied. It stops working after 30 days.")
    }

    // MARK: Send to Nimbus

    private func request(files: Int, folders: Int = 0) -> SendRequest {
        var items: [SendRequest.Item] = []
        for index in 0..<files {
            items.append(.init(url: URL(fileURLWithPath: "/tmp/f\(index).txt"), isDirectory: false, size: 1_000))
        }
        for index in 0..<folders {
            items.append(.init(url: URL(fileURLWithPath: "/tmp/d\(index)"), isDirectory: true, size: nil))
        }
        return SendRequest(items: items)
    }

    @Test func sendSummaryCounts() {
        #expect(request(files: 1).summary == "1 item · 1 KB")
        #expect(request(files: 2).summary == "2 items · 2 KB")
        #expect(request(files: 0, folders: 1).summary == "1 item")
        #expect(request(files: 1, folders: 1).summary == "2 items")
    }

    @Test func sendNameList() {
        #expect(request(files: 1).nameList == "f0.txt")
        #expect(request(files: 3).nameList == "f0.txt, f1.txt, f2.txt")
        #expect(request(files: 4).nameList == "f0.txt, f1.txt, f2.txt and 1 more")
        #expect(request(files: 5).nameList == "f0.txt, f1.txt, f2.txt and 2 more")
    }

    // MARK: Browser

    @Test func fixedTopLevelErrors() {
        #expect(BrowserActionError.fixedTopLevelDelete.errorDescription
            == "Top-level folders in this cloud are fixed by its configuration. Deleting one would erase everything inside it, so Nimbus doesn't allow it.")
        #expect(BrowserActionError.fixedTopLevelRename.errorDescription
            == "Top-level folders in this cloud are fixed by its configuration, so Nimbus doesn't allow renaming them.")
        #expect(BrowserActionError.fixedTopLevelCreate.errorDescription
            == "New folders can't be created at the top level of this cloud. Open one of its folders first.")
    }

    @Test func slowListingNotice() {
        #expect(BrowserView.slowText(usesSharedGoogleID: false) == "Still loading…")
        #expect(BrowserView.slowText(usesSharedGoogleID: true)
            == "Still loading. Google is limiting the shared sign-in this cloud uses; Home has a fix.")
    }

    @Test func deleteConfirmationSentences() {
        let file = DeleteConfirmation(file: item("a.txt"), displayName: "a.txt")
        #expect(file.title == "Delete “a.txt”?")
        #expect(file.message == "The file is deleted in the cloud. It doesn't go to the Trash on this Mac.")
        let folder = DeleteConfirmation(file: item("Docs", isDir: true), displayName: "Docs")
        #expect(folder.title == "Delete “Docs”?")
        #expect(folder.message == "The folder and everything in it are deleted in the cloud. They don't go to the Trash on this Mac.")
    }

    private func item(_ name: String, isDir: Bool = false, size: Int64 = 3_100_000) -> FileItem {
        FileItem(path: name, name: name, size: size, mimeType: "", modTime: nil, isDir: isDir,
                 fileID: nil, qualifiedRemotePath: "r:\(name)")
    }

    @Test func inspectorKind() {
        #expect(FileInspector.kind(of: item("Docs", isDir: true), serviceDocument: nil) == "Folder")
        #expect(FileInspector.kind(of: item("README"), serviceDocument: nil) == "Document")
        #expect(FileInspector.kind(of: item("a.pdf"), serviceDocument: nil) == "PDF document")
        let sheet = FileItem(path: "Budget.xlsx", name: "Budget.xlsx", size: -1,
                             mimeType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                             modTime: nil, isDir: false, fileID: "1AbC", qualifiedRemotePath: "r:Budget.xlsx")
        let state = ServiceDocumentItemState(file: sheet, backendType: "drive", md5Requested: true)
        #expect(FileInspector.kind(of: sheet, serviceDocument: ServiceDocument(googleFile: sheet, state: state)) == "Google Sheets")
    }

    @Test func galleryDetail() {
        #expect(FileGallery.detail(for: item("Docs", isDir: true)) == "Folder")
        #expect(FileGallery.detail(for: item("a.bin", size: -1)) == "")
    }

    // MARK: Sort menu

    @Test func sortFieldTitlesAndStoredValues() {
        #expect(SortField.allCases.map(\.title) == ["Name", "Size", "Modified"])
        #expect(SortField.allCases.map(\.rawValue) == ["Name", "Size", "Modified"])
        #expect(SortField(rawValue: "Modified") == .modified)
    }

    // MARK: Counts

    @Test(arguments: [(0, "Copy 0 items?"), (1, "Copy 1 item?"), (2, "Copy 2 items?")])
    func confirmCopyTitle(count: Int, english: String) {
        #expect(ConfirmCopySheet.title(count: count) == english)
    }

    @Test(arguments: [(0, "0 items · 1 KB"), (1, "1 item · 1 KB"), (2, "2 items · 1 KB")])
    func confirmCopyItemsRow(count: Int, english: String) {
        #expect(ConfirmCopySheet.itemsText(count: count, total: "1 KB") == english)
    }

    @Test(arguments: [(0, "0 items to Drive"), (1, "1 item to Drive"), (2, "2 items to Drive")])
    func transferPillLabel(count: Int, english: String) {
        #expect(TransferPillView.label(count: count, destination: "Drive") == english)
    }

    @MainActor @Test func finderPillLabels() {
        func transfer(_ operation: TransferOperation, _ remote: String = "Drive") -> Transfer {
            Transfer(jobID: nil, operation: operation, srcFs: "\(remote):a", dstFs: "/Finder/a",
                     startedAt: Date(), status: .active, origin: .finder, nimbusUUID: UUID())
        }
        let download = transfer(.download)
        let delete = transfer(.delete)
        #expect(TransferPillView.label(for: [download]) == "1 item from Drive")
        #expect(TransferPillView.label(for: [delete, delete]) == "Deleting 2 items from Drive")
        #expect(TransferPillView.label(for: [delete, download]) == "2 items")
        #expect(TransferPillView.label(for: [download, transfer(.download, "Box")]) == "2 items")
    }

    @Test func transferDrawerSummary() {
        #expect(TransferDrawer.summaryText(count: 1, bytesPerSecond: 0) == "· 1 active")
        #expect(TransferDrawer.summaryText(count: 2, bytesPerSecond: 0) == "· 2 active")
        #expect(TransferDrawer.summaryText(count: 2, bytesPerSecond: 4_000_000) == "· 2 active · 4 MB/s")
    }

    @Test(arguments: [(0, "0 results"), (1, "1 result"), (2, "2 results")])
    func searchResultsCount(total: Int, english: String) {
        #expect(SearchSectionHeader.resultsText(total: total) == english)
    }

    @Test(arguments: [(2, "2 items selected"), (3, "3 items selected")])
    func inspectorSelectedCount(count: Int, english: String) {
        #expect(FileInspector.selectedText(count: count) == english)
    }

    @Test @MainActor func shareFailureTitle() {
        #expect(ShareHost.failureTitle(files: [item("a.txt")]) == "Couldn't get “a.txt” ready to share")
        #expect(ShareHost.failureTitle(files: [item("a.txt"), item("b.txt")]) == "Couldn't get the files ready to share")
    }

    // MARK: Words on screen

    @Test func volumeTabTitles() {
        #expect(VolumeTab.allCases.map(\.title) == ["Files", "Transfers", "Finder", "Settings"])
    }

    @Test @MainActor func volumeHeaderSubtitle() {
        func header(note: CloudTopology.CloudsNote?, inFinder: Bool) -> VolumeHeader {
            VolumeHeader(remote: Remote(name: "Pool", type: "combine", config: [:]), providerName: "Combined",
                         quota: StorageQuota(used: 5_000_000_000, total: nil), storageNote: note,
                         status: .connected, isInFinder: inFinder, onPrimary: {}, onSync: {}, onEdit: {})
        }
        let used = StorageQuota(used: 5_000_000_000, total: nil).usedText ?? ""
        #expect(header(note: nil, inFinder: false).subtitle == "Combined · \(used) used · Not in Finder")
        #expect(header(note: nil, inFinder: true).subtitle == "Combined · \(used) used · Shown in Finder")
        let note = CloudTopology.CloudsNote(reporting: 3, members: 4, hasOtherStorage: false)
        #expect(header(note: note, inFinder: true).subtitle
            == "Combined · \(used) used across 3 of 4 clouds · Shown in Finder")
    }

    // MARK: Fix round 1

    @Test func searchShowingText() {
        #expect(SearchSectionHeader.showingText(shown: 1, total: 1) == "Showing 1 of 1")
        #expect(SearchSectionHeader.showingText(shown: 2, total: 2) == "Showing 2 of 2")
        #expect(SearchSectionHeader.showingText(shown: 200, total: 0) == "Showing 200 of 0")
    }

    @Test func externalDriveErrors() {
        #expect(ExternalStorage.Unavailable.notConnected(volumeName: "Backup").errorDescription
            == "Can't put this cloud on Backup: the drive isn't connected.")
        #expect(ExternalStorage.Unavailable(volumeName: "Backup", reason: "The drive is read-only.").errorDescription
            == "Can't put this cloud on Backup: The drive is read-only.")
    }

    /// The list's date column: the month in full in English, as before, and
    /// short where the long form outgrows the column.
    @Test func fileDates() throws {
        let date = try #require(DateComponents(calendar: .current, year: 2026, month: 9, day: 30).date)
        func text(_ locale: String) -> String { date.formatted(FileDateText.format(for: Locale(identifier: locale))) }
        #expect(text("en_US") == "September 30, 2026")
        #expect(text("en_GB") == "30 September 2026")
        // The exact short form is ICU's to choose; it only has to be there and fit.
        let spanish = text("es_ES")
        #expect(!spanish.isEmpty)
        #expect(spanish.count < "30 de septiembre de 2026".count)
    }
}
