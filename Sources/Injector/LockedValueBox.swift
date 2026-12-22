// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

import Foundation

// Swift 5.9 on Linux lacks `NSLock.withLock`. Keep the critical section synchronous on every platform.
extension NSLock {
    func withInjectorLock<Result>(_ body: () -> Result) -> Result {
        lock()
        defer { unlock() }
        return body()
    }
}

/// A synchronized slot that retains its value until replacement.
///
/// The lock protects the slot. Callers must isolate the returned value and its mutable state
/// even though the box retains its original `Sendable` conformance.
public final class LockedValueBox<Value>: @unchecked Sendable {
    private var value: Value?
    private let lock = NSLock()

    /// Creates an empty box.
    public init() {}

    /// Replaces the value and releases the previous value outside the lock.
    public func register(_ newValue: Value) {
        replace(with: newValue)
    }

    /// Returns the current value without extending the lock to its use.
    public func resolve() -> Value? {
        lock.withInjectorLock { value }
    }

    func replace(with newValue: Value?) {
        let previous = lock.withInjectorLock {
            let previous = value
            value = newValue
            return previous
        }
        withExtendedLifetime(previous) {}
    }
}
