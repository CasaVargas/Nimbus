import Foundation

/// Which Google web app opens a Drive service document. The File Provider
/// extension sets it, as a `userInfo` value and a tag byte in
/// `metadataVersion`, on documents whose backend is Drive and whose file ID
/// is valid; other service documents (Dropbox Paper, say) get none.
enum ServiceOpenKind: String, CaseIterable, Equatable, Sendable {
    case googleDocs
    case googleSheets
    case googleSlides
    case googleDrive

    /// Key in `FileProviderItem.userInfo` when a document is eligible.
    static let userInfoKey = "serviceKind"

    /// Tag byte used in `metadataVersion` when a service document has no open
    /// kind (Dropbox Paper, unresolved backend, or missing/invalid `fileID`).
    static let noKindTagByte: UInt8 = 0

    /// Distinct byte per kind for `ServiceDocumentItemState.metadataSuffix`.
    var tagByte: UInt8 {
        switch self {
        case .googleDocs: 1
        case .googleSheets: 2
        case .googleSlides: 3
        case .googleDrive: 4
        }
    }

    static func tagByte(for kind: ServiceOpenKind?) -> UInt8 {
        kind?.tagByte ?? noKindTagByte
    }

    /// Extracts and validates the target Drive file ID from rclone's `ID`.
    /// Drive shortcuts carry `"<target>\t<shortcut>"`; only the target before
    /// the first tab is kept, and it must match `[A-Za-z0-9_-]+`.
    static func actualID(from fileID: String?) -> String? {
        guard let fileID, !fileID.isEmpty else { return nil }
        let prefix = fileID.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).first
            .map(String.init) ?? ""
        guard !prefix.isEmpty, prefix.allSatisfy(isValidIDCharacter) else { return nil }
        return prefix
    }

    /// Resolves the open kind for a service document: set only when its
    /// resolved backend is `"drive"` with a valid `actualID`.
    static func resolve(
        backendType: String?,
        mimeType: String,
        fileID: String?
    ) -> ServiceOpenKind? {
        guard backendType == "drive", actualID(from: fileID) != nil else {
            return nil
        }
        return driveKind(forMimeType: mimeType)
    }

    /// Chooses the Google web app for a Drive service document from its MIME
    /// type (`ServiceDocumentPolicy.normalizedMimeType`). Ambiguous exports
    /// (including `text/plain`, which Slides also exports), Drawings, Forms,
    /// Sites, link exports and unknown types fall back to `.googleDrive`.
    static func driveKind(forMimeType mimeType: String) -> ServiceOpenKind {
        switch ServiceDocumentPolicy.normalizedMimeType(mimeType) {
        case "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
             "application/vnd.oasis.opendocument.text",
             "application/rtf",
             "text/rtf",
             "text/markdown",
             "application/epub+zip":
            .googleDocs
        case "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
             "application/vnd.oasis.opendocument.spreadsheet",
             "text/csv",
             "text/tab-separated-values":
            .googleSheets
        case "application/vnd.openxmlformats-officedocument.presentationml.presentation",
             "application/vnd.oasis.opendocument.presentation":
            .googleSlides
        default:
            .googleDrive
        }
    }

    private static func isValidIDCharacter(_ character: Character) -> Bool {
        guard let ascii = character.asciiValue else { return false }
        return (ascii >= 65 && ascii <= 90)
            || (ascii >= 97 && ascii <= 122)
            || (ascii >= 48 && ascii <= 57)
            || ascii == 95
            || ascii == 45
    }
}
