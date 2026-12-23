import Foundation
import Synchronization

public final class RcloneClient: @unchecked Sendable {
    public private(set) var port: Int
    private let session: URLSession
    /// Read on every request, from whatever task makes it, and replaced when
    /// the daemon restarts (or the extension learns new ones), so it's
    /// guarded rather than relying on `port`'s set-only-at-startup rule.
    private let storedCredentials: Mutex<RCCredentials?>

    public var credentials: RCCredentials? {
        storedCredentials.withLock { $0 }
    }

    // One key per remote so Finder and Nimbus never overwrite each other's
    // pauses. Only the name is stored. Config calls must remain available.
    private let authDefaults: UserDefaults?

    public func needsSignIn(_ name: String) -> Bool {
        Self.needsSignIn(name, in: authDefaults)
    }

    public static func needsSignIn(_ name: String, in defaults: UserDefaults?) -> Bool {
        defaults?.bool(forKey: "expiredTrust.\(name)") == true
    }

    func resumeAfterSignIn(_ name: String) {
        authDefaults?.removeObject(forKey: "expiredTrust.\(name)")
    }

    private func checkAccess(_ filesystems: [String]) throws -> Set<String> {
        guard authDefaults != nil else { return [] }
        let names = Set(filesystems.compactMap { fs -> String? in
            guard let colon = fs.firstIndex(of: ":"), colon != fs.startIndex,
                  !fs[..<colon].contains("/") else { return nil }
            return String(fs[..<colon])
        })
        if names.contains(where: needsSignIn) {
            throw RcloneError.requestFailed(status: 403, message: "Trust token expired, please reauth")
        }
        return names
    }

    private func recordExpiry(_ error: RcloneError, names: Set<String>) {
        // A transfer between two clouds doesn't say which side expired.
        guard names.count == 1, let name = names.first,
              case .requestFailed(_, let message) = error,
              message.localizedCaseInsensitiveContains("trust token expired") else { return }
        authDefaults?.set(true, forKey: "expiredTrust.\(name)")
    }

    public init(port: Int = 5572, credentials: RCCredentials? = nil, session: URLSession? = nil,
                authDefaults: UserDefaults? = nil) {
        self.authDefaults = authDefaults
        self.port = port
        self.storedCredentials = Mutex(credentials)
        self.session = session ?? {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 30
            // 900, not 300: an OAuth config/create blocks while rclone waits
            // on the browser callback, and timeoutIntervalForResource is the
            // hard ceiling for the whole transfer regardless of any
            // per-request timeoutInterval.
            config.timeoutIntervalForResource = 900
            return URLSession(configuration: config)
        }()
    }

    public func updatePort(_ newPort: Int) {
        port = newPort
    }

    public func updateCredentials(_ newCredentials: RCCredentials?) {
        storedCredentials.withLock { $0 = newCredentials }
    }

    /// Every request to the daemon goes through here, so none can forget
    /// the Authorization header.
    private func makeRequest(url: URL, method: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let credentials {
            request.setValue(credentials.authorizationHeader, forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private var baseURL: String {
        "http://127.0.0.1:\(port)"
    }

    /// The stats group every synchronous rc call shares (see `call`).
    public static let synchronousCallsGroup = "nimbus-synchronous-calls"

    /// - Parameter timeout: Per-request override for the session's default
    ///   30s request timeout. Pass a larger value for endpoints that are
    ///   inherently slow on big accounts (e.g. `operations/about` computing
    ///   quota on a large Google Workspace drive).
    public func call<T: Decodable & Sendable>(
        _ endpoint: String,
        params: [String: any Sendable] = [:],
        timeout: TimeInterval? = nil
    ) async throws -> T {
        var params = params
        // rclone runs every rc call as a job with its own stats
        // group and keeps at most 1000 groups (--max-stats-groups), dropping
        // the oldest. Nimbus can make hundreds of calls a minute, so a long copy
        // lost its stats after a few minutes and its progress showed 0 KB
        // while it kept running. Synchronous calls share one group instead;
        // `_async` jobs keep their own, which the progress polls read.
        if params["_async"] == nil, params["_group"] == nil {
            params["_group"] = Self.synchronousCallsGroup
        }
        let body = try JSONSerialization.data(withJSONObject: params)
        let names = try checkAccess(["fs", "srcFs", "dstFs"].compactMap { params[$0] as? String })
        do {
            return try await post(endpoint, body: body, timeout: timeout)
        } catch let error as RcloneError {
            recordExpiry(error, names: names)
            throw error
        }
    }

    public func call<T: Decodable & Sendable, Parameters: Encodable & Sendable>(
        _ endpoint: String,
        parameters: Parameters
    ) async throws -> T {
        try await post(endpoint, body: JSONEncoder().encode(parameters))
    }

    private func post<T: Decodable & Sendable>(
        _ endpoint: String,
        body: Data,
        timeout: TimeInterval? = nil
    ) async throws -> T {
        let url = URL(string: "\(baseURL)/\(endpoint)")!
        var request = makeRequest(url: url, method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let timeout {
            request.timeoutInterval = timeout
        }
        request.httpBody = body

        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw RcloneError.invalidResponse
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            if let errorResponse = try? JSONDecoder().decode(RcloneErrorResponse.self, from: data) {
                throw RcloneError.requestFailed(
                    status: errorResponse.status ?? httpResponse.statusCode,
                    message: errorResponse.error
                )
            }
            let body = String(data: data, encoding: .utf8) ?? "unknown"
            throw RcloneError.requestFailed(
                status: httpResponse.statusCode,
                message: body
            )
        }

        // Some RC endpoints report an API error with a successful HTTP status.
        // Detect that shape before decoding an endpoint-specific response.
        // rclone's error envelope carries `path`/`status`; `job/status` bodies
        // also have an `error` field ("" or the job's failure) but are not
        // API errors, so the envelope keys are required.
        if let errorResponse = try? JSONDecoder().decode(RcloneErrorResponse.self, from: data),
           !errorResponse.error.isEmpty,
           errorResponse.path != nil || errorResponse.status != nil {
            throw RcloneError.requestFailed(
                status: errorResponse.status ?? httpResponse.statusCode,
                message: errorResponse.error
            )
        }

        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw RcloneError.decodingError(error.localizedDescription)
        }
    }

    public func call(
        _ endpoint: String,
        params: [String: any Sendable] = [:]
    ) async throws {
        let _: EmptyResponse = try await call(endpoint, params: params)
    }

    /// Characters safe to leave literal in the `/[fs]/path` download URL.
    /// Everything else (spaces, brackets, colons, unicode, "•", …) gets
    /// percent-encoded; rclone decodes the path server-side.
    private static let downloadPathAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~/")
        return set
    }()

    /// Downloads a file's bytes from the daemon over HTTP and writes them to
    /// `destination`, replacing anything already there. rclone needs no
    /// access to the local filesystem, which makes this safe for sandboxed
    /// callers. The response is written to disk as it arrives, never held
    /// in memory.
    public func downloadFile(fs: String, remote: String, to destination: URL) async throws {
        let names = try checkAccess([fs])
        // rclone's RC API has NO download method — operations/cat does not
        // exist (404 "couldn't find method"). File content is served over
        // plain HTTP when rcd runs with --rc-serve (RcloneDaemon passes it):
        //   GET /[<fs>]/<path from fs root>
        // Verified live against rclone rcd: GET /%5Bgdrive:%5D/file.pdf → 200.
        let encFs = fs.addingPercentEncoding(withAllowedCharacters: Self.downloadPathAllowed) ?? fs
        let encRemote = remote.addingPercentEncoding(withAllowedCharacters: Self.downloadPathAllowed) ?? remote
        guard let url = URL(string: "\(baseURL)/%5B\(encFs)%5D/\(encRemote)") else {
            throw RcloneError.invalidResponse
        }
        var request = makeRequest(url: url, method: "GET")
        request.timeoutInterval = 600

        // The async download leaves its temporary file for the caller to
        // dispose of.
        let (temporary, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: temporary) }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw RcloneError.invalidResponse
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            // On an error status the "file" is rclone's short error text.
            let body = (try? String(contentsOf: temporary, encoding: .utf8)) ?? "unknown"
            let error = RcloneError.requestFailed(status: httpResponse.statusCode, message: body)
            recordExpiry(error, names: names)
            throw error
        }

        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    /// Uploads a local file to a remote via rclone's `operations/uploadfile`
    /// endpoint using multipart form data. Safe from sandboxed callers since
    /// the extension reads the file and sends bytes over HTTP.
    ///
    /// `remote` is the destination *directory*; the uploaded object's name
    /// comes from the multipart part's `filename`, not necessarily from
    /// `localURL`. Pass `filename` explicitly when the on-disk staging file's
    /// name (e.g. a File Provider system temp name) doesn't match the
    /// desired remote name — otherwise it defaults to `localURL`'s last path
    /// component.
    public func uploadFile(from localURL: URL, fs: String, remote: String, filename: String? = nil) async throws {
        try await uploadData(
            try Data(contentsOf: localURL), fs: fs, remote: remote,
            filename: filename ?? localURL.lastPathComponent)
    }

    /// Uploads `data` as the file `filename` in the directory `remote`, via
    /// the same `operations/uploadfile` endpoint as `uploadFile`.
    public func uploadData(_ fileData: Data, fs: String, remote: String, filename: String) async throws {
        let names = try checkAccess([fs])
        // rclone reads `fs`/`remote` from the URL query ONLY — multipart
        // form fields for them come back 400 "Didn't find key \"remote\""
        // (verified against rclone rcd). The body carries just the file part.
        var components = URLComponents(string: "\(baseURL)/operations/uploadfile")!
        components.queryItems = [
            URLQueryItem(name: "fs", value: fs),
            URLQueryItem(name: "remote", value: remote),
        ]
        guard let url = components.url else { throw RcloneError.invalidResponse }
        let boundary = UUID().uuidString
        var request = makeRequest(url: url, method: "POST")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 600

        var body = Data()
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\nContent-Type: application/octet-stream\r\n\r\n".data(using: .utf8)!)
        body.append(fileData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        request.httpBody = body

        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw RcloneError.invalidResponse
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            let responseBody = String(data: data, encoding: .utf8) ?? "unknown"
            let error = RcloneError.requestFailed(status: httpResponse.statusCode, message: responseBody)
            recordExpiry(error, names: names)
            throw error
        }
    }

    public func healthCheck() async -> Bool {
        do {
            let _: EmptyResponse = try await call("rc/noop")
            return true
        } catch {
            return false
        }
    }
}

private struct EmptyResponse: Decodable {}
