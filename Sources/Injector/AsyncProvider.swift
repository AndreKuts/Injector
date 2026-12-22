// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

/// An asynchronous operation that produces a `Sendable` value.
///
/// Pass the provider directly or register it in a graph. Resolve its inputs before creating it.
public struct AsyncProvider<Value: Sendable>: Sendable {
    private let load: @Sendable () async throws -> Value

    /// Runs the operation in the caller's task on every invocation.
    public init(_ factory: @escaping @Sendable () async throws -> Value) {
        load = factory
    }

    /// Shares an attempt across callers and caches its first success.
    ///
    /// Cancelling a caller ends its wait. Shared work continues even if all callers cancel.
    /// Success releases the factory. Failure allows a later call to retry. A shared factory
    /// must never await its own provider.
    public static func shared(_ factory: @escaping @Sendable () async throws -> Value) -> Self {
        let storage = SharedResource(factory)
        return Self { try await storage.value() }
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

private actor SharedResource<Value: Sendable> {
    private typealias Factory = @Sendable () async throws -> Value

    private enum State {
        case idle(Factory)
        case loading
        case ready(Value)
    }

    private var state: State
    private var nextID: UInt64 = 0
    private var waiters: [UInt64: CheckedContinuation<Value, Error>] = [:]

    init(_ factory: @escaping @Sendable () async throws -> Value) {
        state = .idle(factory)
    }

    func value() async throws -> Value {
        if case .ready(let value) = state { return value }
        nextID += 1
        let id = nextID
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                enqueue(continuation, id: id)
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    // Check cancellation and attach to the current attempt in one synchronous actor turn.
    private func enqueue(_ continuation: CheckedContinuation<Value, Error>, id: UInt64) {
        if Task.isCancelled {
            continuation.resume(throwing: CancellationError())
            return
        }
        if case .ready(let value) = state {
            continuation.resume(returning: value)
            return
        }
        waiters[id] = continuation
        if case .idle(let factory) = state {
            state = .loading
            Task { await run(factory) }
        }
    }

    private func cancel(_ id: UInt64) {
        waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }

    private func run(_ factory: @escaping Factory) async {
        let result: Result<Value, Error>
        do {
            let value = try await factory()
            state = .ready(value)
            result = .success(value)
        } catch {
            state = .idle(factory)
            result = .failure(error)
        }
        // Cancellation and completion both remove waiters on this actor. Only the
        // first can resume a continuation. A successful state holds no factory.
        let pending = waiters.values
        waiters.removeAll()
        for waiter in pending { waiter.resume(with: result) }
    }
}
