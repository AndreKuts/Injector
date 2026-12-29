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

// All callers wait for the same teardown, including any rollback started before close.
final class ScopeCache {
    private var values: [ServiceKey: any StoredDependency] = [:]
    private let input: ServiceKey?
    // Preserve caller ownership through protocol aliases, including a result that
    // arrives after close has already removed the input from the cache.
    private weak var inputResource: AnyObject?

    // Keep only weak identities after rollback. An allocator can reuse an object's address.
    private struct RejectedReference {
        weak var object: AnyObject?
    }
    private var rejected: [ObjectIdentifier: RejectedReference] = [:]
    private var rollback: Task<Void, Never>?
    private var assemblies = 0
    private var lateResources: AsyncStream<any ScopeResource>.Continuation?
    private(set) var closing: Task<Void, Never>?

    init(input: (ServiceKey, any StoredDependency)? = nil) {
        self.input = input?.0
        if let (key, value) = input {
            values[key] = value
            if let resource = value.resource, type(of: resource) is AnyObject.Type {
                inputResource = resource as AnyObject
            }
        }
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

    private func ownedResource(_ value: (any StoredDependency)?) -> (any ScopeResource)? {
        guard let resource = value?.resource else { return nil }
        if let inputResource, type(of: resource) is AnyObject.Type, resource as AnyObject === inputResource {
            return nil
        }
        return resource
    }

    func wasRejected(_ value: (any StoredDependency)?) -> Bool {
        guard !rejected.isEmpty, let resource = value?.resource, type(of: resource) is AnyObject.Type
        else { return false }
        let object = resource as AnyObject
        return rejected[ObjectIdentifier(object)]?.object === object
    }

    // A factory can return a valid resource before a keyed property fails assembly.
    // Start cleanup before allowing a retry. An alias must never close
    // the caller's input or an already committed service.
    func reject(_ value: any StoredDependency) {
        guard let resource = ownedResource(value), !wasRejected(value) else { return }
        if closing != nil {
            lateResources?.yield(resource)
            return
        }
        if type(of: resource) is AnyObject.Type {
            let object = resource as AnyObject
            for stored in values.values {
                if let existing = stored.resource, existing as AnyObject === object { return }
            }
            rejected = rejected.filter { $0.value.object != nil }
            rejected[ObjectIdentifier(object)] = RejectedReference(object: object)
        }
        let previous = rollback
        rollback = Task.detached(priority: Task.currentPriority) {
            await resource.invalidate()
            await previous?.value
        }
    }

    func invalidateOnClose(_ value: (any StoredDependency)?) {
        if let resource = ownedResource(value), !wasRejected(value) { lateResources?.yield(resource) }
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
        let resources = values.compactMap { key, stored in key == input ? nil : ownedResource(stored) }
        let rollbacks = rollback
        rollback = nil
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
            await rollbacks?.value
        }
        closing = task
        // The owner first marks itself closed. Release user objects outside dictionary mutation.
        let previous = values
        values = [:]
        withExtendedLifetime(previous) {}
        return task
    }
}
