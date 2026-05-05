//  MIT License
//
//  Copyright (c) 2025 Andrew Kuts
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in all
//  copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
//  SOFTWARE.

import Foundation

/// The `Injector` protocol defines the interface for dependency injection.
public protocol Injector {

    /**
     Injects a dependency into the injector's state.

     - Parameters:
        - type: The type of injection (`singleton`, `factory`, or `both`).
        - builder: A closure that builds and returns an instance of the dependency.
     */
    func inject<T>(for injectType: InjectingType, typeBuilder builder: @escaping (any Injector) -> T)

    /**
     Ejects a dependency from the injector's state.

     - Parameters:
        - type: Type of object to eject.
        - injectType: The type of injection (`singleton`, `factory`, or `both`).
     */
    func eject<T>(type: T.Type, from injectType: InjectingType)

    /**
     Extracts a dependency from the injector's state.

     - Parameters:
        - type: The type of injection (`singleton`, `factory`, or `both`).

     - Returns: The extracted dependency of type `T`.
     */
    func extract<T>(from injectType: InjectingType) -> T

    /**
     Extracts a dependency from the injector's state, throwing an error if it does not exist.

     - Parameters:
        - injectType: The type of injection (`singleton`, `factory`, or `both`).

     - Throws: `InjectorError.typeNotFound` if the dependency is not registered.

     - Returns: The extracted dependency of type `T`.
     */
    func extractThrows<T>(from injectType: InjectingType) throws -> T

    /**
     Extracts a dependency from the injector's state

     - Parameters:
        - injectType: The type of injection (`singleton`, `factory`, or `both`).

     - Returns: The extracted dependency of type `T?`.
     */
    func extractOptional<T>(from injectType: InjectingType) -> T?
}


public extension Injector {

    /**
     Extracts a dependency from the injector's state using the `.both` strategy.

     - Returns: The extracted dependency of type `T`.
     */
    func extract<T>() -> T {
        extract(from: .both)
    }
}


open class DependencyInjector: Injector {

    private typealias AnyFactory = (any Injector) -> Any

    // pthread_rwlock_t gives concurrent reads / exclusive writes with lower overhead
    // than DispatchQueue.sync, and is available on all supported platforms (iOS 13+).
    // It must not be copied — safe here because DependencyInjector is a class.
    private var rwlock = pthread_rwlock_t()
    private var singletons: [ObjectIdentifier: Any] = [:]
    private var factories: [ObjectIdentifier: AnyFactory] = [:]

    public init() {
        pthread_rwlock_init(&rwlock, nil)
    }

    deinit {
        pthread_rwlock_destroy(&rwlock)
    }

    public func inject<T>(for injectType: InjectingType, typeBuilder builder: @escaping (any Injector) -> T) {
        // Normalise to base type so optional-wrapped registrations (T???) share the
        // same key as plain T and resolve at any @Injected optional depth.
        let baseType: Any.Type = (T.self as? AnyOptional.Type)?.wrappedType() ?? T.self
        let key = ObjectIdentifier(baseType)

        // Builder is called outside the barrier to avoid re-entrant deadlocks when
        // the builder itself calls inject/extract on this injector.
        let instance: T? = (injectType == .singleton || injectType == .both) ? builder(self) : nil

        // Strip optional wrapping so the stored value is always the concrete base type.
        // Swift's optional promotion then handles any as? T??? cast at extraction time.
        let storedValue: Any? = instance.map { value -> Any in
            if let opt = value as? any AnyOptional {
                guard let inner = opt.innermostValue else {
                    preconditionFailure("Injector: singleton builder for \(T.self) produced an all-nil optional — the innermost value must be non-nil")
                }
                return inner
            }
            return value
        }

        // Type-erased factory always returns the innermost base value.
        let typeErasedBuilder: (any Injector) -> Any = { injector in
            let result = builder(injector)
            if let opt = result as? any AnyOptional, let inner = opt.innermostValue {
                return inner
            }
            return result
        }

        pthread_rwlock_wrlock(&rwlock)
        defer { pthread_rwlock_unlock(&rwlock) }

        switch injectType {
        case .singleton:
            guard let stored = storedValue else {
                preconditionFailure("Injector: singleton builder for \(T.self) returned nil — builders must always produce a value")
            }
            singletons[key] = stored
        case .factory:
            factories[key] = typeErasedBuilder
        case .both:
            if let stored = storedValue {
                singletons[key] = stored
            } else {
                preconditionFailure("Injector: singleton builder for \(T.self) returned nil — builders must always produce a value")
            }

            factories[key] = typeErasedBuilder
        }
    }

    public func eject<T>(type: T.Type, from injectType: InjectingType) {

        let baseType: Any.Type = (T.self as? AnyOptional.Type)?.wrappedType() ?? T.self
        let key = ObjectIdentifier(baseType)

        pthread_rwlock_wrlock(&rwlock)
        defer { pthread_rwlock_unlock(&rwlock) }

        switch injectType {
        case .singleton:
            singletons.removeValue(forKey: key)
        case .factory:
            factories.removeValue(forKey: key)
        case .both:
            singletons.removeValue(forKey: key)
            factories.removeValue(forKey: key)
        }
    }

    public func extractOptional<T>(from injectType: InjectingType) -> T? {

        // If T is Optional<Wrapped> (at any depth), resolve using the base Wrapped key.
        pthread_rwlock_rdlock(&rwlock)
        defer { pthread_rwlock_unlock(&rwlock) }

        if let optionalType = T.self as? AnyOptional.Type {

            let wrappedType = optionalType.wrappedType()
            let key = ObjectIdentifier(wrappedType)
            let value: Any? = {
                switch injectType {
                case .singleton: return singletons[key]
                case .factory:   return factories[key].map { factory in
                    // Invoke factory outside the lock to avoid potential read->write deadlocks.
                    pthread_rwlock_unlock(&rwlock)
                    let produced = factory(self)
                    pthread_rwlock_rdlock(&rwlock)
                    return produced
                }
                case .both:
                    if let instance = singletons[key] { return instance }
                    return factories[key].map { factory in
                        pthread_rwlock_unlock(&rwlock)
                        let produced = factory(self)
                        pthread_rwlock_rdlock(&rwlock)
                        return produced
                    }
                }
            }()

            if let casted = value {
                return casted as? T
            }

        } else {

            // Non-optional T: use normalized base key as well to keep behavior consistent.
            let baseType: Any.Type = (T.self as? AnyOptional.Type)?.wrappedType() ?? T.self
            let key = ObjectIdentifier(baseType)

            switch injectType {
            case .singleton:
                if let instance = singletons[key] as? T { return instance }
            case .factory:
                if let factory = factories[key] {
                    // Call factory outside the lock to avoid potential deadlocks if builder writes.
                    pthread_rwlock_unlock(&rwlock)
                    let produced = factory(self)
                    pthread_rwlock_rdlock(&rwlock)
                    if let result = produced as? T { return result }
                }
            case .both:
                if let instance = singletons[key] as? T { return instance }
                if let factory = factories[key] {
                    pthread_rwlock_unlock(&rwlock)
                    let produced = factory(self)
                    pthread_rwlock_rdlock(&rwlock)
                    if let result = produced as? T { return result }
                }
            }
        }

        return nil
    }

    public func extractThrows<T>(from injectType: InjectingType) throws -> T {

        // Normalize to base type to align with registration and optional depth transparency.
        let baseType: Any.Type = (T.self as? AnyOptional.Type)?.wrappedType() ?? T.self
        let key = ObjectIdentifier(baseType)

        pthread_rwlock_rdlock(&rwlock)
        switch injectType {
        case .singleton:
            if let instance = singletons[key] as? T {
                pthread_rwlock_unlock(&rwlock)
                return instance
            }

            pthread_rwlock_unlock(&rwlock)
            throw InjectorError.typeNotFound(message: "Injector: Unable to extract \(T.self) as singleton. Make sure it is registered.")

        case .factory:
            if let factory = factories[key] {
                // Call factory outside the lock
                pthread_rwlock_unlock(&rwlock)
                if let result = factory(self) as? T {
                    return result
                }
                throw InjectorError.typeNotFound(message: "Injector: Unable to extract \(T.self) as factory. Make sure it is registered.")
            }

            pthread_rwlock_unlock(&rwlock)
            throw InjectorError.typeNotFound(message: "Injector: Unable to extract \(T.self) as factory. Make sure it is registered.")

        case .both:
            if let instance = singletons[key] as? T {
                pthread_rwlock_unlock(&rwlock)
                return instance
            }
            if let factory = factories[key] {
                // Call factory outside the lock
                pthread_rwlock_unlock(&rwlock)
                if let result = factory(self) as? T {
                    return result
                }
                throw InjectorError.typeNotFound(message: "Injector: Unable to extract \(T.self) as singleton or factory. Make sure it is registered.")
            }

            pthread_rwlock_unlock(&rwlock)
            throw InjectorError.typeNotFound(message: "Injector: Unable to extract \(T.self) as singleton or factory. Make sure it is registered.")
        }
    }

    public func extract<T>(from injectType: InjectingType) -> T {

        // Normalize to base type to align with registration and optional depth transparency.
        let baseType: Any.Type = (T.self as? AnyOptional.Type)?.wrappedType() ?? T.self
        let key = ObjectIdentifier(baseType)

        pthread_rwlock_rdlock(&rwlock)
        switch injectType {
        case .singleton:
            if let instance = singletons[key] as? T {
                pthread_rwlock_unlock(&rwlock)
                return instance
            }
            pthread_rwlock_unlock(&rwlock)
            preconditionFailure("Injector: Unable to extract type \(T.self) as singleton. Make sure it's registered.")

        case .factory:
            if let factory = factories[key] {
                // Call factory outside the lock
                pthread_rwlock_unlock(&rwlock)
                if let result = factory(self) as? T {
                    return result
                }
                preconditionFailure("Injector: Unable to extract type \(T.self) as factory. Make sure it's registered.")
            }
            pthread_rwlock_unlock(&rwlock)
            preconditionFailure("Injector: Unable to extract type \(T.self) as factory. Make sure it's registered.")

        case .both:
            if let instance = singletons[key] as? T {
                pthread_rwlock_unlock(&rwlock)
                return instance
            }
            if let factory = factories[key] {
                // Call factory outside the lock
                pthread_rwlock_unlock(&rwlock)
                if let result = factory(self) as? T {
                    return result
                }
                preconditionFailure("Injector: Unable to extract type \(T.self) as singleton or factory. Make sure it's registered.")
            }
            pthread_rwlock_unlock(&rwlock)
            preconditionFailure("Injector: Unable to extract type \(T.self) as singleton or factory. Make sure it's registered.")
        }
    }
}
