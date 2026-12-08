import FileProvider
import Foundation

/// Memoizes resolved backend types by parent/container key within one
/// enumeration or search pass so each distinct container is resolved once.
struct ParentBackendCache<Key: Hashable> {
    private var cache: [Key: String?] = [:]

    mutating func resolve(_ key: Key, using lookup: (Key) -> String?) -> String? {
        if let cached = cache[key] {
            return cached
        }
        let value = lookup(key)
        cache.updateValue(value, forKey: key)
        return value
    }
}

/// Lock-protected session state and cold-start gate for `WorkingSetEnumerator`.
/// Lives in `Shared/` so the gate, per-parent backend memoization, and task
/// cancellation on `invalidate()` are directly unit-tested in `NimbusTests`.
final class WorkingSetSession: @unchecked Sendable {
    private struct State {
        var listing: [WorkingSetListing.Entry]?
        var activeTask: Task<Void, Never>?
        var isInvalidated = false
    }

    private let lock = NSLock()
    private var state = State()
    private let isReady: @Sendable () -> Bool
    private let resolveBackend: @Sendable (NSFileProviderItemIdentifier) -> String?

    init(
        isReady: @escaping @Sendable () -> Bool,
        backendType: @escaping @Sendable (NSFileProviderItemIdentifier) -> String?
    ) {
        self.isReady = isReady
        self.resolveBackend = backendType
    }

    private var isInvalidated: Bool {
        lock.withLock { state.isInvalidated }
    }

    /// Cancels any active task, marks the session invalidated so later tasks
    /// are cancelled immediately, and drops the cached working-set listing.
    func invalidate() {
        let taskToCancel: Task<Void, Never>? = lock.withLock {
            state.isInvalidated = true
            let task = state.activeTask
            state.activeTask = nil
            state.listing = nil
            return task
        }
        taskToCancel?.cancel()
    }

    /// Replaces the tracked active task, cancelling any prior one.
    /// If the session is already invalidated, cancels `task` immediately
    /// without storing it.
    func setActiveTask(_ task: Task<Void, Never>) {
        let taskToCancel: Task<Void, Never>? = lock.withLock {
            if state.isInvalidated {
                return task
            }
            let old = state.activeTask
            state.activeTask = task
            return old
        }
        taskToCancel?.cancel()
    }

    /// Prepares one page of the working-set listing, resolving `backendType`
    /// once per distinct `entry.parent` on the page. Returns `nil` when
    /// capabilities are not ready (`CapabilitiesMarker.isReady`; the caller
    /// fails with `.serverUnreachable` without waking the app). Snapshot reads
    /// and backend resolution run outside `lock` so `invalidate()` never
    /// blocks on disk I/O.
    func prepareListingPage(
        offset: Int,
        pageSize: Int,
        collect: () -> [WorkingSetListing.Entry]
    ) -> (slice: [(entry: WorkingSetListing.Entry, backendType: String?)], allEntries: [WorkingSetListing.Entry], end: Int)? {
        guard isReady() else { return nil }

        let cachedListing = offset == 0 ? nil : lock.withLock { state.listing }
        let entries: [WorkingSetListing.Entry]
        if let cachedListing {
            entries = cachedListing
        } else {
            entries = collect()
            lock.withLock {
                if !state.isInvalidated {
                    state.listing = entries
                }
            }
        }

        let start = min(offset, entries.count)
        let end = min(start + pageSize, entries.count)
        var backends = ParentBackendCache<String>()
        let slice = entries[start..<end].map { entry in
            let backendType = backends.resolve(entry.parent) { resolveBackend(NSFileProviderItemIdentifier($0)) }
            return (entry: entry, backendType: backendType)
        }
        return (slice: slice, allEntries: entries, end: end)
    }

    /// Drops the cached listing after the final page has been delivered.
    func finishListing() {
        lock.withLock {
            state.listing = nil
        }
    }

    /// Resolves `backendType` for a container using a caller-owned per-pass
    /// cache (used in `enumerateChanges` for newly listed containers and root
    /// transitions).
    func backendType(
        for container: NSFileProviderItemIdentifier,
        cache: inout ParentBackendCache<NSFileProviderItemIdentifier>
    ) -> String? {
        cache.resolve(container, using: resolveBackend)
    }

    /// Runs tracked asynchronous enumeration work (`enumerateItems` or
    /// `enumerateChanges`). Guarantees `onCancelled` runs when the task is
    /// cancelled, the session was invalidated, or the session deallocated
    /// before `work` begins; once `work` starts, `work` owns finishing its
    /// observer exactly once.
    @discardableResult
    func runTask(
        onCancelled: @escaping @Sendable () -> Void,
        work: @escaping @Sendable () async -> Void
    ) -> Task<Void, Never> {
        let task = Task { [weak self] in
            guard let self, !Task.isCancelled, !self.isInvalidated else {
                onCancelled()
                return
            }
            await work()
        }
        setActiveTask(task)
        return task
    }

    /// Runs `enumerateChanges` work inside a tracked task (cancelled by
    /// `invalidate()`), checking `isReady()` first before any anchor, pin,
    /// scan, or `takeNewlyListed` work. Exactly one of `onCancelled`,
    /// `onNotReady`, or `onReady` executes.
    @discardableResult
    func runChangesTask(
        onCancelled: @escaping @Sendable () -> Void,
        onNotReady: @escaping @Sendable () -> Void,
        onReady: @escaping @Sendable () async -> Void
    ) -> Task<Void, Never> {
        let isReady = self.isReady
        return runTask(onCancelled: onCancelled) {
            let ready = isReady()
            guard !Task.isCancelled else {
                onCancelled()
                return
            }
            guard ready else {
                onNotReady()
                return
            }
            await onReady()
        }
    }
}
