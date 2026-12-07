import Foundation

/// An rclone fs string taken apart the way rclone does it (`fs/fspath/path.go`):
/// a configured remote (`"gdrive:Work"`), an on-the-fly backend
/// (`":s3,provider=AWS:bucket"`), or a local path (`"/Volumes/x"`), with the
/// connection-string parameters between the name and the `:`
/// (`"gdrive,shared_with_me=true:Work"`).
///
/// As rclone on macOS: a one-letter name is a remote (`s:/home` is remote `s`
/// at `/home`); rclone only treats `C:\` as a drive on Windows.
///
/// Two values are equal when they mean the same: name, parameters and path,
/// however the parameters were written.
public struct RcloneConnectionString: Equatable, Sendable {
    public enum ParseError: Error, Equatable, Sendable {
        case cantBeEmpty
        case configName
        case configNameEmpty
        case invalidCharacters
        case badConfigParam
        case emptyConfigParam
        case param
        case value
        case quotedValue
        case afterQuote
    }

    /// rclone's `Parsed.Name`: `"gdrive"`, or `":drive"` for an on-the-fly
    /// backend. Nil for a local path.
    public let name: String?
    /// Connection-string parameters; a bare key (`shared_with_me`) is `"true"`.
    public let params: [String: String]
    /// The path after the `:` as written (`"Work"`, `"/abs"`, `""`), or the
    /// whole local path.
    public let path: String
    /// rclone's `Parsed.ConfigString`: everything before the `:` exactly as
    /// written (`"gdrive,shared_with_me"`), for callers that must keep the
    /// user's spelling. Normalized for a value built here. Empty for a local path.
    public let configString: String

    /// A configured remote or an on-the-fly backend, without validation.
    /// The string it formats to quotes every parameter value (`formatted`).
    public init(name: String, params: [String: String] = [:], path: String) {
        self.name = name
        self.params = params
        self.path = path
        self.configString = Self.formatConfigString(name: name, params: params)
    }

    private init(localPath: String) {
        name = nil
        params = [:]
        path = localPath
        configString = ""
    }

    private init(name: String, params: [String: String], path: String, configString: String) {
        self.name = name
        self.params = params
        self.path = path
        self.configString = configString
    }

    /// The configured remote's name; nil for a local path or an on-the-fly backend.
    public var remoteName: String? {
        guard let name, !name.hasPrefix(":") else { return nil }
        return name
    }

    /// An on-the-fly target's backend type (`":drive,x=y:"` -> `"drive"`).
    public var onTheFlyBackend: String? {
        guard let name, name.hasPrefix(":") else { return nil }
        return String(name.dropFirst())
    }

    public var isLocalPath: Bool { name == nil }

    /// `path` without leading or trailing `/`.
    public var subpath: String {
        path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    /// The fs string in normalized form, parsed or built: the name, the
    /// parameters sorted by key with every value single-quoted (`'` doubled),
    /// as `configmap.Simple.String()` writes them, then `:` and the path. A
    /// local path is returned as it is. `configString` keeps the original spelling.
    public var formatted: String {
        guard let name else { return path }
        return "\(Self.formatConfigString(name: name, params: params)):\(path)"
    }

    /// Which rclone config this target opens, whatever folder it points at:
    /// the name and its normalized parameters, without the path. Every local
    /// path shares one identity (rclone's `local` backend).
    public var canonicalConfigIdentity: String {
        guard let name else { return Self.localIdentity }
        return Self.formatConfigString(name: name, params: params)
    }

    static let localIdentity = ":local"

    /// The same target with `extra` set over its parameters.
    public func merging(_ extra: [String: String]) -> Self {
        guard let name else { return self }
        return Self(name: name, params: params.merging(extra) { _, new in new }, path: path)
    }

    /// The same target without the parameters in `keys`.
    public func removing(keys: Set<String>) -> Self {
        guard let name else { return self }
        return Self(name: name, params: params.filter { !keys.contains($0.key) }, path: path)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name && lhs.params == rhs.params && lhs.path == rhs.path
    }

    private static func formatConfigString(name: String, params: [String: String]) -> String {
        var text = name
        for key in params.keys.sorted() {
            let value = params[key, default: ""].replacingOccurrences(of: "'", with: "''")
            text += ",\(key)='\(value)'"
        }
        return text
    }

    // MARK: Parsing

    /// Parses `fs` as rclone's `fspath.Parse` does.
    public init(parsing fs: String) throws {
        guard !fs.isEmpty else { throw ParseError.cantBeEmpty }
        // No `:` at all: a local path.
        guard fs.contains(":") else {
            self.init(localPath: fs)
            return
        }

        enum State { case configName, param, value, quotedValue, afterQuote, done }
        let scalars = Array(fs.unicodeScalars)
        func text(_ range: Range<Int>) -> String {
            var view = String.UnicodeScalarView()
            view.append(contentsOf: scalars[range])
            return String(view)
        }

        var state = State.configName
        var index = 0
        var previous = 0
        var quote: Unicode.Scalar = "'"
        var param = ""
        var doubled = false
        var name = ""
        var params: [String: String] = [:]

        scan: while index < scalars.count {
            let c = scalars[index]
            switch state {
            case .configName:
                if index == 0, c == ":" {
                    break
                } else if c == "/" || c == "\\" {
                    // A separator before any `:` or `,`: a local path, unless
                    // it was meant as an on-the-fly backend.
                    if scalars[0] == ":" { throw ParseError.invalidCharacters }
                    self.init(localPath: fs)
                    return
                } else if c == ":" || c == "," {
                    name = text(0..<index)
                    try Self.checkRemoteName(name + ":")
                    previous = index + 1
                    if c == ":" {
                        state = .done
                        break scan
                    }
                    state = .param
                }
            case .param:
                if c == ":" || c == "," || c == "=" {
                    param = text(previous..<index)
                    guard !param.isEmpty else { throw ParseError.emptyConfigParam }
                    previous = index + 1
                    if c == "=" {
                        state = .value
                        break
                    }
                    params[param] = "true"
                    if c == ":" {
                        state = .done
                        break scan
                    }
                } else if !Self.isConfigParamCharacter(c) {
                    throw ParseError.badConfigParam
                }
            case .value:
                if c == "'" || c == "\"" {
                    // A quote opens a quoted value only as its first character.
                    if index == previous {
                        quote = c
                        state = .quotedValue
                        previous = index + 1
                        doubled = false
                    }
                } else if c == ":" || c == "," {
                    params[param] = text(previous..<index)
                    previous = index + 1
                    if c == ":" {
                        state = .done
                        break scan
                    }
                    state = .param
                }
            case .quotedValue:
                if c == quote { state = .afterQuote }
            case .afterQuote:
                if c == ":" || c == "," {
                    var value = text(previous..<(index - 1))
                    if doubled {
                        value = value.replacingOccurrences(of: "\(quote)\(quote)", with: "\(quote)")
                    }
                    params[param] = value
                    previous = index + 1
                    if c == ":" {
                        state = .done
                        break scan
                    }
                    state = .param
                } else if c == quote {
                    // A doubled quote is a literal quote.
                    state = .quotedValue
                    doubled = true
                } else {
                    throw ParseError.afterQuote
                }
            case .done:
                break scan
            }
            index += 1
        }

        switch state {
        case .configName: throw ParseError.configName
        case .param: throw ParseError.param
        case .value: throw ParseError.value
        case .quotedValue: throw ParseError.quotedValue
        case .afterQuote: throw ParseError.afterQuote
        case .done: break
        }
        self.init(
            name: name,
            params: params,
            path: text((index + 1)..<scalars.count),
            configString: text(0..<index)
        )
    }

    /// rclone's `configNameRe`, optionally after a leading `:`. Go's
    /// `[\w…]+(?:[ -]+[\w…-]+)*` written without nested quantifiers: same
    /// names, but ICU's backtracking matcher stays linear on a long run of
    /// `-` before a bad character.
    private static let nameCharacters = #"[A-Za-z0-9_\p{L}\p{N}.+@]"#
    private static let remoteNamePattern = try! NSRegularExpression(
        pattern: "^:?\(nameCharacters)+(?:[ -](?:\(nameCharacters)|[ -])*(?:\(nameCharacters)|-))?(?::$|,)"
    )

    /// `checkRemoteName`: `nameWithColon` is the name plus `:`.
    private static func checkRemoteName(_ nameWithColon: String) throws {
        if nameWithColon == ":" || nameWithColon == "::" { throw ParseError.configNameEmpty }
        let range = NSRange(nameWithColon.startIndex..., in: nameWithColon)
        guard remoteNamePattern.firstMatch(in: nameWithColon, range: range) != nil else {
            throw ParseError.invalidCharacters
        }
    }

    private static func isConfigParamCharacter(_ c: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(c) || ("A"..."Z").contains(c) || ("0"..."9").contains(c) || c == "_" || c == "."
    }
}
