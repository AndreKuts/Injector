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


/**
 `AsyncInjector` defines an interface for asynchronous dependency injection using Swift's `actor` model.

 This protocol enables safe injection, ejection, and retrieval of dependencies in concurrency contexts.
 */
public protocol AsyncInjector: AnyObject {

    /**
     Asynchronously injects a dependency into the internal state using the specified injection type.

     - Parameters:
     - injectType: The strategy to use (e.g. `.singleton`, `.factory`, or `.both`).
     - builder: A closure that builds and returns the dependency instance.
     */
    func inject<T>(for injectType: InjectingType, typeBuilder builder: @escaping @Sendable (any AsyncInjector) -> T) async

    /**
     Asynchronously removes a dependency from the internal state.

     - Parameters:
        - type: The type of the dependency to remove.
        - injectType: The strategy that determines which container(s) to remove the dependency from.
     */
    func eject<T>(type: T.Type, from injectType: InjectingType) async

    /**
     Asynchronously retrieves a dependency of the specified type.

     - Parameter injectType: The strategy to use for lookup (singleton, factory, or both).
     - Returns: The resolved dependency instance.
     - Precondition: The dependency must be registered; otherwise, the method will crash.
     */
    func extract<T>(from injectType: InjectingType) async -> T

    /**
     Asynchronously attempts to retrieve a dependency of the specified type, or throws if not found.
     - Parameter injectType: The strategy to use for lookup.
     - Returns: The resolved dependency instance.
     - Throws: `InjectorError.typeNotFound` if the dependency is not registered.
     */
    func extractThrows<T>(from injectType: InjectingType) async throws -> T

    /**
     Extracts a dependency from the injector's state.

     - Parameters:
        - injectType: The type of injection (`singleton`, `factory`, or `both`).

     - Returns: The extracted dependency of type `T?`.
     */
    func extractOptional<T>(from injectType: InjectingType) async -> T?
}


public extension AsyncInjector {

    /**
     Extracts a dependency from the injector's state using the `.both` strategy.

     - Returns: The extracted dependency of type `T`.
     */
    func extract<T>() async -> T {
        await extract(from: .both)
    }
}


public actor AsyncDependencyInjector: AsyncInjector {

    // Factories stored as @Sendable (any AsyncInjector) -> Any so they can be retrieved
    // uniformly without knowing the concrete return type at the call site — required for
    // extractOptional<T> when T is Optional<Wrapped>.
    private typealias AnyFactory = @Sendable (any AsyncInjector) -> Any

    private var singletons: [ObjectIdentifier: Any] = [:]
    private var factories: [ObjectIdentifier: AnyFactory] = [:]

    public init() { }

    public func inject<T>(for injectType: InjectingType, typeBuilder builder: @escaping @Sendable (any AsyncInjector) -> T) async {
        let baseType = (T.self as? AnyOptional.Type)?.baseType() ?? T.self
        let key = ObjectIdentifier(baseType)
        let anyBuilder: AnyFactory = { builder($0) }
        switch injectType {
        case .singleton:
            singletons[key] = builder(self)
        case .factory:
            factories[key] = anyBuilder
        case .both:
            singletons[key] = builder(self)
            factories[key] = anyBuilder
        }
    }

    public func eject<T>(type: T.Type, from injectType: InjectingType) async {
        let baseType = (T.self as? AnyOptional.Type)?.baseType() ?? T.self
        let key = ObjectIdentifier(baseType)
        switch injectType {
        case .singleton: singletons.removeValue(forKey: key)
        case .factory:   factories.removeValue(forKey: key)
        case .both:
            singletons.removeValue(forKey: key)
            factories.removeValue(forKey: key)
        }
    }

    public func extractOptional<T>(from injectType: InjectingType) async -> T? {
        // For Optional<Wrapped>, use the Wrapped key so @Injected var x: MyType? resolves
        // a registration made under MyType. Swift's as? handles the promotion automatically.
        let key: ObjectIdentifier
        if let optionalType = T.self as? AnyOptional.Type {
            key = ObjectIdentifier(optionalType.baseType())
        } else {
            key = ObjectIdentifier(T.self)
        }

        switch injectType {
        case .singleton:
            guard let raw = singletons[key] else { return nil }
            return raw as? T
        case .factory:
            guard let factory = factories[key] else { return nil }
            return factory(self) as? T
        case .both:
            if let raw = singletons[key], let value = raw as? T { return value }
            guard let factory = factories[key] else { return nil }
            return factory(self) as? T
        }
    }

    public func extractThrows<T>(from injectType: InjectingType) async throws -> T {
        let key = ObjectIdentifier(T.self)
        switch injectType {
        case .singleton:
            if let value = singletons[key] as? T { return value }
        case .factory:
            if let value = factories[key]?(self) as? T { return value }
        case .both:
            if let value = singletons[key] as? T { return value }
            if let value = factories[key]?(self) as? T { return value }
        }
        throw InjectorError.typeNotFound(message: "Injector: Unable to extract \(T.self) as \(injectType). Make sure it is registered.")
    }

    public func extract<T>(from injectType: InjectingType) async -> T {
        let key = ObjectIdentifier(T.self)
        switch injectType {
        case .singleton:
            if let value = singletons[key] as? T { return value }
        case .factory:
            if let value = factories[key]?(self) as? T { return value }
        case .both:
            if let value = singletons[key] as? T { return value }
            if let value = factories[key]?(self) as? T { return value }
        }
        preconditionFailure("Injector: Unable to extract \(T.self) as \(injectType). Make sure it's registered.")
    }
}
