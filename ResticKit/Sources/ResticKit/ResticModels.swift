import Foundation

public struct ResticVersion: Equatable, Comparable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    /// The first release with `restore --overwrite`, which keeps a restore
    /// from replacing files, and with exit codes for a missing repository.
    public static let minimum = ResticVersion(major: 0, minor: 17, patch: 0)

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// Reads the first line of `restic version`:
    /// `restic 0.20.0 compiled with go1.27.4 on darwin/arm64`. A build between
    /// releases has a suffix (`0.20.0-dev`), which is ignored.
    public init?(versionOutput: String) {
        let words = versionOutput.split(whereSeparator: \.isWhitespace)
        guard words.count >= 2, words[0] == "restic" else { return nil }
        let numbers = words[1].prefix { $0.isNumber || $0 == "." }.split(separator: ".").map { Int($0) }
        guard numbers.count == 3, let major = numbers[0], let minor = numbers[1], let patch = numbers[2] else {
            return nil
        }
        self.init(major: major, minor: minor, patch: patch)
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (lhs: ResticVersion, rhs: ResticVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

/// One backup run in a repository.
public struct ResticSnapshot: Decodable, Equatable, Identifiable, Sendable {
    public let id: String
    public let shortID: String
    public let time: Date
    public let hostname: String
    public let username: String
    /// The folders that were backed up, as named on the machine they came from.
    public let paths: [String]
    public let tags: [String]

    private enum CodingKeys: String, CodingKey {
        case id, time, hostname, username, paths, tags
        case shortID = "short_id"
    }

    public init(id: String, shortID: String, time: Date, hostname: String, username: String,
                paths: [String], tags: [String]) {
        self.id = id
        self.shortID = shortID
        self.time = time
        self.hostname = hostname
        self.username = username
        self.paths = paths
        self.tags = tags
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        shortID = try values.decodeIfPresent(String.self, forKey: .shortID) ?? String(id.prefix(8))
        let text = try values.decode(String.self, forKey: .time)
        guard let date = ResticTime.parse(text) else {
            throw DecodingError.dataCorruptedError(forKey: .time, in: values, debugDescription: "Not a time: \(text)")
        }
        time = date
        // restic leaves out what is empty.
        hostname = try values.decodeIfPresent(String.self, forKey: .hostname) ?? ""
        username = try values.decodeIfPresent(String.self, forKey: .username) ?? ""
        paths = try values.decodeIfPresent([String].self, forKey: .paths) ?? []
        tags = try values.decodeIfPresent([String].self, forKey: .tags) ?? []
    }
}

/// A file or folder inside a snapshot.
public struct ResticEntry: Decodable, Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Sendable {
        case folder, file, symlink
        /// A device, socket or pipe.
        case other
    }

    public var id: String { path }
    public let name: String
    /// From the snapshot's root, such as `/Users/me/notes.txt`.
    public let path: String
    public let kind: Kind
    /// nil for anything but a file.
    public let size: Int64?
    public let modified: Date?

    private enum CodingKeys: String, CodingKey {
        case name, path, type, size, mtime
    }

    public init(name: String, path: String, kind: Kind, size: Int64?, modified: Date?) {
        self.name = name
        self.path = path
        self.kind = kind
        self.size = size
        self.modified = modified
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decode(String.self, forKey: .name)
        path = try values.decode(String.self, forKey: .path)
        kind = switch try values.decode(String.self, forKey: .type) {
        case "dir": .folder
        case "file": .file
        case "symlink": .symlink
        default: .other
        }
        // restic leaves the size out of an empty file.
        size = kind == .file ? try values.decodeIfPresent(Int64.self, forKey: .size) ?? 0 : nil
        modified = try values.decodeIfPresent(String.self, forKey: .mtime).flatMap(ResticTime.parse)
    }
}

public struct ResticRestoreProgress: Equatable, Sendable {
    /// 0…1.
    public let fraction: Double
    public let bytesRestored: Int64
    public let totalBytes: Int64

    public init(fraction: Double, bytesRestored: Int64, totalBytes: Int64) {
        self.fraction = fraction
        self.bytesRestored = bytesRestored
        self.totalBytes = totalBytes
    }
}

public struct ResticRestoreSummary: Equatable, Sendable {
    /// Files and folders written.
    public let itemsRestored: Int
    /// Files left alone because one of the same name was already there.
    public let filesSkipped: Int
    public let bytesRestored: Int64

    public init(itemsRestored: Int, filesSkipped: Int, bytesRestored: Int64) {
        self.itemsRestored = itemsRestored
        self.filesSkipped = filesSkipped
        self.bytesRestored = bytesRestored
    }
}

enum ResticTime {
    /// RFC 3339 with up to nine fractional digits, which Foundation's parser
    /// doesn't promise to read; milliseconds are kept.
    static func parse(_ text: String) -> Date? {
        guard let dot = text.firstIndex(of: ".") else {
            return try? Date(text, strategy: .iso8601)
        }
        let digits = text[text.index(after: dot)...].prefix { $0.isASCII && $0.isNumber }
        let whole = String(text[..<dot]) + String(text[digits.endIndex...])
        guard let date = try? Date(whole, strategy: .iso8601) else { return nil }
        return date.addingTimeInterval((Double("0." + digits.prefix(3)) ?? 0))
    }
}
