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
    final class Factory {
        let make: @Sendable (DependencyInjector) throws -> FactoryValue

        init(_ make: @escaping @Sendable (DependencyInjector) throws -> FactoryValue) {
            self.make = make
        }
    }

    struct Entry {
        // Only instances from Sendable-constrained registration overloads enter this slot.
        var singleton: Any?
        var factory: Factory?
    }

    typealias Entries = [ObjectIdentifier: Entry]
    private let entries: LockedState<Entries>

    /// Whether this injector is a read-only snapshot created by `RegistryBuilder`.
    public let isFrozen: Bool

    /// Creates an independent, mutable set of dependencies.
    public init() {
        entries = LockedState([:])
        isFrozen = false
    }

    init(frozen entries: Entries) {
        self.entries = LockedState(entries)
        isFrozen = true
    }

    /// Installs or replaces just the selected registrations for the declared result type.
    ///
    /// Use the closure argument for nested lookups to avoid retaining the injector.
    /// An eager singleton must be non-nil. A thrown error leaves existing registrations intact.
    /// - Precondition: This injector must be mutable. Configure a new builder to replace a snapshot.
    public func inject<Value: Sendable>(
        for strategy: InjectingType = .singleton,
        typeBuilder make: @escaping @Sendable (DependencyInjector) throws -> Value
    ) rethrows {
        precondition(!isFrozen, "A registry snapshot is immutable. Build a new registry.")
        try FactoryStack.current.withoutResolver {
            var instance: Any?
            if strategy != .factory {
                // An app-wide service must never inherit the caller's session during assembly.
                let value = try make(self)
                instance = singleton(value)
            }
            let key = ObjectIdentifier(baseType(Value.self))
            let factory = strategy == .singleton ? nil : Factory { FactoryValue(try make($0)) }
            let previous = update(key, strategy, instance: instance, factory: factory)
            withExtendedLifetime(previous) {}
        }
    }

    /// Removes the selected registrations. Already resolved properties retain their values.
    /// - Precondition: This injector must be mutable.
    public func eject<Value: Sendable>(type: Value.Type, from strategy: InjectingType = .both) {
        precondition(!isFrozen, "A registry snapshot is immutable. Build a new registry.")
        FactoryStack.current.withoutResolver {
            let previous = update(ObjectIdentifier(baseType(type)), strategy)
            withExtendedLifetime(previous) {}
        }
    }

    /// Looks up the inferred type. Propagates factory failures, cycles and missing registrations.
    public func extractThrows<Value: Sendable>(from strategy: InjectingType = .both) throws -> Value {
        try lookup(from: strategy, allowMissingOptional: false)
    }

    func lookup<Value: Sendable>(from strategy: InjectingType, allowMissingOptional: Bool) throws -> Value {
        // Snapshot acquisition and the last release of a self-removed factory belong
        // to the same isolated frame. No application code runs under the registry lock.
        let thread = FactoryStack.current
        return try thread.withoutResolver {
            let key = ObjectIdentifier(baseType(Value.self))
            let entry = entries.update { $0[key] }
            if strategy != .factory, let instance = entry?.singleton {
                guard let value: Value = converted(instance) else { throw InjectionError.invalidValue }
                return value
            }
            guard strategy != .singleton, let factory = entry?.factory else {
                // A registered factory's own failure must propagate even for an optional property.
                if allowMissingOptional, let missing = missingOptional(Value.self) { return missing }
                throw InjectionError.missingDependency
            }

            let id = ObjectIdentifier(factory)
            guard thread.depth < Resolver.maximumFactoryDepth else {
                throw InjectionError.depthLimitExceeded
            }
            guard thread.enterRegistry(id) else { throw InjectionError.circularDependency }
            defer {
                thread.leaveRegistry(id)
                withExtendedLifetime(factory) {}
            }
            let output: FactoryValue
            if isFrozen {
                output = try thread.checkedRegistryFactory(
                    source: self,
                    missingContext: InjectionError.missingContext
                ) { try factory.make(self) }
            } else {
                output = try factory.make(self)
            }
            guard let value: Value = output.result() else { throw InjectionError.invalidValue }
            return value
        }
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

    /// Builds an independent registry and publishes it atomically on success.
    /// A thrown error leaves the previously installed registry in place.
    public static func configure(_ configure: (inout RegistryBuilder) throws -> Void) rethrows {
        var builder = RegistryBuilder()
        try configure(&builder)
        register(builder.build())
    }

    /// Registers an existing instance under the inferred type for direct `@Injected` reads.
    /// - Precondition: The current registry must be mutable or empty.
    /// Swift may open an existential to its concrete type. Use `inject(_:as:)` for protocols.
    public static func inject<Value: Sendable>(_ instance: Value) {
        inject(instance, as: Value.self)
    }

    /// Registers under an explicit service type, for example `inject(client, as: (any API).self)`.
    /// - Precondition: The current registry must be mutable or empty.
    public static func inject<Value: Sendable>(_ instance: Value, as _: Value.Type) {
        FactoryStack.current.withoutResolver {
            let key = ObjectIdentifier(baseType(Value.self))
            let value = singleton(instance)
            let previous = current.update { current in
                let injector = current ?? DependencyInjector()
                precondition(!injector.isFrozen, "Use InjectorRegistry.configure to replace a snapshot.")
                current = injector
                return injector.update(key, .singleton, instance: value)
            }
            withExtendedLifetime(previous) {}
        }
    }

    /// Replaces the active registry. Existing properties keep their first successful result.
    public static func register(_ injector: DependencyInjector) {
        replace(with: injector)
    }

    /// Returns a checked factory's snapshot during synchronous construction.
    /// Outside construction this returns the installed registry, if any.
    public static func resolve() -> DependencyInjector? {
        if let snapshot = FactoryStack.current.registrySource as? DependencyInjector { return snapshot }
        return current.update { $0 }
    }

    /// Drops the registry's reference. Previously issued services can remain alive.
    public static func reset() {
        replace(with: nil)
    }

    private static func replace(with next: DependencyInjector?) {
        FactoryStack.current.withoutResolver {
            let previous = current.update { value in
                let previous = value
                value = next
                return previous
            }
            withExtendedLifetime(previous) {}
        }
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
