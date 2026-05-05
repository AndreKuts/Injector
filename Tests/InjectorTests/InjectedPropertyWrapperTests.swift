//
//  InjectedPropertyWrapperTests.swift
//  Injector
//
//  Created by Andrew Kuts
//

import Testing
@testable import Injector

@Suite(.serialized)
struct InjectedPropertyWrapperTests {

    struct MockService: Equatable {}

    @Test
    func resolvesInjectedValue() {

        class TestStruct {
            @Injected var service: MockService
        }

        let injector = DependencyInjector()
        injector.inject(for: .both) { _ in MockService() }
        InjectorRegistry.register(injector)

        let instance = TestStruct()
        #expect(instance.service == MockService())
    }

    @Test
    func resolvesInjectedOptionalValue() {

        class TestStruct {
            @Injected var service: MockService?
        }

        let injector = DependencyInjector()
        injector.inject(for: .both) { _ in MockService() }
        InjectorRegistry.register(injector)

        let instance = TestStruct()
        #expect(instance.service != nil, "The `service` should be resolved correctly")
    }

    // MARK: - Multiple layers of Optional

    @Test
    func doubleOptionalWrappedTypeResolvesToBaseType() {
        #expect(Optional<MockService?>.wrappedType() == MockService.self)
    }

    @Test
    func tripleOptionalWrappedTypeResolvesToBaseType() {
        #expect(Optional<MockService??>.wrappedType() == MockService.self)
    }

    @Test
    func resolvesDoubleOptionalInjectedValue() {

        class TestStruct {
            @Injected var service: MockService??
        }

        let injector = DependencyInjector()
        injector.inject(for: .both) { _ in MockService() }
        InjectorRegistry.register(injector)

        let instance = TestStruct()
        let resolved: MockService?? = instance.service
        #expect(resolved != nil, "Outer optional should not be nil")
        #expect(resolved! != nil, "Inner optional should not be nil")
        #expect(resolved!! == MockService())
    }

    @Test
    func resolvesTripleOptionalInjectedValue() {

        class TestStruct {
            @Injected var service: MockService???
        }

        let injector = DependencyInjector()
        injector.inject(for: .both) { _ in MockService() }
        InjectorRegistry.register(injector)

        let instance = TestStruct()
        let resolved: MockService??? = instance.service
        #expect(resolved != nil, "Outermost optional should not be nil")
        #expect(resolved! != nil, "Middle optional should not be nil")
        #expect(resolved!! != nil, "Inner optional should not be nil")
        #expect(resolved!!! == MockService())
    }

    @Test
    func resolvesDoubleOptionalWithSingletonStrategy() {

        class TestStruct {
            @Injected(.singleton) var service: MockService??
        }

        let injector = DependencyInjector()
        injector.inject(for: .singleton) { _ in MockService() }
        InjectorRegistry.register(injector)

        let instance = TestStruct()
        #expect(instance.service != nil)
        #expect(instance.service! != nil)
        #expect(instance.service!! == MockService())
    }

    @Test
    func resolvesDoubleOptionalWithFactoryStrategy() {

        class TestStruct {
            @Injected(.factory) var service: MockService??
        }

        let injector = DependencyInjector()
        injector.inject(for: .factory) { _ in MockService() }
        InjectorRegistry.register(injector)

        let instance = TestStruct()
        #expect(instance.service != nil)
        #expect(instance.service! != nil)
        #expect(instance.service!! == MockService())
    }

    @Test
    func doubleOptionalIsCachedAfterFirstAccess() {

        class TestStruct {
            @Injected var service: MockService??
        }

        var callCount = 0
        let injector = DependencyInjector()
        injector.inject(for: .both) { _ in
            callCount += 1
            return MockService()
        }
        InjectorRegistry.register(injector)

        let instance = TestStruct()
        _ = instance.service
        _ = instance.service
        // Singleton is built once at registration; factory is called per-extract.
        // With .both, singleton is used after registration — callCount stays at 1.
        #expect(callCount == 1)
    }

    // MARK: - Optional depth transparency

    // Registration is always keyed by the base type; wrappedType() strips every layer
    // of Optional at lookup time. So MockService?, MockService??, MockService??? in an
    // @Injected declaration all resolve the same registered MockService entry.

    @Test
    func singleOptionalResolvesEquivalentValueToTripleOptional() {

        class TestStruct {
            @Injected var single: MockService?
            @Injected var triple: MockService???
        }

        let injector = DependencyInjector()
        injector.inject(for: .both) { _ in MockService() }
        InjectorRegistry.register(injector)

        let instance = TestStruct()
        #expect(instance.single == instance.triple!!!)
    }

    @Test
    func singleOptionalAndTripleOptionalShareSameSingletonInstance() {

        class MockRef: Equatable {
            static func == (lhs: MockRef, rhs: MockRef) -> Bool { lhs === rhs }
        }

        class TestStruct {
            @Injected var single: MockRef?
            @Injected var triple: MockRef???
        }

        let shared = MockRef()
        let injector = DependencyInjector()
        injector.inject(for: .singleton) { _ in shared }
        InjectorRegistry.register(injector)

        let instance = TestStruct()
        #expect(instance.single === instance.triple!!!)
    }

    @Test
    func singleOptionalSufficientWhenTripleOptionalDeclared() {

        class TripleConsumer {
            @Injected var service: MockService???
        }

        class SingleConsumer {
            @Injected var service: MockService?
        }

        let injector = DependencyInjector()
        injector.inject(for: .both) { _ in MockService() }
        InjectorRegistry.register(injector)

        let triple = TripleConsumer()
        let single = SingleConsumer()

        #expect(triple.service != nil)
        #expect(triple.service! != nil)
        #expect(triple.service!! != nil)
        #expect(single.service != nil)
        #expect(triple.service!!! == single.service!)
    }

    // MARK: - Optional-typed registration

    // Registration with any optional depth (T???) normalises to the base key (T.self)
    // so @Injected var service: T? always finds it regardless of how it was registered.

    @Test
    func singleOptionalAccessWhenRegisteredAsTripleOptional() {

        class TestStruct {
            @Injected var service: MockService?
        }

        let injector = DependencyInjector()
        injector.inject(for: .both) { _ in MockService() as MockService??? }
        InjectorRegistry.register(injector)

        let instance = TestStruct()
        #expect(instance.service != nil)
        #expect(instance.service! == MockService())
    }

    @Test
    func singleOptionalAccessWhenRegisteredAsDoubleOptional() {

        class TestStruct {
            @Injected var service: MockService?
        }

        let injector = DependencyInjector()
        injector.inject(for: .both) { _ in MockService() as MockService?? }
        InjectorRegistry.register(injector)

        let instance = TestStruct()
        #expect(instance.service != nil)
        #expect(instance.service! == MockService())
    }

    @Test
    func singleOptionalAccessWhenRegisteredAsSingleOptional() {

        class TestStruct {
            @Injected var service: MockService?
        }

        let injector = DependencyInjector()
        injector.inject(for: .both) { _ in MockService() as MockService? }
        InjectorRegistry.register(injector)

        let instance = TestStruct()
        #expect(instance.service != nil)
        #expect(instance.service! == MockService())
    }

    @Test
    func singletonRegisteredAsTripleOptionalPreservesIdentity() {

        class MockRef: Equatable {
            static func == (lhs: MockRef, rhs: MockRef) -> Bool { lhs === rhs }
        }

        class TestStruct {
            @Injected var service: MockRef?
        }

        let shared = MockRef()
        let injector = DependencyInjector()
        injector.inject(for: .singleton) { _ in shared as MockRef??? }
        InjectorRegistry.register(injector)

        let instance = TestStruct()
        #expect(instance.service === shared)
    }

    @Test
    func factoryRegisteredAsTripleOptionalResolvesViaSingleOptional() {

        class TestStruct {
            @Injected(.factory) var service: MockService?
        }

        let injector = DependencyInjector()
        injector.inject(for: .factory) { _ in MockService() as MockService??? }
        InjectorRegistry.register(injector)

        let instance = TestStruct()
        #expect(instance.service != nil)
        #expect(instance.service! == MockService())
    }

    @Test
    func allOptionalDepthsResolveFromSingleRegistration() {

        class TestStruct {
            @Injected var depth1: MockService?
            @Injected var depth2: MockService??
            @Injected var depth3: MockService???
        }

        let injector = DependencyInjector()
        injector.inject(for: .both) { _ in MockService() }
        InjectorRegistry.register(injector)

        let instance = TestStruct()
        let v1 = instance.depth1
        let v2 = instance.depth2
        let v3 = instance.depth3

        #expect(v1 != nil)
        #expect(v2 != nil && v2! != nil)
        #expect(v3 != nil && v3! != nil && v3!! != nil)
        #expect(v1! == v2!! && v2!! == v3!!!)
    }

    // MARK: - Factory strategy

    @Test
    func resolvesNonOptionalInjectedFactoryValue() {

        class TestStruct {
            @Injected(.factory) var service: MockService
        }

        let injector = DependencyInjector()
        injector.inject(for: .factory) { _ in MockService() }
        InjectorRegistry.register(injector)

        let instance = TestStruct()
        #expect(instance.service == MockService())
    }

    @Test
    func factoryInjectedPerInstanceIsolation() {

        class MockRef {}

        class ConsumerA {
            @Injected(.factory) var service: MockRef
        }

        class ConsumerB {
            @Injected(.factory) var service: MockRef
        }

        let injector = DependencyInjector()
        injector.inject(for: .factory) { _ in MockRef() }
        InjectorRegistry.register(injector)

        let a = ConsumerA()
        let b = ConsumerB()
        #expect(a.service !== b.service, "Factory produces a distinct instance per resolution")
    }
}
