// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector

/// A property or lookup could not supply a dependency.
public enum InjectionError: String, Error {
    /// Construct the owner inside a synchronous `try scope.inject { ... }` call.
    case missingContext
    /// The registry is empty or the explicitly bound injector was released.
    case missingRegistry
    /// The requested service or lifetime has no registration.
    case missingDependency
    /// The registered result cannot be used as the requested type.
    case invalidValue
    /// A registered factory or a pending property depends on itself.
    case circularDependency
    /// The synchronous factory chain exceeded the lookup limit.
    case depthLimitExceeded
}

/// A key's result captured at assembly. Only the result travels with the consumer.
public struct InjectedValue<Service: Sendable>: Sendable {
    fileprivate let result: Result<Service, any Error>

    /// Returns the bound service or throws the original resolution failure.
    public func callAsFunction() throws -> Service { try result.get() }
}

private enum Binding<Value: Sendable>: Sendable {
    case key(Result<Value, any Error>)
    case registry(@Sendable () throws -> Value)
}

/// A service obtained from the app registry or an explicit graph key.
///
/// Both forms require a Sendable value because an actor can initialize its own stored properties.
/// Use `@Injected private var info: AppInfo` for a lazily resolved app-wide service.
/// Use `@Injected(Keys.account) private var account: Account` to read `account.id` after assembly.
/// In an `@Observable` model, apply `@ObservationIgnored` to the injected property.
@propertyWrapper
public struct Injected<Value: Sendable>: Sendable {
    private let binding: Binding<Value>

    /// The bound service, or a throwing accessor when the keyed property's type is inferred.
    /// - Precondition: Read a direct keyed value after successful assembly. A required
    ///   registry service must resolve successfully.
    public var wrappedValue: Value {
        switch binding {
        case .key(.success(let value)): return value
        case .key(.failure):
            preconditionFailure("Unbound keyed property. Use scope.inject and read $property.get() in init.")
        case .registry(let resolve): return requiredValue(resolve)
        }
    }

    /// For a typed property, check `try $account.get()` during initialization.
    /// For an inferred keyed property the projection returns the accessor. Use `try account()`.
    public var projectedValue: Result<Value, any Error> {
        switch binding {
        case .key(let result): return result
        case .registry(let resolve): return Result(catching: resolve)
        }
    }

    /// Binds to the current snapshot during checked factory construction.
    /// Elsewhere, concurrent reads share the first successful lookup.
    public init(_ strategy: InjectingType = .both) {
        binding = Self.registryBinding(strategy, local: nil)
    }

    /// Uses only this injector. Outside checked construction, it is held weakly
    /// until the first successful lookup.
    public init(_ strategy: InjectingType = .both, using injector: DependencyInjector) {
        binding = Self.registryBinding(strategy, local: injector)
    }

    /// Binds the explicitly declared property type in the current scope or graph factory.
    /// The defaulted type argument lets unannotated properties retain the callable form.
    public init<Key: DependencyKey<Value>>(_ key: Key, as _: Value.Type = Value.self) {
        binding = .key(FactoryStack.current.bind(key) ?? .failure(InjectionError.missingContext))
    }

    /// Without a property type annotation, use `try account()` to access the same binding.
    public init<Service: Sendable>(_ key: DependencyKey<Service>) where Value == InjectedValue<Service> {
        let result = FactoryStack.current.bind(key) ?? .failure(InjectionError.missingContext)
        binding = .key(.success(InjectedValue(result: result)))
    }

    private static func registryBinding(
        _ strategy: InjectingType,
        local: DependencyInjector?
    ) -> Binding<Value> {
        if let result: Result<Value, any Error> = FactoryStack.current.bindRegistry({ source in
            guard let registry = local ?? (source as? DependencyInjector) else {
                throw InjectionError.missingRegistry
            }
            return try registry.lookup(from: strategy, allowMissingOptional: true)
        }) {
            return .registry { try result.get() }
        }
        let lookup: @Sendable () -> DependencyInjector?
        if let local {
            lookup = { [weak local] in local }
        } else {
            lookup = { InjectorRegistry.resolve() }
        }
        let cache = PropertyCache<Value>()
        return .registry {
            try cache.value {
                guard let injector = lookup() else { throw InjectionError.missingRegistry }
                return try injector.extractThrows(from: strategy)
            }
        }
    }
}

extension Resolver {
    /// Constructs a model in the resolver's isolation domain and reports keyed lookup failures.
    ///
    /// Keep the closure synchronous and publish its result only after this call succeeds.
    /// A closed scope rejects the request before running the closure. If the scope starts
    /// closing during assembly, the call throws `scopeClosed` instead of returning the model.
    /// Nested calls restore the previous context, including when construction throws.
    public func inject<Model>(_ make: () throws -> Model) throws -> Model {
        try assemble(make)
    }
}
