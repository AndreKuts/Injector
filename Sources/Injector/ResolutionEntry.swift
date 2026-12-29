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
    // InjectorUI supplies its snapshot and error. Core does not import the wrapper module.
    private typealias RegistryFrame = (source: AnyObject, missingContext: any Error)
    private var registry: RegistryFrame?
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
        guard withUnsafeCurrentTask(body: { $0 == frameTask }) else { return nil }
        guard let resolver else {
            if let registry, bindingFailure == nil { bindingFailure = registry.missingContext }
            return nil
        }
        return captureBinding { try resolver.resolve(key) }
    }

    // A checked owner must not leave construction with a dependency that could
    // silently come from a later registry when its property is first accessed.
    package func bindRegistry<Value: Sendable>(
        _ resolve: (AnyObject) throws -> Value
    ) -> Result<Value, any Error>? {
        guard let source = registrySource else { return nil }
        return captureBinding { try resolve(source) }
    }

    private func captureBinding<Value>(_ resolve: () throws -> Value) -> Result<Value, any Error> {
        if let bindingFailure { return .failure(bindingFailure) }
        do {
            return .success(try resolve())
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

    // Bind nested synchronous keyless reads to the active snapshot, even during a swap.
    package var registrySource: AnyObject? {
        guard let registry, withUnsafeCurrentTask(body: { $0 == frameTask }) else { return nil }
        return registry.source
    }

    // A keyed property cannot throw from its initializer. Reject its owner before
    // a checked registry factory can return or cache it.
    package func checkedRegistryFactory<Output>(
        source: AnyObject,
        missingContext: any Error,
        _ make: () throws -> Output
    ) throws -> Output {
        try withFrame(nil, registry: (source, missingContext)) {
            let output = try make()
            if let bindingFailure { throw bindingFailure }
            return output
        }
    }

    // A registry factory must never inherit the account of its first caller.
    package func withoutResolver<Output>(_ make: () throws -> Output) rethrows -> Output {
        try withFrame(nil, make)
    }

    private func withFrame<Output>(
        _ next: Resolver?,
        registry nextRegistry: RegistryFrame? = nil,
        _ make: () throws -> Output
    ) rethrows -> Output {
        // Nested lookups often reuse the same resolver. Isolate only their failure state
        // when both the task and the binding context already match.
        if next === resolver, nextRegistry == nil, registry == nil, bindingFailure == nil,
            withUnsafeCurrentTask(body: { $0 == frameTask })
        {
            defer { bindingFailure = nil }
            return try make()
        }
        // Keep the task identity strictly inside its synchronous borrowing interval.
        return try withUnsafeCurrentTask { task in
            let previous = resolver
            let previousTask = frameTask
            let previousFailure = bindingFailure
            let previousRegistry = registry
            // An explicit graph may supply keys inside a checked factory. Its
            // keyless lookups still use that factory's snapshot in the same task.
            registry = next != nil && task == previousTask ? previousRegistry : nextRegistry
            resolver = next
            frameTask = task
            bindingFailure = nil
            defer {
                resolver = previous
                frameTask = previousTask
                bindingFailure = previousFailure
                registry = previousRegistry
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
