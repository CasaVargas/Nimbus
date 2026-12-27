import Foundation

/// Runs a command to its end, reading both outputs as they come so neither
/// pipe can fill up and stall it.
enum ResticProcess {
    struct Result: Sendable {
        let exitCode: Int32
        let lines: [String]
        let errorOutput: String
    }

    /// Only the end of stderr is kept: a restore from a flaky cloud can log
    /// for hours.
    static let errorOutputLimit = 64 * 1024

    /// - Parameters:
    ///   - input: Written to stdin before the command starts, so it must fit
    ///     in the pipe's buffer. There is then no moment where the command has
    ///     quit and the write raises SIGPIPE, which would end the app.
    ///   - keepLine: Sees each line of stdout as it arrives and returns
    ///     whether to keep it in the result.
    static func run(
        _ path: String,
        _ arguments: [String],
        input: String = "",
        environment: [String: String]? = nil,
        keepLine: @escaping @Sendable (String) -> Bool = { _ in true }
    ) async throws -> Result {
        try Task.checkCancellation()
        let running = Running()
        let result: Result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                do {
                    try running.start(path, arguments, input: input, environment: environment,
                                      keepLine: keepLine) { continuation.resume(returning: $0) }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            running.cancel()
        }
        try Task.checkCancellation()
        return result
    }

    /// `process` is only touched under `lock` until it has exited.
    private final class Running: @unchecked Sendable {
        private let lock = NSLock()
        private let process = Process()
        private var isStarted = false
        private var isCancelled = false
        private var lines: [String] = []
        private var errorOutput = Data()

        func start(
            _ path: String,
            _ arguments: [String],
            input: String,
            environment: [String: String]?,
            keepLine: @escaping @Sendable (String) -> Bool,
            finished: @escaping @Sendable (Result) -> Void
        ) throws {
            let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
            try stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try stdin.fileHandleForWriting.close()

            let group = DispatchGroup()
            try lock.withLock {
                guard !isCancelled else { throw CancellationError() }
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                if let environment { process.environment = environment }
                process.standardInput = stdin
                process.standardOutput = stdout
                process.standardError = stderr
                group.enter()
                process.terminationHandler = { _ in group.leave() }
                do {
                    // Dispatch's threads block signals and a child inherits
                    // that, which would make it deaf to `cancel()`.
                    var none = sigset_t(), previous = sigset_t()
                    sigemptyset(&none)
                    pthread_sigmask(SIG_SETMASK, &none, &previous)
                    defer { pthread_sigmask(SIG_SETMASK, &previous, nil) }
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    group.leave()
                    throw ResticError.couldNotStart(reason: error.localizedDescription)
                }
                isStarted = true
            }

            let out = stdout.fileHandleForReading, err = stderr.fileHandleForReading
            let queue = DispatchQueue.global(qos: .userInitiated)
            queue.async(group: group) { self.readLines(from: out, keepLine: keepLine) }
            queue.async(group: group) { self.readErrors(from: err) }
            group.notify(queue: queue) {
                finished(self.lock.withLock {
                    Result(exitCode: self.process.terminationStatus, lines: self.lines,
                           errorOutput: String(decoding: self.errorOutput, as: UTF8.self))
                })
            }
        }

        /// Asks restic to stop, which ends its rclone too, and kills it if it
        /// hasn't after five seconds.
        func cancel() {
            let started = lock.withLock {
                isCancelled = true
                if isStarted, process.isRunning { process.terminate() }
                return isStarted
            }
            guard started else { return }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                self.lock.withLock {
                    if self.process.isRunning { kill(self.process.processIdentifier, SIGKILL) }
                }
            }
        }

        private func readLines(from handle: FileHandle, keepLine: (String) -> Bool) {
            var pending = Data()
            var kept: [String] = []
            func take(_ line: Data) {
                guard !line.isEmpty else { return }
                let text = String(decoding: line, as: UTF8.self)
                if keepLine(text) { kept.append(text) }
            }
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                var rest = chunk[...]
                while let newline = rest.firstIndex(of: UInt8(ascii: "\n")) {
                    pending.append(rest[..<newline])
                    take(pending)
                    pending = Data()
                    rest = rest[rest.index(after: newline)...]
                }
                pending.append(rest)
            }
            take(pending)
            lock.withLock { lines = kept }
        }

        private func readErrors(from handle: FileHandle) {
            var tail = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                tail.append(chunk)
                if tail.count > ResticProcess.errorOutputLimit {
                    tail = Data(tail.suffix(ResticProcess.errorOutputLimit))
                }
            }
            lock.withLock { errorOutput = tail }
        }
    }
}
