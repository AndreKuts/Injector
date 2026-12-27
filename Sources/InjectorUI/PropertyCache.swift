// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Foundation

// The condition protects both the cached value and the pending attempt's result.
// No user code runs under the condition. Only Sendable values can leave the cache.
final class PropertyCache<Value: Sendable>: @unchecked Sendable {
    private final class Attempt {
        let token = WaitToken()
        var result: Result<Value, any Error>?
    }

    private let condition = NSCondition()
    private var cached: Value?
    private var pending: Attempt?

    func value(_ make: () throws -> Value) throws -> Value {
        condition.lock()
        if let cached {
            condition.unlock()
            return cached
        }
        if let pending {
            defer { condition.unlock() }
            let caller = ObjectIdentifier(Thread.current)
            guard pending.token.beginWait(caller) else { throw InjectionError.circularDependency }
            defer { pending.token.endWait(caller) }
            while true {
                if let result = pending.result { return try result.get() }
                condition.wait()
            }
        }
        let attempt = Attempt()
        pending = attempt
        condition.unlock()

        let result = Result(catching: make)

        condition.lock()
        if case .success(let value) = result { cached = .some(value) }
        attempt.result = result
        pending = nil
        attempt.token.finish()
        condition.broadcast()
        condition.unlock()
        return try result.get()
    }
}

// A synchronous thread can wait for only one other attempt at a time. Wait edges span
// property types. Completed attempts stop contributing edges before waiters resume.
private final class WaitToken {
    private static let waits = LockedState<[ObjectIdentifier: WaitToken]>([:])
    private let owner = ObjectIdentifier(Thread.current)
    private var finished = false

    func beginWait(_ caller: ObjectIdentifier) -> Bool {
        Self.waits.update { waits in
            var next = self
            while !next.finished {
                if next.owner == caller { return false }
                guard let following = waits[next.owner] else { break }
                next = following
            }
            waits[caller] = self
            return true
        }
    }

    func endWait(_ caller: ObjectIdentifier) {
        Self.waits.update { waits in waits[caller] = nil }
    }

    func finish() {
        Self.waits.update { _ in finished = true }
    }
}

// Access is limited to short bookkeeping operations. Callers return displaced entries
// from update so user deinitializers execute only after the lock has been released.
final class LockedState<State>: @unchecked Sendable {
    private let lock = NSLock()
    private var state: State

    init(_ state: State) {
        self.state = state
    }

    func update<Output>(_ body: (inout State) -> Output) -> Output {
        lock.lock()
        defer { lock.unlock() }
        return body(&state)
    }
}
