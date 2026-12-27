// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

import Foundation

// A stack is synchronous and can cross graph boundaries. A task-local value would be
// inherited by child tasks long after the parent factory returned.
package final class FactoryStack {
    // Identity avoids collisions with application keys and repeated Swift string bridging.
    private final class Slot: NSObject, NSCopying, Sendable {
        func copy(with zone: NSZone? = nil) -> Any { self }
    }

    private static let slot = Slot()
    package private(set) var depth = 0
    private var resolver: Resolver?
    private var frameTask: UnsafeCurrentTask?
    private var bindingFailure: (any Error)?
    private var registryFactories: Set<ObjectIdentifier> = []

    package static var current: FactoryStack {
        let dictionary = Thread.current.threadDictionary
        if let current = dictionary[slot] as? FactoryStack { return current }
        let stack = FactoryStack()
        dictionary[slot] = stack
        return stack
    }

    func enter() { depth += 1 }
    func leave() { depth -= 1 }

    // Switching between graph and registry lookups must not reset the thread's budget.
    package func enterRegistry(_ id: ObjectIdentifier) -> Bool {
        guard registryFactories.insert(id).inserted else { return false }
        enter()
        return true
    }

    package func leaveRegistry(_ id: ObjectIdentifier) {
        registryFactories.remove(id)
        leave()
    }

    // A property initializer cannot throw. Its frame reports the first failure before
    // the owner is returned or committed to a scoped or singleton cache.
    package func bind<Value: Sendable>(_ key: DependencyKey<Value>) -> Result<Value, any Error>? {
        // An immediate task can start on the same thread before the enclosing factory returns.
        guard let resolver, withUnsafeCurrentTask(body: { $0 == frameTask }) else { return nil }
        if let bindingFailure { return .failure(bindingFailure) }
        do {
            return .success(try resolver.resolve(key))
        } catch {
            bindingFailure = error
            return .failure(error)
        }
    }

    func assemble<Output>(_ resolver: Resolver, _ make: () throws -> Output) throws -> Output {
        try withFrame(resolver) {
            let output = try make()
            if let bindingFailure { throw bindingFailure }
            return output
        }
    }

    // A registry factory must never inherit the account of its first caller.
    package func withoutResolver<Output>(_ make: () throws -> Output) rethrows -> Output {
        try withFrame(nil, make)
    }

    private func withFrame<Output>(_ next: Resolver?, _ make: () throws -> Output) rethrows -> Output {
        // Nested lookups often reuse the same resolver. Isolate only their failure state
        // when both the task and the binding context already match.
        if next === resolver, bindingFailure == nil, withUnsafeCurrentTask(body: { $0 == frameTask }) {
            defer { bindingFailure = nil }
            return try make()
        }
        // Keep the task identity strictly inside its synchronous borrowing interval.
        return try withUnsafeCurrentTask { task in
            let previous = resolver
            let previousTask = frameTask
            let previousFailure = bindingFailure
            resolver = next
            frameTask = task
            bindingFailure = nil
            defer {
                resolver = previous
                frameTask = previousTask
                bindingFailure = previousFailure
            }
            return try make()
        }
    }
}

/// One independent registration per graph. Active lookups do not retain scopes.
final class ResolutionEntry {
    var registration: Registration
    private var firstScope: UInt64?
    private var newestScopeAtEntry: UInt64 = 0
    private var otherScopes: Set<UInt64> = []

    init(_ registration: Registration) {
        self.registration = registration
    }

    func enter(scope: UInt64, newestScope: UInt64) -> Bool {
        guard let firstScope else {
            firstScope = scope
            newestScopeAtEntry = newestScope
            return true
        }
        // An existing peer scope can resolve its own instance. A newly manufactured
        // scope cannot be used to recurse indefinitely into the same factory.
        return registration.lifetime == .scoped && scope != firstScope && scope <= newestScopeAtEntry
            && otherScopes.insert(scope).inserted
    }

    func leave(scope: UInt64) {
        if scope == firstScope {
            firstScope = nil
        } else {
            otherScopes.remove(scope)
        }
    }
}
