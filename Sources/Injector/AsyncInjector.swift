// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

/// An asynchronous interface for mutable containers with synchronous factories.
///
/// Existing conformers can return any type. Keep values that lack `Sendable` conformance
/// within their isolation domain.
public protocol AsyncInjector: AnyObject {
    /// Registers a factory, an eager singleton or both for the declared result type.
    ///
    /// The singleton factory runs before this call returns. A `nil` singleton violates the precondition.
    func inject<T>(
        for injectType: InjectingType,
        typeBuilder builder: @escaping @Sendable (any AsyncInjector) -> T
    ) async

    /// Removes the selected registrations for all optional depths of the base type.
    func eject<T>(type: T.Type, from injectType: InjectingType) async

    /// Resolves a value or returns `nil` for an absent optional dependency.
    ///
    /// - Precondition: A required dependency must have a compatible registration.
    func extract<T>(from injectType: InjectingType) async -> T

    /// Returns a registered value, including an explicit `nil` for an optional result.
    ///
    /// - Throws: ``InjectorError`` if no compatible registration exists.
    func extractThrows<T>(from injectType: InjectingType) async throws -> T

    /// Returns `nil` when lookup fails.
    func extractOptional<T>(from injectType: InjectingType) async -> T?
}

extension AsyncInjector {
    /// Returns the singleton when available and otherwise invokes the factory.
    public func extract<T>() async -> T {
        await extract(from: .both)
    }
}

/// An actor that serializes access to mutable registrations.
///
/// Factory execution is synchronous on the actor. Use ``AsyncProvider`` for asynchronous work.
public actor AsyncDependencyInjector {
    private typealias Factory = (any AsyncInjector) -> FactoryValue
    private var table = RegistrationTable<Factory>()

    /// Creates an empty container.
    public init() {}

    /// Registers a factory, an eager singleton or both for the declared result type.
    ///
    /// The singleton factory runs before this call returns. A `nil` singleton violates the precondition.
    public func inject<T>(
        for injectType: InjectingType,
        typeBuilder builder: @escaping (any AsyncInjector) -> T
    ) async {
        let key = ObjectIdentifier(baseType(T.self))
        let instance = injectType == .factory ? nil : singleton(builder(self))
        table.update(key, injectType, instance: instance, factory: { FactoryValue(builder($0)) })
    }

    /// Removes the selected registrations for all optional depths of the base type.
    public func eject<T>(type: T.Type, from injectType: InjectingType) async {
        table.update(ObjectIdentifier(baseType(type)), injectType)
    }

    /// Returns `nil` when lookup fails.
    public func extractOptional<T>(from injectType: InjectingType) async -> T? {
        lookup(injectType)
    }

    /// Returns a registered value, including an explicit `nil` for an optional result.
    ///
    /// - Throws: ``InjectorError`` if no compatible registration exists.
    public func extractThrows<T>(from injectType: InjectingType) async throws -> T {
        try required(lookup(injectType), from: injectType)
    }

    /// Resolves a value or returns `nil` for an absent optional dependency.
    ///
    /// - Precondition: A required dependency must have a compatible registration.
    public func extract<T>(from injectType: InjectingType) async -> T {
        guard let value: T = lookup(injectType) else {
            if let missing = missingOptional(T.self) { return missing }
            preconditionFailure("AsyncInjector: unable to resolve \(T.self) from \(injectType)")
        }
        return value
    }

    private func lookup<T>(_ strategy: InjectingType) -> T? {
        let key = ObjectIdentifier(baseType(T.self))
        switch table.source(for: key, from: strategy) {
        case .instance(let value): return converted(value)
        case .factory(let factory): return factory(self).result()
        case nil: return nil
        }
    }
}

// Adding `T: Sendable` would break existing conformers. Limit the compatibility exception to this actor.
#if swift(>=6.0)
    extension AsyncDependencyInjector: @preconcurrency AsyncInjector {}
#else
    extension AsyncDependencyInjector: AsyncInjector {}
#endif
