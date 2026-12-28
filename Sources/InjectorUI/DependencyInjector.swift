// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector

/// Creation and selection policy for the app registry.
public enum InjectingType: Sendable {
    /// Build once at registration.
    case singleton
    /// Build on each direct lookup. Each property caches its first success.
    case factory
    /// Register both forms, preferring the singleton on lookup.
    case both
}

/// A synchronized set of type-based registrations for app-wide Sendable services.
///
/// Lookups snapshot a registration before invoking any factory. Different requests
/// may execute the same factory concurrently. Keep account data on typed graph keys.
public final class DependencyInjector: Sendable {
    fileprivate final class Factory {
        let make: @Sendable (DependencyInjector) throws -> FactoryValue

        init(_ make: @escaping @Sendable (DependencyInjector) throws -> FactoryValue) {
            self.make = make
        }
    }

    fileprivate struct Entry {
        // Only instances from Sendable-constrained registration overloads enter this slot.
        var singleton: Any?
        var factory: Factory?
    }

    private let entries = LockedState<[ObjectIdentifier: Entry]>([:])

    /// Creates an independent set of dependencies.
    public init() {}

    /// Installs or replaces just the selected registrations for the declared result type.
    ///
    /// Use the closure argument for nested lookups to avoid retaining the injector.
    /// An eager singleton must be non-nil. A thrown error leaves existing registrations intact.
    public func inject<Value: Sendable>(
        for strategy: InjectingType = .singleton,
        typeBuilder make: @escaping @Sendable (DependencyInjector) throws -> Value
    ) rethrows {
        var instance: Any?
        if strategy != .factory {
            // An app-wide service must never inherit the caller's session during assembly.
            let value = try FactoryStack.current.withoutResolver { try make(self) }
            instance = singleton(value)
        }
        let key = ObjectIdentifier(baseType(Value.self))
        let factory = strategy == .singleton ? nil : Factory { FactoryValue(try make($0)) }
        let previous = update(key, strategy, instance: instance, factory: factory)
        withExtendedLifetime(previous) {}
    }

    /// Removes the selected registrations. Already resolved properties retain their values.
    public func eject<Value: Sendable>(type: Value.Type, from strategy: InjectingType = .both) {
        let previous = update(ObjectIdentifier(baseType(type)), strategy)
        withExtendedLifetime(previous) {}
    }

    /// Looks up the inferred type. Propagates factory failures, cycles and missing registrations.
    public func extractThrows<Value: Sendable>(from strategy: InjectingType = .both) throws -> Value {
        let key = ObjectIdentifier(baseType(Value.self))
        let entry = entries.update { $0[key] }
        if strategy != .factory, let instance = entry?.singleton {
            guard let value: Value = converted(instance) else { throw InjectionError.invalidValue }
            return value
        }
        guard strategy != .singleton, let factory = entry?.factory else {
            throw InjectionError.missingDependency
        }

        let thread = FactoryStack.current
        let id = ObjectIdentifier(factory)
        guard thread.depth < Resolver.maximumFactoryDepth else {
            throw InjectionError.depthLimitExceeded
        }
        guard thread.enterRegistry(id) else { throw InjectionError.circularDependency }
        defer {
            thread.leaveRegistry(id)
            withExtendedLifetime(factory) {}
        }
        let output = try thread.withoutResolver { try factory.make(self) }
        guard let value: Value = output.result() else { throw InjectionError.invalidValue }
        return value
    }

    /// Returns nil on any lookup failure. Use `extractThrows` to distinguish the cause.
    public func extractOptional<Value: Sendable>(from strategy: InjectingType = .both) -> Value? {
        try? extractThrows(from: strategy)
    }

    /// Resolves a required value or returns nil for an unavailable optional.
    /// - Precondition: Required values must be registered and their factories must succeed.
    public func extract<Value: Sendable>(from strategy: InjectingType = .both) -> Value {
        requiredValue { try extractThrows(from: strategy) }
    }

    fileprivate func update(
        _ key: ObjectIdentifier,
        _ strategy: InjectingType,
        instance: Any? = nil,
        factory: Factory? = nil
    ) -> Entry? {
        entries.update { entries in
            var entry = entries[key] ?? Entry()
            if strategy != .factory { entry.singleton = instance }
            if strategy != .singleton { entry.factory = factory }
            if entry.singleton == nil && entry.factory == nil {
                return entries.removeValue(forKey: key)
            }
            return entries.updateValue(entry, forKey: key)
        }
    }
}

/// The synchronized registry for keyless properties in one loaded copy of `InjectorUI`.
///
/// Link the same copy of both modules into all consumers that share an assembly context.
public enum InjectorRegistry {
    private static let current = LockedState<DependencyInjector?>(nil)

    /// Registers an existing instance under the inferred type for direct `@Injected` reads.
    /// Swift may open an existential to its concrete type. Use `inject(_:as:)` for protocols.
    public static func inject<Value: Sendable>(_ instance: Value) {
        inject(instance, as: Value.self)
    }

    /// Registers under an explicit service type, for example `inject(client, as: (any API).self)`.
    public static func inject<Value: Sendable>(_ instance: Value, as _: Value.Type) {
        let key = ObjectIdentifier(baseType(Value.self))
        let value = singleton(instance)
        let previous = current.update { current in
            let injector = current ?? DependencyInjector()
            current = injector
            return injector.update(key, .singleton, instance: value)
        }
        withExtendedLifetime(previous) {}
    }

    /// Replaces the active registry. Existing properties keep their first successful result.
    public static func register(_ injector: DependencyInjector) {
        replace(with: injector)
    }

    /// Returns the active injector, if installed.
    public static func resolve() -> DependencyInjector? { current.update { $0 } }

    /// Drops the registry's reference. Previously issued services can remain alive.
    public static func reset() {
        replace(with: nil)
    }

    private static func replace(with next: DependencyInjector?) {
        let previous = current.update { value in
            let previous = value
            value = next
            return previous
        }
        withExtendedLifetime(previous) {}
    }
}

private func singleton<Value: Sendable>(_ value: Value) -> Any {
    guard let instance = baseValue(value) else { preconditionFailure("A singleton must have a value") }
    return instance
}

// Never print the original error, which can include private application data.
func requiredValue<Value>(_ resolve: () throws -> Value) -> Value {
    do {
        return try resolve()
    } catch {
        if let missing = missingOptional(Value.self) { return missing }
        let reason = (error as? InjectionError)?.rawValue ?? "factoryFailed"
        preconditionFailure("Required dependency failed (\(reason)). Use extractThrows for recovery.")
    }
}
