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

    // Factories are stored as (any Injector) -> Any so they can be retrieved uniformly
    // regardless of whether the caller knows the concrete return type at compile time.
    // This is required for extractOptional<T> when T is Optional<Wrapped> — the factory
    // was registered under Wrapped's key, not Optional<Wrapped>'s key.
    private typealias AnyFactory = (any Injector) -> Any

    private let queue = DispatchQueue(label: "com.dependencies.injector", attributes: .concurrent)
    private var singletons: [ObjectIdentifier: Any] = [:]
    private var factories: [ObjectIdentifier: AnyFactory] = [:]

    public init() {}

    public func inject<T>(for injectType: InjectingType, typeBuilder builder: @escaping (any Injector) -> T) {
        let baseType = (T.self as? AnyOptional.Type)?.baseType() ?? T.self
        let key = ObjectIdentifier(baseType)
        // Wrap the typed builder in an Any-returning closure so all factories share
        // the same storable type, enabling retrieval without knowing T at the call site.
        let anyBuilder: AnyFactory = { builder($0) }
        switch injectType {
        case .singleton:
            let instance = builder(self)
            queue.sync(flags: .barrier) { singletons[key] = instance }
        case .factory:
            queue.sync(flags: .barrier) { factories[key] = anyBuilder }
        case .both:
            let instance = builder(self)
            queue.sync(flags: .barrier) {
                singletons[key] = instance
                factories[key] = anyBuilder
            }
        }
    }

    public func eject<T>(type: T.Type, from injectType: InjectingType) {
        let baseType = (T.self as? AnyOptional.Type)?.baseType() ?? T.self
        let key = ObjectIdentifier(baseType)
        queue.sync(flags: .barrier) {
            switch injectType {
            case .singleton: singletons.removeValue(forKey: key)
            case .factory:   factories.removeValue(forKey: key)
            case .both:
                singletons.removeValue(forKey: key)
                factories.removeValue(forKey: key)
            }
        }
    }

    public func extractOptional<T>(from injectType: InjectingType) -> T? {
        // For Optional<Wrapped>, use the Wrapped key — the caller registers MyType,
        // not Optional<MyType>, and expects @Injected var x: MyType? to resolve it.
        // Swift's as? cast handles the non-optional → Optional promotion automatically.
        let key: ObjectIdentifier
        if let optionalType = T.self as? AnyOptional.Type {
            key = ObjectIdentifier(optionalType.baseType())
        } else {
            key = ObjectIdentifier(T.self)
        }

        // Read both values atomically, then invoke any factory outside the lock
        // to avoid a deadlock if the factory calls back into inject() (which takes a barrier).
        let (rawSingleton, rawFactory): (Any?, AnyFactory?) = queue.sync {
            (singletons[key], factories[key])
        }

        switch injectType {
        case .singleton:
            guard let raw = rawSingleton else { return nil }
            return raw as? T
        case .factory:
            guard let factory = rawFactory else { return nil }
            return factory(self) as? T
        case .both:
            if let raw = rawSingleton, let value = raw as? T { return value }
            guard let factory = rawFactory else { return nil }
            return factory(self) as? T
        }
    }

    public func extractThrows<T>(from injectType: InjectingType) throws -> T {
        let key = ObjectIdentifier(T.self)
        let (rawSingleton, rawFactory): (Any?, AnyFactory?) = queue.sync {
            (singletons[key], factories[key])
        }

        switch injectType {
        case .singleton:
            if let value = rawSingleton as? T { return value }
        case .factory:
            if let value = rawFactory?(self) as? T { return value }
        case .both:
            if let value = rawSingleton as? T { return value }
            if let value = rawFactory?(self) as? T { return value }
        }
        throw InjectorError.typeNotFound(message: "Injector: Unable to extract \(T.self) as \(injectType). Make sure it is registered.")
    }

    public func extract<T>(from injectType: InjectingType) -> T {
        let key = ObjectIdentifier(T.self)
        let (rawSingleton, rawFactory): (Any?, AnyFactory?) = queue.sync {
            (singletons[key], factories[key])
        }

        switch injectType {
        case .singleton:
            if let value = rawSingleton as? T { return value }
        case .factory:
            if let value = rawFactory?(self) as? T { return value }
        case .both:
            if let value = rawSingleton as? T { return value }
            if let value = rawFactory?(self) as? T { return value }
        }
        preconditionFailure("Injector: Unable to extract type \(T.self) as \(injectType). Make sure it's registered.")
    }
}
