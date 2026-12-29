// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector

/// A configuration error detected before a registry entry is installed.
public enum RegistryError: String, Error {
    /// A registration already occupies at least one requested lifetime for this type.
    case duplicateRegistration
}

/// Builds immutable registries for keyless `@Injected` properties.
///
/// Configure in declaration order. Each eager factory can use prior registrations.
/// Lazy factories receive the snapshot that serves the lookup. Editing the builder
/// does not change a previously built registry or recreate its eager services.
public struct RegistryBuilder {
    private var entries: DependencyInjector.Entries = [:]

    /// Starts with an empty configuration.
    public init() {}

    /// Registers a checked singleton. Use `as:` to register a protocol explicitly.
    ///
    /// The expression runs after duplicate checks and without an ambient graph.
    /// A nil value, failed binding or thrown error leaves the prior entry intact.
    public mutating func register<Value: Sendable>(
        _ instance: @autoclosure () throws -> Value,
        as _: Value.Type = Value.self,
        replacing: Bool = false
    ) throws {
        try install(Value.self, strategy: .singleton, replacing: replacing, factory: nil) { _ in
            try instance()
        }
    }

    /// Registers a checked singleton, a lazy factory, or both.
    ///
    /// A duplicate type and lifetime throws `RegistryError.duplicateRegistration` before
    /// calling `make`. An explicit replacement changes only the selected lifetimes.
    /// Use the supplied read-only injector for nested lookups.
    public mutating func register<Value: Sendable>(
        for strategy: InjectingType = .singleton,
        replacing: Bool = false,
        factory make: @escaping @Sendable (DependencyInjector) throws -> Value
    ) throws {
        let factory = strategy == .singleton ? nil : DependencyInjector.Factory { FactoryValue(try make($0)) }
        try install(Value.self, strategy: strategy, replacing: replacing, factory: factory, make)
    }

    /// Returns an independent, read-only snapshot. No factory runs at build time.
    public func build() -> DependencyInjector {
        DependencyInjector(frozen: entries)
    }

    private mutating func install<Value: Sendable>(
        _ type: Value.Type,
        strategy: InjectingType,
        replacing: Bool,
        factory: DependencyInjector.Factory?,
        _ make: (DependencyInjector) throws -> Value
    ) throws {
        let key = ObjectIdentifier(baseType(type))
        let stack = FactoryStack.current
        try stack.withoutResolver {
            var entry = entries[key] ?? DependencyInjector.Entry()
            if !replacing,
                (strategy != .factory && entry.singleton != nil)
                    || (strategy != .singleton && entry.factory != nil)
            {
                throw RegistryError.duplicateRegistration
            }
            if strategy != .factory {
                let source = build()
                let value = try stack.checkedRegistryFactory(
                    source: source,
                    missingContext: InjectionError.missingContext
                ) { try make(source) }
                guard let instance = baseValue(value) else { throw InjectionError.invalidValue }
                entry.singleton = instance
            }
            if strategy != .singleton { entry.factory = factory }
            entries[key] = entry
        }
    }
}
