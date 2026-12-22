// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

/// The mutable containers share lookup rules and supply their own synchronization.
struct RegistrationTable<Factory> {
    enum Source {
        case instance(Any)
        case factory(Factory)
    }

    struct Entry {
        var instance: Any?
        var factory: Factory?
    }

    private var entries: [ObjectIdentifier: Entry] = [:]

    func source(for key: ObjectIdentifier, from strategy: InjectingType) -> Source? {
        guard let entry = entries[key] else { return nil }
        if strategy != .factory, let instance = entry.instance { return .instance(instance) }
        if strategy != .singleton, let factory = entry.factory { return .factory(factory) }
        return nil
    }

    /// Returns the displaced entry so the caller can release it outside the lock.
    @discardableResult
    mutating func update(
        _ key: ObjectIdentifier,
        _ strategy: InjectingType,
        instance: Any? = nil,
        factory: Factory? = nil
    ) -> Entry? {
        var entry = entries[key] ?? Entry()
        if strategy != .factory { entry.instance = instance }
        if strategy != .singleton { entry.factory = factory }
        if entry.factory == nil && entry.instance == nil {
            return entries.removeValue(forKey: key)
        }
        return entries.updateValue(entry, forKey: key)
    }
}

func singleton<T>(_ value: T) -> Any {
    guard let result = baseValue(value) else {
        preconditionFailure("Singleton builder for \(T.self) must return a non-nil value")
    }
    return result
}

func required<T>(_ value: T?, from strategy: InjectingType) throws -> T {
    guard let value else {
        throw InjectorError.typeNotFound(message: "Unable to resolve \(T.self) from \(strategy)")
    }
    return value
}
