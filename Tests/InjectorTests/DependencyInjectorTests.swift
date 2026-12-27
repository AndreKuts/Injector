// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Foundation
import Injector
import InjectorUI
import Testing

// Registry factories are synchronous and can run on different threads.
final class RegistryCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    @discardableResult
    func increment() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }
}

@Suite
struct DependencyInjectorTests {
    private final class Service: Sendable {}
    private enum Failure: Error { case stopped }
    private protocol API: Sendable { var value: String { get } }
    private struct Client: API { let value: String }

    @Test
    func lifetimeSelectionAndRemovalAreIndependent() throws {
        let dependencies = DependencyInjector()
        dependencies.inject(for: .both) { _ in Service() }
        let shared: Service = dependencies.extract()
        let first: Service = try dependencies.extractThrows(from: .factory)
        let second: Service = try dependencies.extractThrows(from: .factory)
        #expect(first !== second && first !== shared)
        let original: Service = dependencies.extract(from: .singleton)
        #expect(original === shared)

        dependencies.eject(type: Service?.self, from: .singleton)
        let absent: Service? = dependencies.extractOptional(from: .singleton)
        #expect(absent == nil)
        let fresh: Service = dependencies.extract()
        #expect(fresh !== shared)
        dependencies.inject(for: .singleton) { _ in shared }
        dependencies.eject(type: Service.self, from: .factory)
        #expect(dependencies.extractOptional(from: .factory) as Service? == nil)
        #expect(dependencies.extract() as Service === shared)
        dependencies.eject(type: Service.self)
        dependencies.eject(type: Service.self)
        #expect(dependencies.extract() as Service? == nil)
    }

    @Test
    func declaredProtocolAndConcreteTypeUseSeparateRegistrations() throws {
        let dependencies = DependencyInjector()
        dependencies.inject { _ in Client(value: "Concrete") }
        dependencies.inject { _ -> any API in Client(value: "Protocol") }
        try dependencies.inject(for: .factory) { source -> String in
            let api: any API = try source.extractThrows()
            return api.value
        }
        let result: String = try dependencies.extractThrows()
        let concrete: Client = dependencies.extract()
        #expect(result == "Protocol")
        #expect(concrete.value == "Concrete")
    }

    @Test
    func failedReplacementAndFailedLookupAreRetryable() throws {
        let dependencies = DependencyInjector()
        dependencies.inject { _ in 7 }
        #expect(throws: Failure.stopped) {
            try dependencies.inject(for: .both) { _ -> Int in throw Failure.stopped }
        }
        #expect(try dependencies.extractThrows() as Int == 7)
        let calls = RegistryCallCounter()
        try dependencies.inject(for: .factory) { _ -> String in
            if calls.increment() == 1 { throw Failure.stopped }
            return "OK"
        }
        let property = Injector<String>(using: dependencies)
        #expect(throws: Failure.stopped) { try property.projectedValue.get() }
        #expect(property.wrappedValue == "OK")
        #expect(try property.projectedValue.get() == "OK")
        #expect(calls.value == 2)
    }

    @Test
    func recursiveFactoriesThrowAndUnwind() throws {
        let dependencies = DependencyInjector()
        try dependencies.inject(for: .factory) { source -> Int in
            let text: String = try source.extractThrows()
            return text.count
        }
        try dependencies.inject(for: .factory) { source -> String in
            String(try source.extractThrows() as Int)
        }
        #expect(throws: InjectionError.circularDependency) { try dependencies.extractThrows() as Int }
        dependencies.inject { _ in "hello" }
        #expect(try dependencies.extractThrows() as Int == 5)
    }

    @Test
    func deepChainsStopEvenWhenTheFactoryChangesInjectors() throws {
        @Sendable
        func make() throws -> Int {
            let next = DependencyInjector()
            try next.inject(for: .factory) { _ in try make() }
            return try next.extractThrows()
        }
        #expect(throws: InjectionError.depthLimitExceeded) { try make() }
        let next = DependencyInjector()
        next.inject(for: .factory) { _ in 1 }
        #expect(try next.extractThrows() as Int == 1)
    }

    @Test(arguments: [false, true])
    func graphAndRegistryFactoriesShareOneDepthLimit(registryFirst: Bool) throws {
        @Sendable
        func resolve(_ remaining: Int, registry: Bool) throws -> Int {
            guard remaining > 0 else { return 0 }
            if registry {
                let injector = DependencyInjector()
                try injector.inject(for: .factory) { _ in
                    try resolve(remaining - 1, registry: false) + 1
                }
                return try injector.extractThrows()
            }
            let key = DependencyKey<Int>()
            let builder = ContainerBuilder()
            try builder.register(key) { _ in
                try resolve(remaining - 1, registry: true) + 1
            }
            return try builder.build().resolve(key)
        }

        let limit = Resolver.maximumFactoryDepth
        #expect(try resolve(limit, registry: registryFirst) == limit)
        do {
            _ = try resolve(limit + 1, registry: registryFirst)
            Issue.record("A mixed chain exceeded the thread's factory depth limit.")
        } catch let error as ResolutionError {
            if registryFirst {
                // The preceding graph factory wraps the registry's failure.
                #expect(error.kind == .factoryFailed)
                #expect(error.underlyingError as? InjectionError == .depthLimitExceeded)
            } else {
                #expect(error.kind == .depthLimitExceeded)
            }
        }
        #expect(try resolve(limit, registry: registryFirst) == limit)
    }

    @Test
    func optionalLayersPreserveAnExplicitNilAndBoxedPayloads() throws {
        let dependencies = DependencyInjector()
        dependencies.inject { _ -> Int?? in 12 }
        #expect(try dependencies.extractThrows() as Int == 12)
        let nested: Int??? = try dependencies.extractThrows()
        #expect(nested == 12)
        dependencies.inject(for: .factory) { _ -> Int? in nil }
        #expect(throws: InjectionError.invalidValue) {
            try dependencies.extractThrows(from: .factory) as Int
        }
        let empty: Int? = try dependencies.extractThrows(from: .factory)
        #expect(empty == nil)
        dependencies.inject { _ -> any Sendable in Optional<Int>.none as any Sendable }
        let boxed: (any Sendable)? = try dependencies.extractThrows()
        #expect(boxed != nil)
    }
}
