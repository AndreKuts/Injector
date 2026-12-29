// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

/// An asynchronous operation that produces a `Sendable` value.
///
/// Pass the provider directly or register it in a graph. Resolve its inputs before creating it.
///
/// A `Task { ... }` started by a shared or session factory inherits its active attempt.
/// The cycle detector counts the task's provider waits even if the factory never awaits
/// the task. For independent prefetch, let a separate owner start a `Task.detached`, keep
/// its handle and cancel it at logout. Never wait for that detached work inside the
/// originating factory. Such a dependency is invisible to the cycle detector.
public struct AsyncProvider<Value: Sendable>: Sendable {
    /// Owns one session's shared resource. Give consumers its provider and keep this handle for logout.
    public struct Session: Sendable {
        /// Shares one attempt and caches the first success until invalidation.
        public let provider: AsyncProvider<Value>
        private let storage: SharedResource<Value>

        fileprivate init(priority: TaskPriority?, factory: @escaping @Sendable () async throws -> Value) {
            let storage = SharedResource(priority: priority, factory: factory)
            self.storage = storage
            provider = AsyncProvider { try await storage.value() }
        }

        /// Permanently closes the provider and all its copies. Repeated calls have no effect.
        ///
        /// Pending and future requests throw `CancellationError`. The first call requests
        /// cancellation outside the provider's isolation domain. Keep cancellation handlers
        /// short, as this call may wait for them. A non-cooperative factory may still run.
        /// Late results are discarded. Already delivered values remain with their recipients.
        public func invalidate() async {
            let cleanup = await storage.close()
            cleanup()
        }
    }

    private let load: @Sendable () async throws -> Value

    /// Runs the operation in the caller's task on every invocation.
    public init(_ factory: @escaping @Sendable () async throws -> Value) {
        load = factory
    }

    /// Shares an attempt across callers and caches its first success.
    ///
    /// Each attempt starts at `priority` or the initiating caller's priority, without client
    /// task-local values. Later callers do not change that choice. Capture inputs explicitly.
    /// Cancelling a caller ends its wait. Shared work continues even if all callers cancel.
    /// Success releases the factory. Failure allows a retry. A cycle between active provider
    /// waits throws `ResolutionError`. Detached subtasks and external waits are not tracked.
    public static func shared(
        priority: TaskPriority? = nil,
        _ factory: @escaping @Sendable () async throws -> Value
    ) -> Self {
        let storage = SharedResource(priority: priority, factory: factory)
        return Self { try await storage.value() }
    }

    /// Creates a separate shared provider for an explicit session context.
    ///
    /// Pass immutable inputs. Each attempt starts at `priority` or the initiating caller's
    /// priority, without inheriting client task-local values. Individual callers can cancel
    /// their waits. Failures allow a retry. The owner must call `invalidate()` at logout.
    /// Dropping this handle does not invalidate a retained provider.
    public static func session<Context: Sendable>(
        context: Context,
        priority: TaskPriority? = nil,
        _ factory: @escaping @Sendable (Context) async throws -> Value
    ) -> Session {
        Session(priority: priority) { try await factory(context) }
    }

    /// Returns the result after checking cancellation before starting and after success.
    ///
    /// - Throws: `CancellationError` on cancellation or the error thrown by the factory.
    public func callAsFunction() async throws -> Value {
        try Task.checkCancellation()
        let value = try await load()
        try Task.checkCancellation()
        return value
    }
}

// Linking a wait and attaching its continuation must be atomic across all provider types.
// Only bookkeeping runs here. Factory execution and cancellation run outside this actor.
@globalActor
private actor ProviderCoordinator {
    static let shared = ProviderCoordinator()
}

@ProviderCoordinator
private final class Attempt {
    nonisolated static let current = TaskLocal<Attempt?>(wrappedValue: nil)

    private var isActive = true
    private var edges: [ObjectIdentifier: (target: Attempt, count: Int)] = [:]

    // Child tasks inherit only their originating attempt. A cancelled waiter removes its
    // own edge, even if the attempt it started is still running for other callers.
    func wait(for target: Attempt) throws {
        guard isActive else { return }
        let key = ObjectIdentifier(target)
        if let cycle = target.path(to: self) {
            throw ResolutionError.cycle(attempts: cycle + [key])
        }
        edges[key, default: (target, 0)].count += 1
    }

    func stopWaiting(for target: Attempt) {
        let key = ObjectIdentifier(target)
        guard let edge = edges[key] else { return }
        if edge.count == 1 {
            edges[key] = nil
        } else {
            edges[key] = (target, edge.count - 1)
        }
    }

    func finish() {
        isActive = false
        edges.removeAll()
    }

    // Walk the active graph iteratively. The predecessor map visits shared subgraphs once.
    private func path(to destination: Attempt) -> [ObjectIdentifier]? {
        let root = ObjectIdentifier(self)
        if self === destination { return [root] }
        guard !edges.isEmpty else { return nil }
        var pending = [self]
        var previous = [ObjectIdentifier: ObjectIdentifier]()
        while let node = pending.popLast() {
            for (key, edge) in node.edges where previous[key] == nil {
                previous[key] = ObjectIdentifier(node)
                if edge.target === destination {
                    var path = [key]
                    var cursor = key
                    while let parent = previous[cursor] {
                        path.append(parent)
                        cursor = parent
                    }
                    return path.reversed()
                }
                pending.append(edge.target)
            }
        }
        return nil
    }
}

@ProviderCoordinator
private final class SharedResource<Value: Sendable> {
    private typealias Factory = @Sendable () async throws -> Value
    private typealias Continuation = CheckedContinuation<Result<Value, Error>, Never>
    private typealias Waiter = (source: Attempt?, continuation: Continuation)

    private enum State: Sendable {
        case idle(Factory)
        case loading(Attempt, Task<Void, Never>)
        case ready(Value)
        case invalidated
    }

    private let priority: TaskPriority?
    private var state: State
    private var nextID: UInt64 = 0
    private var waiters: [UInt64: Waiter] = [:]

    nonisolated init(priority: TaskPriority?, factory: @escaping @Sendable () async throws -> Value) {
        self.priority = priority
        state = .idle(factory)
    }

    // Transfer the old state to the caller. Neither task cancellation handlers nor the
    // final release of an idle factory or cached value should occupy the coordinator.
    func close() -> @Sendable () -> Void {
        let previous = state
        state = .invalidated
        if case .loading(let attempt, _) = previous {
            resumeWaiters(on: attempt, with: .failure(CancellationError()))
        }
        return {
            if case .loading(_, let task) = previous { task.cancel() }
        }
    }

    // A waiter can hold the last reference to a result after cancellation or logout.
    // Discard it here so client deinitializers cannot block the shared coordinator.
    nonisolated func value() async throws -> Value {
        let delivery = await receive()
        if delivery.invalidated { throw CancellationError() }
        try Task.checkCancellation()
        return try delivery.result.get()
    }

    private func receive() async -> (result: Result<Value, Error>, invalidated: Bool) {
        if case .ready(let value) = state { return (.success(value), false) }
        nextID += 1
        let id = nextID
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                enqueue(continuation, id: id)
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
        // Logout can win the actor turn between resuming a waiter and its return.
        if case .invalidated = state { return (result, true) }
        return (result, false)
    }

    private func enqueue(_ continuation: Continuation, id: UInt64) {
        if Task.isCancelled {
            continuation.resume(returning: .failure(CancellationError()))
            return
        }
        let attempt: Attempt
        switch state {
        case .invalidated:
            continuation.resume(returning: .failure(CancellationError()))
            return
        case .ready(let value):
            continuation.resume(returning: .success(value))
            return
        case .loading(let active, _):
            attempt = active
        case .idle(let factory):
            attempt = Attempt()
            let task = Task.detached(priority: priority ?? Task.currentPriority) { [weak self] in
                let result: Result<Value, Error>
                do {
                    try Task.checkCancellation()
                    result = .success(try await Attempt.current.withValue(attempt) { try await factory() })
                } catch {
                    result = .failure(error)
                }
                await self?.finish(result, retry: factory)
            }
            state = .loading(attempt, task)
        }
        let source = Attempt.current.wrappedValue
        do {
            try source?.wait(for: attempt)
            waiters[id] = (source, continuation)
        } catch {
            continuation.resume(returning: .failure(error))
        }
    }

    private func cancel(_ id: UInt64) {
        guard case .loading(let attempt, _) = state, let waiter = waiters.removeValue(forKey: id) else {
            return
        }
        waiter.source?.stopWaiting(for: attempt)
        waiter.continuation.resume(returning: .failure(CancellationError()))
    }

    private func finish(_ result: Result<Value, Error>, retry factory: @escaping Factory) {
        guard case .loading(let attempt, _) = state else { return }
        switch result {
        case .success(let value): state = .ready(value)
        case .failure: state = .idle(factory)
        }
        resumeWaiters(on: attempt, with: result)
    }

    private func resumeWaiters(on attempt: Attempt, with result: Result<Value, Error>) {
        attempt.finish()
        let pending = waiters.values
        waiters.removeAll()
        for waiter in pending {
            waiter.source?.stopWaiting(for: attempt)
            waiter.continuation.resume(returning: result)
        }
    }
}
