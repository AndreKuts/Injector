// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

import Foundation

/// A mutable container for eager singletons and synchronous factories.
///
/// Use ``ContainerBuilder`` for independent graphs and throwing factories.
public protocol Injector {
    /// Registers a factory, an eager singleton or both for the declared result type.
    ///
    /// The singleton factory runs before this call returns. A `nil` singleton violates the precondition.
    func inject<T>(for injectType: InjectingType, typeBuilder builder: @escaping (any Injector) -> T)

    /// Removes the selected registrations for all optional depths of the base type.
    func eject<T>(type: T.Type, from injectType: InjectingType)

    /// Resolves a value or returns `nil` for an absent optional dependency.
    ///
    /// - Precondition: A required dependency must have a compatible registration.
    func extract<T>(from injectType: InjectingType) -> T

    /// Returns a registered value, including an explicit `nil` for an optional result.
    ///
    /// - Throws: ``InjectorError`` for a missing value or ``ResolutionError`` for a recursive factory lookup.
    func extractThrows<T>(from injectType: InjectingType) throws -> T

    /// Returns `nil` when lookup fails.
    func extractOptional<T>(from injectType: InjectingType) -> T?
}

extension Injector {
    /// Returns the singleton when available and otherwise invokes the factory.
    public func extract<T>() -> T {
        extract(from: .both)
    }
}

/// A container that synchronizes registration, removal and lookup.
///
/// A lookup snapshots the registration under a lock. A factory already in progress can finish
/// after replacement or removal. Callers must isolate mutable captures and returned services.
open class DependencyInjector: Injector {
    private typealias Table = RegistrationTable<FactoryRegistration>
    private let lock = NSLock()
    private var table = Table()

    /// Creates an empty container.
    public init() {}

    /// Registers a factory, an eager singleton or both for the declared result type.
    ///
    /// The singleton factory runs before this call returns. A `nil` singleton violates the precondition.
    public func inject<T>(for injectType: InjectingType, typeBuilder builder: @escaping (any Injector) -> T) {
        let key = ObjectIdentifier(baseType(T.self))
        let instance = injectType == .factory ? nil : singleton(builder(self))
        let factory: FactoryRegistration?
        if injectType == .singleton {
            factory = nil
        } else {
            factory = FactoryRegistration(type: T.self) { FactoryValue(builder($0)) }
        }
        let previous = lock.withInjectorLock {
            table.update(key, injectType, instance: instance, factory: factory)
        }
        withExtendedLifetime(previous) {}
    }

    /// Removes the selected registrations for all optional depths of the base type.
    public func eject<T>(type: T.Type, from injectType: InjectingType) {
        let key = ObjectIdentifier(baseType(type))
        let previous = lock.withInjectorLock { table.update(key, injectType) }
        withExtendedLifetime(previous) {}
    }

    /// Returns `nil` when lookup fails.
    public func extractOptional<T>(from injectType: InjectingType) -> T? {
        try? extractThrows(from: injectType)
    }

    /// Returns a registered value, including an explicit `nil` for an optional result.
    ///
    /// - Throws: ``InjectorError`` for a missing value or ``ResolutionError`` for a recursive factory lookup.
    public func extractThrows<T>(from injectType: InjectingType) throws -> T {
        let key = ObjectIdentifier(baseType(T.self))
        let source = lock.withInjectorLock { table.source(for: key, from: injectType) }
        let result: T?
        switch source {
        case .instance(let value):
            result = converted(value)
        case .factory(let factory):
            result = try FactoryPath.invoke(factory, in: self).result()
        case nil:
            result = nil
        }
        return try required(result, from: injectType)
    }

    /// Resolves a value or returns `nil` for an absent optional dependency.
    ///
    /// - Precondition: A required dependency must have a compatible registration.
    public func extract<T>(from injectType: InjectingType) -> T {
        do {
            return try extractThrows(from: injectType)
        } catch {
            if let missing = missingOptional(T.self) { return missing }
            preconditionFailure("Injector: \(error)")
        }
    }
}

// Each registration has its own identity, even when a factory replaces itself.
private final class FactoryRegistration {
    let key: ServiceKey
    let make: (any Injector) -> FactoryValue

    init(type: Any.Type, make: @escaping (any Injector) -> FactoryValue) {
        key = ServiceKey(type, nil)
        self.make = make
    }
}

// Nested synchronous factories stay on the calling thread, even across containers.
// A thread-local path keeps concurrent lookups independent.
private final class FactoryPath {
    private static let storageKey = "Injector.DependencyInjector.FactoryPath"
    private var frames: [FactoryRegistration] = []

    static func invoke(_ factory: FactoryRegistration, in container: DependencyInjector) throws
        -> FactoryValue
    {
        let storage = Thread.current.threadDictionary
        let path: FactoryPath
        if let current = storage[storageKey] as? FactoryPath {
            path = current
        } else {
            path = FactoryPath()
            storage[storageKey] = path
        }
        guard !path.frames.contains(where: { $0 === factory }) else {
            throw ResolutionError(
                .circularDependency,
                path: path.frames.map(\.key) + [factory.key],
                registration: nil
            )
        }
        path.frames.append(factory)
        defer {
            path.frames.removeLast()
            if path.frames.isEmpty { storage.removeObject(forKey: storageKey) }
        }
        return factory.make(container)
    }
}
