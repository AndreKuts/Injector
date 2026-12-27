// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

/// Identifies declared `Optional` layers without opening an erased payload.
protocol AnyOptional {
    /// Returns the base (non-optional) type obtained by stripping all optional layers.
    ///
    /// For example, `Int??` returns `Int.self`.
    static func wrappedType() -> Any.Type

    /// Returns the innermost non-nil value by recursively unwrapping optional layers.
    ///
    /// Returns `nil` if any layer in the chain is `nil`.
    var innermostValue: Any? { get }
    static var noneValue: Any { get }
    static func wrapping(_ value: Any) -> Any?
}

extension Optional: AnyOptional {
    static var noneValue: Any { Self.none as Any }

    static func wrapping(_ value: Any) -> Any? {
        guard let inner: Wrapped = converted(value) else { return nil }
        return .some(Self.some(inner) as Any)
    }

    static func wrappedType() -> Any.Type {
        if let nested = Wrapped.self as? AnyOptional.Type {
            return nested.wrappedType()
        }
        return Wrapped.self
    }

    var innermostValue: Any? {
        guard let wrapped = self else { return nil }
        return baseValue(wrapped)
    }
}

/// Registration and lookup use the same base type at every optional depth.
func baseType(_ type: Any.Type) -> Any.Type {
    (type as? AnyOptional.Type)?.wrappedType() ?? type
}

/// Unwraps only declared optional layers. A value inside `Any` or a protocol keeps its dynamic type.
func baseValue<T>(_ value: T) -> Any? {
    guard T.self is AnyOptional.Type, let optional = value as? any AnyOptional else {
        return .some(value as Any)
    }
    return optional.innermostValue
}

/// Rebuilds the requested optional layers. A direct cast to `Any?` can discard a boxed `nil`.
func converted<T>(_ value: Any) -> T? {
    guard let optional = T.self as? AnyOptional.Type else { return value as? T }
    guard let wrapped = optional.wrapping(value) else { return nil }
    return wrapped as? T
}

/// Distinguishes an explicit `nil` from a missing registration.
enum FactoryValue {
    case payload(Any)
    case explicitNil(Any)

    init<T>(_ value: T) {
        if let base = baseValue(value) {
            self = .payload(base)
        } else {
            self = .explicitNil(value as Any)
        }
    }

    func result<T>() -> T? {
        switch self {
        case .payload(let value): return converted(value)
        case .explicitNil(let value):
            // Casting to `Any` would turn an absent result into a boxed `Optional`.
            guard T.self is AnyOptional.Type else { return nil }
            return value as? T
        }
    }
}

/// Returns `.some(T.none)` for an optional type and `nil` for a required type.
func missingOptional<T>(_ type: T.Type) -> T? {
    guard let optional = type as? AnyOptional.Type else { return nil }
    return optional.noneValue as? T
}
