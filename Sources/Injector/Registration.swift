// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

/// A stable identity whose value type is fixed at declaration.
///
/// Declare each key once. Keep its static type from registration through lookup.
/// Do not erase keys to `Any` and cast them back to another specialization.
public final class DependencyKey<Value>: Sendable {
    let identity: ServiceKey

    /// Creates an independent key. The optional label is private diagnostic context only.
    public init(_ label: String? = nil) {
        identity = ServiceKey(label)
    }
}

final class ServiceKey: Sendable, Hashable {
    let label: String?

    init(_ label: String? = nil) {
        self.label = label
    }

    static func == (lhs: ServiceKey, rhs: ServiceKey) -> Bool { lhs === rhs }

    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

struct Registration {
    enum Source {
        case instance(any StoredDependency)
        case factory((Resolver) throws -> (any StoredDependency)?)
        case scopeInput
    }

    let lifetime: Lifetime
    let file: String
    let line: UInt
    var source: Source
}

// Box the exact declared value once. No conversion of the payload or lookup by runtime type.
protocol StoredDependency {
    var resource: (any ScopeResource)? { get }
}

struct Stored<Value>: StoredDependency {
    let value: Value
    var resource: (any ScopeResource)? { value as? any ScopeResource }

    init?(_ value: Value) {
        guard !isDeclaredNil(value) else { return nil }
        self.value = value
    }
}
