// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

/// The reuse policy for values created by a registered factory.
public enum Lifetime: Sendable {
    /// Shares the first successful result across the graph.
    case singleton

    /// Caches the first successful result in the current scope until closure.
    case scoped

    /// Invokes the factory on every lookup.
    case factory
}

/// A mutable set of registrations that produces independent graphs.
///
/// Keep configuration and all scopes of a graph in one isolation domain.
public final class ContainerBuilder {
    private var registrations: [ServiceKey: Registration] = [:]

    /// Creates a builder with no registrations.
    public init() {}

    /// Registers a non-nil value shared by every snapshot containing this registration.
    ///
    /// Supplied instances are owned by the caller. Closing a scope never invalidates them.
    /// - Throws: `ResolutionError` for a duplicate key or a declared nil value.
    public func register<Value>(
        _ key: DependencyKey<Value>,
        instance: Value,
        replacing: Bool = false,
        file: String = #fileID,
        line: UInt = #line
    ) throws {
        guard let stored = Stored(instance) else {
            throw ResolutionError(.invalidValue, key: key.identity, file: file, line: line)
        }
        let entry = Registration(lifetime: .singleton, file: file, line: line, source: .instance(stored))
        try install(entry, for: key.identity, replacing: replacing)
    }

    /// Registers a throwing factory whose result must match the key's value type.
    ///
    /// Singleton factories receive a restricted view with no access to session state.
    /// A scoped factory transfers ownership of its result to the scope. Return a fresh
    /// `ScopeResource` per scope. A failed binding after return starts cleanup of a rejected
    /// resource. If the factory itself throws, it owns cleanup of its partial work.
    /// - Throws: `ResolutionError` if the same key was already registered without replacement.
    public func register<Value>(
        _ key: DependencyKey<Value>,
        lifetime: Lifetime = .factory,
        replacing: Bool = false,
        file: String = #fileID,
        line: UInt = #line,
        factory: @escaping (Resolver) throws -> Value
    ) throws {
        let entry = Registration(
            lifetime: lifetime,
            file: file,
            line: line,
            source: .factory { Stored(try factory($0)) }
        )
        try install(entry, for: key.identity, replacing: replacing)
    }

    /// Declares a caller-owned value to bind with `Resolver.makeScope(with:value:)`.
    ///
    /// Group immutable fields in a single context. Unbound scopes cannot read this input.
    public func registerScopeInput<Value>(
        _ key: DependencyKey<Value>,
        replacing: Bool = false,
        file: String = #fileID,
        line: UInt = #line
    ) throws {
        let entry = Registration(lifetime: .scoped, file: file, line: line, source: .scopeInput)
        try install(entry, for: key.identity, replacing: replacing)
    }

    /// Creates an independent root scope. This does not execute any factories.
    public func build() -> Resolver {
        Resolver(registrations: registrations)
    }

    private func install(_ entry: Registration, for key: ServiceKey, replacing: Bool) throws {
        if !replacing, let existing = registrations[key] {
            throw ResolutionError(.duplicateRegistration, key: key, registration: existing)
        }
        // Deinitializers can reenter the builder. Publish first, then release the old captures.
        let previous = registrations.updateValue(entry, forKey: key)
        withExtendedLifetime(previous) {}
    }
}
