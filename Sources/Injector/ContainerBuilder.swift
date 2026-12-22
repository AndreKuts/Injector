// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

/// The reuse policy for values created by a registered factory.
public enum Lifetime: Sendable {
    /// Shares the first successful result across the graph.
    case singleton

    /// Caches the first successful result in the current scope.
    case scoped

    /// Invokes the factory on every lookup.
    case factory
}

/// A mutable set of registrations that produces independent graphs.
///
/// Configure the builder in one isolation domain. Call ``build()`` to create a ``Resolver``.
public final class ContainerBuilder {
    private var registrations: [ServiceKey: Registration] = [:]

    /// Creates a builder with no registrations.
    public init() {}

    /// Registers an existing value shared by every graph built from this registration.
    ///
    /// - Throws: ``ResolutionError`` for a duplicate key or incompatible metatype.
    public func register<T>(
        _ type: T.Type,
        name: String? = nil,
        instance: T,
        replacing: Bool = false,
        file: String = #fileID,
        line: UInt = #line
    ) throws {
        try register(
            type,
            name: name,
            lifetime: .singleton,
            replacing: replacing,
            file: file,
            line: line
        ) { _ in instance }
    }

    /// Registers a factory that runs on the first lookup or on every lookup, depending on its lifetime.
    ///
    /// A key combines the base type and optional name. Set `replacing` to replace a duplicate.
    /// The supplied metatype must match the declared result type exactly.
    ///
    /// - Throws: ``ResolutionError`` if the registration is invalid. The previous entry stays intact.
    public func register<T>(
        _ type: T.Type,
        name: String? = nil,
        lifetime: Lifetime = .factory,
        replacing: Bool = false,
        file: String = #fileID,
        line: UInt = #line,
        factory: @escaping (Resolver) throws -> T
    ) throws {
        let key = ServiceKey(type, name)
        let registration = Registration(lifetime: lifetime, file: file, line: line) { resolver in
            baseValue(try factory(resolver))
        }
        // A `Base.Type` variable can contain `Sub.self` even when the factory returns `Base`.
        guard ObjectIdentifier(type) == ObjectIdentifier(T.self) else {
            throw ResolutionError(
                .invalidMetatype,
                path: [key],
                registration: registration,
                expectedType: String(reflecting: T.self),
                actualType: String(reflecting: type)
            )
        }
        if !replacing, let existing = registrations[key] {
            throw ResolutionError(.duplicateRegistration, path: [key], registration: existing)
        }
        // A displaced instance or closure may reenter this builder during `deinit`.
        let previous = registrations.updateValue(registration, forKey: key)
        withExtendedLifetime(previous) {}
    }

    /// Creates a root scope with a snapshot of the current registrations and fresh caches.
    public func build() -> Resolver {
        Resolver(registrations: registrations)
    }
}
