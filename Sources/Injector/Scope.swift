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
/// Provide a fresh resource per scope. A scope invalidates each class or actor instance once,
/// and each value registration independently. Invalidation should be idempotent and independent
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
    private var assemblies = 0
    private var lateResources: AsyncStream<any ScopeResource>.Continuation?
    private(set) var closing: Task<Void, Never>?

    init(input: (ServiceKey, any StoredDependency)? = nil) {
        self.input = input?.0
        if let (key, value) = input { values[key] = value }
    }

    subscript(key: ServiceKey) -> (any StoredDependency)? { values[key] }

    func enterAssembly() { assemblies += 1 }

    func leaveAssembly() {
        assemblies -= 1
        if assemblies == 0, let lateResources {
            self.lateResources = nil
            lateResources.finish()
        }
    }

    func store(_ value: any StoredDependency, for key: ServiceKey) {
        values[key] = value
    }

    func invalidateOnClose(_ value: (any StoredDependency)?) {
        if let resource = value?.resource { lateResources?.yield(resource) }
    }

    func close() -> Task<Void, Never> {
        if let closing { return closing }
        // A synchronous frame may still return an owned resource after a reentrant close.
        // Only Sendable resources cross executors. The last frame completes the stream.
        let pending: AsyncStream<any ScopeResource>?
        if assemblies > 0 {
            let (stream, continuation) = AsyncStream<any ScopeResource>.makeStream()
            lateResources = continuation
            pending = stream
        } else {
            pending = nil
        }
        let resources = values.compactMap { key, stored in key == input ? nil : stored.resource }
        let task = Task.detached(priority: Task.currentPriority) {
            var all = resources
            if let pending {
                for await resource in pending { all.append(resource) }
            }
            await withTaskGroup(of: Void.self) { group in
                var seen = Set<ObjectIdentifier>()
                for resource in all {
                    if type(of: resource) is AnyObject.Type,
                        !seen.insert(ObjectIdentifier(resource as AnyObject)).inserted
                    {
                        continue
                    }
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
