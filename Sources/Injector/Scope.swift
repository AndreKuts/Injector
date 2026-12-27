// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

/// A unique marker for one scope. Holding it does not retain the resolver or its services.
///
/// Compare with `===` after suspending and before applying a result to the current session.
public final class ScopeID: Sendable {
    init() {}
}

/// A resource owned by a scoped factory. Its owner closes it with `Resolver.close()`.
///
/// Provide a fresh resource per scope. Invalidation should be idempotent and independent
/// of the order in which other resources close. Do not wait for the parent scope to close.
public protocol ScopeResource: Sendable {
    /// Stops owned work and rejects new requests. Already delivered values remain with clients.
    func invalidate() async
}

extension AsyncProvider.Session: ScopeResource {}

// The scope owns no task until close. All overlapping callers wait for the same teardown.
final class ScopeCache {
    private var values: [ServiceKey: any StoredDependency] = [:]
    private let input: ServiceKey?
    private(set) var closing: Task<Void, Never>?

    init(input: (ServiceKey, any StoredDependency)? = nil) {
        self.input = input?.0
        if let (key, value) = input { values[key] = value }
    }

    subscript(key: ServiceKey) -> (any StoredDependency)? {
        get { values[key] }
        set { values[key] = newValue }
    }

    func close() -> Task<Void, Never> {
        if let closing { return closing }
        let resources = values.compactMap { key, stored in key == input ? nil : stored.resource }
        let task = Task.detached(priority: Task.currentPriority) {
            await withTaskGroup(of: Void.self) { group in
                for resource in resources {
                    group.addTask { await resource.invalidate() }
                }
            }
        }
        closing = task
        // The owner first marks itself closed. Release user objects outside dictionary mutation.
        let previous = values
        values = [:]
        withExtendedLifetime(previous) {}
        return task
    }
}
