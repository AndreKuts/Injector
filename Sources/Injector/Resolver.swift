// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

/// A synchronous view of a graph. Keep related scopes in one isolation domain.
///
/// Hand features their resolved services. The session owner keeps the resolver and
/// calls `close()` at logout, even when consumers retain individual services.
public final class Resolver {
    /// Maximum number of simultaneous synchronous factory calls on a thread across graphs.
    public static let maximumFactoryDepth = 32

    private final class Graph {
        let entries: [ServiceKey: ResolutionEntry]
        var lastScopeID: UInt64 = 0
        var activeStack: FactoryStack?
        var singletonDepth = 0
        lazy var singletonResolver = Resolver(borrowing: self)

        init(_ registrations: [ServiceKey: Registration]) {
            entries = registrations.mapValues(ResolutionEntry.init)
        }
    }

    /// The identity of this session, independent of the account's identity.
    public let id = ScopeID()

    /// True once shutdown has started or the borrowed graph has expired.
    public var isClosed: Bool { owner == nil && borrowed == nil }

    // Singleton factories can retain the borrowed view without owning the graph or any caller.
    private var owner: Graph?
    private weak var borrowed: Graph?
    private let ordinal: UInt64
    private let cache: ScopeCache

    init(registrations: [ServiceKey: Registration]) {
        owner = Graph(registrations)
        ordinal = 0
        cache = ScopeCache()
    }

    private init(borrowing graph: Graph) {
        borrowed = graph
        ordinal = 0
        cache = ScopeCache()
    }

    private init(graph: Graph, input: (ServiceKey, any StoredDependency)? = nil) {
        owner = graph
        graph.lastScopeID += 1
        ordinal = graph.lastScopeID
        cache = ScopeCache(input: input)
    }

    /// Creates an independent scope sharing the graph's singletons but no session input.
    /// - Throws: `ResolutionError` for a closed scope or a singleton factory.
    public func makeScope() throws -> Resolver {
        Resolver(graph: try graphForNewScope())
    }

    /// Creates a scope binding the exact input key declared in the builder.
    /// - Throws: `ResolutionError` for an undeclared input, nil, closure or singleton access.
    public func makeScope<Input>(with key: DependencyKey<Input>, value: Input) throws -> Resolver {
        let graph = try graphForNewScope(key.identity)
        guard let entry = graph.entries[key.identity], case .scopeInput = entry.registration.source else {
            throw ResolutionError(
                .missingScopeInput,
                key: key.identity,
                scope: id,
                registration: graph.entries[key.identity]?.registration
            )
        }
        guard let stored = Stored(value) else {
            throw ResolutionError(
                .invalidValue,
                key: key.identity,
                scope: id,
                registration: entry.registration
            )
        }
        return Resolver(graph: graph, input: (key.identity, stored))
    }

    #if compiler(>=6.0)
        /// Rejects new requests, releases this scope's input and cache, and invalidates its resources.
        ///
        /// Independent scopes stay open. Concurrent calls from the owner await the same work,
        /// including scoped resources returned by factories still on the synchronous call stack.
        /// A borrowed singleton view owns no scope and cannot close the graph.
        public func close(isolation: isolated (any Actor)? = #isolation) async {
            await beginClosing()?.value
        }
    #else
        // Before Swift 6, keep beginClosing() on the caller's executor. Only the
        // detached teardown task is accessed across suspension.
        /// Closes this scope and waits for its resources to finish invalidating.
        @_unsafeInheritExecutor
        public func close() async {
            let task = beginClosing()
            await task?.value
        }
    #endif

    /// Returns the value bound to this exact key or throws a `ResolutionError`.
    public func resolve<Value>(_ key: DependencyKey<Value>) throws -> Value {
        let graph = try liveGraph(for: key.identity)
        guard let entry = graph.entries[key.identity] else {
            throw ResolutionError(.missingRegistration, key: key.identity, scope: id)
        }
        return try value(for: key.identity, entry: entry, graph: graph)
    }

    /// Returns nil only when the requested key is absent. Closure and dependency errors propagate.
    public func resolveIfPresent<Value>(_ key: DependencyKey<Value>) throws -> Value? {
        let graph = try liveGraph(for: key.identity)
        guard let entry = graph.entries[key.identity] else { return nil }
        return .some(try value(for: key.identity, entry: entry, graph: graph))
    }

    private func beginClosing() -> Task<Void, Never>? {
        if let closing = cache.closing { return closing }
        guard let graph = owner else { return nil }
        owner = nil
        // Mark closed before any user deinitializer can synchronously look up another service.
        return withExtendedLifetime(graph) { cache.close() }
    }

    private func graphForNewScope(_ key: ServiceKey? = nil) throws -> Graph {
        guard let owner, owner.singletonDepth == 0 else {
            throw ResolutionError(cache.closing == nil ? .scopeViolation : .scopeClosed, key: key, scope: id)
        }
        return owner
    }

    // Even a keyless initializer can start work. Validate the scope before entering it,
    // and keep a borrowed graph alive throughout the synchronous construction.
    package func assemble<Model>(_ make: () throws -> Model) throws -> Model {
        try withExtendedLifetime(liveGraph(for: nil)) {
            try whileOpen { try FactoryStack.current.assemble(self, make) }
        }
    }

    // Even a synchronous factory can start an immediate task that closes this scope.
    // Wait for its frame to unwind before completing teardown and never publish its result.
    private func whileOpen<Output>(
        _ key: ServiceKey? = nil,
        entry: ResolutionEntry? = nil,
        _ make: () throws -> Output
    ) throws -> Output {
        cache.enterAssembly()
        defer { cache.leaveAssembly() }
        do {
            let result = try make()
            if cache.closing == nil { return result }
        } catch {
            if cache.closing == nil { throw error }
        }
        throw ResolutionError(.scopeClosed, key: key, scope: id, registration: entry?.registration)
    }

    private func liveGraph(for key: ServiceKey?) throws -> Graph {
        guard let graph = owner ?? borrowed else {
            throw ResolutionError(cache.closing == nil ? .scopeViolation : .scopeClosed, key: key, scope: id)
        }
        return graph
    }

    private func value<Value>(for key: ServiceKey, entry: ResolutionEntry, graph: Graph) throws -> Value {
        if entry.registration.lifetime == .scoped {
            guard owner != nil, graph.singletonDepth == 0 else {
                throw ResolutionError(.scopeViolation, key: key, scope: id, registration: entry.registration)
            }
            if let cached = cache[key] as? Stored<Value> { return cached.value }
        }
        if case .instance(let instance) = entry.registration.source {
            guard let stored = instance as? Stored<Value> else {
                throw ResolutionError(.invalidValue, key: key, registration: entry.registration)
            }
            return stored.value
        }
        return try whileOpen(key, entry: entry) {
            guard case .factory(let make) = entry.registration.source else {
                throw ResolutionError(
                    .missingScopeInput,
                    key: key,
                    scope: id,
                    registration: entry.registration
                )
            }
            // A released capture may reenter. Leave the active path before its last release.
            defer { withExtendedLifetime(make) {} }
            return try create(key, entry: entry, graph: graph, make: make)
        }
    }

    private func create<Value>(
        _ key: ServiceKey,
        entry: ResolutionEntry,
        graph: Graph,
        make: (Resolver) throws -> (any StoredDependency)?
    ) throws -> Value {
        let lifetime = entry.registration.lifetime
        let restricted = lifetime == .singleton || owner == nil || graph.singletonDepth > 0
        let scope = restricted ? nil : id
        // Reuse the thread's depth counter only until the synchronous call returns.
        let outermost = graph.activeStack == nil
        let stack = graph.activeStack ?? FactoryStack.current
        guard stack.depth < Self.maximumFactoryDepth else {
            throw ResolutionError(
                .depthLimitExceeded,
                key: key,
                scope: scope,
                registration: entry.registration
            )
        }
        guard entry.enter(scope: ordinal, newestScope: graph.lastScopeID) else {
            throw ResolutionError(
                .circularDependency,
                key: key,
                scope: scope,
                registration: entry.registration
            )
        }
        if outermost { graph.activeStack = stack }
        stack.enter()
        if restricted { graph.singletonDepth += 1 }
        defer {
            if restricted { graph.singletonDepth -= 1 }
            entry.leave(scope: ordinal)
            stack.leave()
            if outermost { graph.activeStack = nil }
        }
        // Ownership starts when a scoped factory returns, before assemble validates
        // keyed properties. Roll back an uncommitted result on any subsequent error.
        var uncommitted: (any StoredDependency)?
        defer { if let uncommitted { cache.reject(uncommitted) } }
        let output: (any StoredDependency)?
        do {
            let factoryResolver = restricted ? graph.singletonResolver : self
            output = try stack.assemble(factoryResolver) {
                let value = try make(factoryResolver)
                if lifetime == .scoped {
                    if cache.closing != nil {
                        cache.invalidateOnClose(value)
                        throw ResolutionError(.scopeClosed)
                    }
                    uncommitted = value
                }
                return value
            }
        } catch let error as ResolutionError {
            throw error.requested(by: key, in: scope, at: entry.registration)
        } catch {
            throw ResolutionError(
                .factoryFailed,
                key: key,
                scope: scope,
                registration: entry.registration,
                cause: error
            )
        }
        guard let stored = output as? Stored<Value> else {
            throw ResolutionError(.invalidValue, key: key, scope: scope, registration: entry.registration)
        }
        switch lifetime {
        case .singleton: entry.registration.source = .instance(stored)
        case .scoped:
            guard !cache.wasRejected(stored) else {
                throw ResolutionError(.invalidValue, key: key, scope: scope, registration: entry.registration)
            }
            cache.store(stored, for: key)
            uncommitted = nil
        case .factory: break
        }
        return stored.value
    }
}
