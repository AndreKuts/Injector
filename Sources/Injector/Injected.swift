// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

/// A property that caches its first successful lookup, including a factory result.
///
/// Access the owning object from one isolation domain. An unregistered optional is retried
/// on the next read. An explicitly returned `nil` is a successful optional result.
@propertyWrapper
public struct Injected<T> {
    private let injectType: InjectingType
    private let resolveInjector: () -> (any Injector)?
    private var cached: T?

    /// Looks up the current ``InjectorRegistry`` binding on each uncached read.
    public init(_ injectType: InjectingType = .both) {
        self.injectType = injectType
        self.resolveInjector = InjectorRegistry.resolve
    }

    /// Binds this property to a local container independently of the global registry.
    ///
    /// Class instances are held weakly to avoid retaining singleton owners. Keep the container
    /// alive until the first successful lookup. Value types are stored by value.
    public init(_ injectType: InjectingType = .both, using injector: any Injector) {
        self.injectType = injectType
        if type(of: injector) is AnyClass {
            let object = injector as AnyObject
            resolveInjector = { [weak object] in object as? any Injector }
        } else {
            resolveInjector = { injector }
        }
    }

    /// Returns the cached result or looks up the dependency.
    ///
    /// - Precondition: An uncached required dependency needs a live container and a registration.
    public var wrappedValue: T {
        mutating get {
            if let cached {
                return cached
            }

            let injector = resolveInjector()
            if let missing = missingOptional(T.self) {
                if let value: T = injector?.extractOptional(from: injectType) {
                    cached = value
                    return value
                }
                return missing
            }

            guard let injector else {
                preconditionFailure("No live injector for \(T.self)")
            }
            let value: T = injector.extract(from: injectType)
            cached = value
            return value
        }
    }
}
