// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

/// A synchronous view of a graph with fixed registrations and a local scope.
///
/// Keep the graph and all its scopes in one isolation domain, such as `MainActor`.
/// Pass resolved `Sendable` services or an ``AsyncProvider`` to concurrent tasks.
public final class Resolver {
    private final class Graph {
        let registrations: [ServiceKey: Registration]
        var singletons: [ServiceKey: Any] = [:]
        var context = ResolutionContext()

        init(_ registrations: [ServiceKey: Registration]) {
            self.registrations = registrations
        }
    }

    private let graph: Graph
    private let scopeID: UInt64
    private var scoped: [ServiceKey: Any] = [:]

    init(registrations: [ServiceKey: Registration]) {
        graph = Graph(registrations)
        scopeID = 0
    }

    private init(graph: Graph) {
        self.graph = graph
        scopeID = graph.context.newScopeID()
    }

    /// Creates a scope with its own cache and the same graph singletons.
    ///
    /// Create related scopes before resolving a scoped service that refers to its
    /// counterpart in another scope. Reentry through a new scope is a cycle.
    public func makeScope() -> Resolver {
        Resolver(graph: graph)
    }

    /// Returns the service registered for the requested type and name.
    ///
    /// - Throws: ``ResolutionError`` with the dependency path if lookup or construction fails.
    public func resolve<T>(_ type: T.Type, name: String? = nil) throws -> T {
        let key = ServiceKey(type, name)
        guard let registration = graph.registrations[key] else {
            throw ResolutionError(.missingRegistration, path: [key], registration: nil)
        }
        return try value(for: key, registration: registration)
    }

    /// Returns `nil` only when the requested key is absent.
    ///
    /// - Throws: ``ResolutionError`` if a registered service or one of its dependencies fails.
    public func resolveIfPresent<T>(_ type: T.Type, name: String? = nil) throws -> T? {
        let key = ServiceKey(type, name)
        guard let registration = graph.registrations[key] else { return nil }
        let result: T = try value(for: key, registration: registration)
        return result
    }

    private func value<T>(for key: ServiceKey, registration: Registration) throws -> T {
        try graph.context.validateLifetime(registration, for: key)
        let cached: Any?
        switch registration.lifetime {
        case .singleton: cached = graph.singletons[key]
        case .scoped: cached = scoped[key]
        case .factory: cached = nil
        }
        if let value = cached {
            guard let result: T = converted(value) else {
                throw ResolutionError(.invalidValue, path: [key], registration: registration)
            }
            return result
        }

        try graph.context.enter(key, registration: registration, scopeID: scopeID)
        defer { graph.context.leave() }
        let value: Any?
        do {
            value = try registration.make(self)
        } catch let error as ResolutionError {
            throw error.requested(by: key, at: registration)
        } catch {
            throw ResolutionError(.factoryFailed, path: [key], registration: registration, cause: error)
        }

        guard let base = value, let result: T = converted(base) else {
            throw ResolutionError(.invalidValue, path: [key], registration: registration)
        }
        switch registration.lifetime {
        case .singleton: graph.singletons[key] = base
        case .scoped: scoped[key] = base
        case .factory: break
        }
        return result
    }
}
