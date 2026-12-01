import Foundation

/// One add per cloud at a time. While it runs the drive is on record and
/// macOS lists no domain yet, which is what a waiting cloud looks like.
@MainActor
final class RunningAdds {
    private var tasks: [String: Task<Bool, Error>] = [:]

    /// Runs `add`, or waits for the one running and answers false: that
    /// one's caller has the result.
    func run(_ cloud: String, add: @escaping @MainActor () async throws -> Bool) async throws -> Bool {
        if let running = tasks[cloud] {
            _ = try await running.value
            return false
        }
        let task = Task { try await add() }
        tasks[cloud] = task
        defer { tasks[cloud] = nil }
        return try await task.value
    }

    func wait(for cloud: String) async {
        _ = await tasks[cloud]?.result
    }
}
