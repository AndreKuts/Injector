// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

import Testing

@testable import Injector

@Suite(.serialized)
struct InjectedPropertyWrapperTests {
    private struct MockService: Equatable {}

    private func withRegistry(_ injector: some Injector, _ body: () -> Void) {
        let previous = InjectorRegistry.resolve()
        defer { InjectorRegistry.syncRegistry.replace(with: previous) }
        InjectorRegistry.register(injector)
        body()
    }

    @Test
    func resolvesInjectedValue() {
        final class Consumer {
            @Injected
            var service: MockService
        }

        let injector = DependencyInjector()
        injector.inject(for: .both) { _ in MockService() }
        withRegistry(injector) {
            let instance = Consumer()
            #expect(instance.service == MockService())
        }
    }

    @Test
    func resolvesInjectedOptionalValue() {
        final class Consumer {
            @Injected
            var service: MockService?
        }

        let injector = DependencyInjector()
        injector.inject(for: .both) { _ in MockService() }
        withRegistry(injector) {
            let instance = Consumer()
            #expect(instance.service != nil)
        }
    }

    // MARK: - Nested Optionals

    @Test
    func doubleOptionalWrappedTypeResolvesToBaseType() {
        #expect(ObjectIdentifier(Optional<MockService?>.wrappedType()) == ObjectIdentifier(MockService.self))
    }

    @Test
    func tripleOptionalWrappedTypeResolvesToBaseType() {
        #expect(ObjectIdentifier(Optional<MockService??>.wrappedType()) == ObjectIdentifier(MockService.self))
    }

    @Test
    func resolvesDoubleOptionalInjectedValue() {
        final class Consumer {
            @Injected
            var service: MockService??
        }

        let injector = DependencyInjector()
        injector.inject(for: .both) { _ in MockService() }
        withRegistry(injector) {
            let instance = Consumer()
            let resolved: MockService?? = instance.service
            #expect(resolved == MockService())
        }
    }

    @Test
    func resolvesTripleOptionalInjectedValue() {
        final class Consumer {
            @Injected
            var service: MockService???
        }

        let injector = DependencyInjector()
        injector.inject(for: .both) { _ in MockService() }
        withRegistry(injector) {
            let instance = Consumer()
            let resolved: MockService??? = instance.service
            #expect(resolved == MockService())
        }
    }

    @Test
    func resolvesDoubleOptionalWithSingletonStrategy() {
        final class Consumer {
            @Injected(.singleton)
            var service: MockService??
        }

        let injector = DependencyInjector()
        injector.inject(for: .singleton) { _ in MockService() }
        withRegistry(injector) {
            let instance = Consumer()
            #expect(instance.service == MockService())
        }
    }

    @Test
    func resolvesDoubleOptionalWithFactoryStrategy() {
        final class Consumer {
            @Injected(.factory)
            var service: MockService??
        }

        let injector = DependencyInjector()
        injector.inject(for: .factory) { _ in MockService() }
        withRegistry(injector) {
            let instance = Consumer()
            #expect(instance.service == MockService())
        }
    }

    @Test
    func doubleOptionalIsCachedAfterFirstAccess() {
        final class Consumer {
            @Injected
            var service: MockService??
        }

        var callCount = 0
        let injector = DependencyInjector()
        injector.inject(for: .factory) { _ in
            callCount += 1
            return MockService()
        }
        withRegistry(injector) {
            let instance = Consumer()
            _ = instance.service
            _ = instance.service
            #expect(callCount == 1)
            _ = Consumer().service
            #expect(callCount == 2)
        }
    }

    // MARK: - Lookup by Base Type

    @Test
    func singleOptionalResolvesEquivalentValueToTripleOptional() {
        final class Consumer {
            @Injected
            var single: MockService?
            @Injected
            var triple: MockService???
        }

        let injector = DependencyInjector()
        injector.inject(for: .both) { _ in MockService() }
        withRegistry(injector) {
            let instance = Consumer()
            #expect(instance.single == MockService())
            #expect(instance.triple == instance.single)
        }
    }

    @Test
    func singleOptionalAndTripleOptionalShareSameSingletonInstance() {
        final class MockRef {}

        final class Consumer {
            @Injected
            var single: MockRef?
            @Injected
            var triple: MockRef???
        }

        let shared = MockRef()
        let injector = DependencyInjector()
        injector.inject(for: .singleton) { _ in shared }
        withRegistry(injector) {
            let instance = Consumer()
            #expect(instance.single === shared)
            #expect(instance.triple.flatMap { $0 }.flatMap { $0 } === shared)
        }
    }

    @Test
    func singleOptionalSufficientWhenTripleOptionalDeclared() {
        final class TripleConsumer {
            @Injected
            var service: MockService???
        }

        final class SingleConsumer {
            @Injected
            var service: MockService?
        }

        let injector = DependencyInjector()
        injector.inject(for: .both) { _ in MockService() }
        withRegistry(injector) {
            let triple = TripleConsumer()
            let single = SingleConsumer()

            #expect(single.service == MockService())
            #expect(triple.service == single.service)
        }
    }

    // MARK: - Optional Registrations

    @Test
    func singleOptionalAccessWhenRegisteredAsTripleOptional() {
        final class Consumer {
            @Injected
            var service: MockService?
        }

        let injector = DependencyInjector()
        injector.inject(for: .both) { _ in MockService() as MockService??? }
        withRegistry(injector) {
            let instance = Consumer()
            #expect(instance.service == MockService())
        }
    }

    @Test
    func singleOptionalAccessWhenRegisteredAsDoubleOptional() {
        final class Consumer {
            @Injected
            var service: MockService?
        }

        let injector = DependencyInjector()
        injector.inject(for: .both) { _ in MockService() as MockService?? }
        withRegistry(injector) {
            let instance = Consumer()
            #expect(instance.service == MockService())
        }
    }

    @Test
    func singleOptionalAccessWhenRegisteredAsSingleOptional() {
        final class Consumer {
            @Injected
            var service: MockService?
        }

        let injector = DependencyInjector()
        injector.inject(for: .both) { _ in MockService() as MockService? }
        withRegistry(injector) {
            let instance = Consumer()
            #expect(instance.service == MockService())
        }
    }

    @Test
    func singletonRegisteredAsTripleOptionalPreservesIdentity() {
        final class MockRef {}

        final class Consumer {
            @Injected
            var service: MockRef?
        }

        let shared = MockRef()
        let injector = DependencyInjector()
        injector.inject(for: .singleton) { _ in shared as MockRef??? }
        withRegistry(injector) {
            let instance = Consumer()
            #expect(instance.service === shared)
        }
    }

    @Test
    func factoryRegisteredAsTripleOptionalResolvesViaSingleOptional() {
        final class Consumer {
            @Injected(.factory)
            var service: MockService?
        }

        let injector = DependencyInjector()
        injector.inject(for: .factory) { _ in MockService() as MockService??? }
        withRegistry(injector) {
            let instance = Consumer()
            #expect(instance.service == MockService())
        }
    }

    @Test
    func allOptionalDepthsResolveFromSingleRegistration() {
        final class Consumer {
            @Injected
            var depth1: MockService?
            @Injected
            var depth2: MockService??
            @Injected
            var depth3: MockService???
        }

        let injector = DependencyInjector()
        injector.inject(for: .both) { _ in MockService() }
        withRegistry(injector) {
            let instance = Consumer()
            let v1 = instance.depth1
            let v2 = instance.depth2
            let v3 = instance.depth3

            #expect(v1 == MockService())
            #expect(v2 == v1)
            #expect(v3 == v2)
        }
    }

    // MARK: - Factory Lifetime

    @Test
    func resolvesNonOptionalInjectedFactoryValue() {
        final class Consumer {
            @Injected(.factory)
            var service: MockService
        }

        let injector = DependencyInjector()
        injector.inject(for: .factory) { _ in MockService() }
        withRegistry(injector) {
            let instance = Consumer()
            #expect(instance.service == MockService())
        }
    }

    @Test
    func factoryInjectedPerInstanceIsolation() {
        final class MockRef {}

        final class ConsumerA {
            @Injected(.factory)
            var service: MockRef
        }

        final class ConsumerB {
            @Injected(.factory)
            var service: MockRef
        }

        let injector = DependencyInjector()
        injector.inject(for: .factory) { _ in MockRef() }
        withRegistry(injector) {
            let a = ConsumerA()
            let b = ConsumerB()
            #expect(a.service !== b.service)
        }
    }

    @Test
    func optionalMissCanBeSatisfiedLater() {
        let injector = DependencyInjector()
        var wrapper = Injected<Int??>(using: injector)
        #expect(wrapper.wrappedValue == nil)
        injector.inject(for: .factory) { _ in 7 }
        #expect(wrapper.wrappedValue == 7)
    }

    @Test
    func explicitContainerIsIndependentOfRegistry() {
        let first = DependencyInjector()
        first.inject(for: .singleton) { _ in "A" }
        let second = DependencyInjector()
        second.inject(for: .singleton) { _ in "B" }
        var bound = Injected<String>(using: first)
        withRegistry(second) {
            var global = Injected<String>()
            withExtendedLifetime(first) { #expect(bound.wrappedValue == "A") }
            #expect(global.wrappedValue == "B")
            #expect((InjectorRegistry.resolve() as? DependencyInjector) === second)
            let actor = AsyncDependencyInjector()
            let previous = InjectorRegistry.resolveAsync()
            defer { InjectorRegistry.asyncRegistry.replace(with: previous) }
            InjectorRegistry.register(actor)
            #expect(InjectorRegistry.resolveAsync() === actor)
        }
    }

    @Test
    func releasedBindingNeverFallsBackToGlobalRegistry() {
        let global = DependencyInjector()
        global.inject(for: .singleton) { _ in 9 }
        withRegistry(global) {
            var binding: Injected<Int?>
            do {
                let local = DependencyInjector()
                local.inject(for: .singleton) { _ in 4 }
                binding = Injected(using: local)
            }
            #expect(binding.wrappedValue == nil)
        }
    }

    @Test
    func nestedRegistryOverridesRestoreThePreviousBinding() {
        let original = InjectorRegistry.resolve() as? DependencyInjector
        let first = DependencyInjector()
        let second = DependencyInjector()
        withRegistry(first) {
            withRegistry(second) {
                #expect(InjectorRegistry.resolve() as? DependencyInjector === second)
            }
            #expect(InjectorRegistry.resolve() as? DependencyInjector === first)
        }
        #expect(InjectorRegistry.resolve() as? DependencyInjector === original)
    }

    @Test
    func explicitNilFromAFactoryIsCachedPerProperty() {
        let injector = DependencyInjector()
        var calls = 0
        injector.inject(for: .factory) { _ -> Int? in
            calls += 1
            return calls == 1 ? nil : 7
        }

        withRegistry(injector) {
            var first = Injected<Int?>()
            var second = Injected<Int?>()
            #expect(first.wrappedValue == nil)
            #expect(first.wrappedValue == nil)
            #expect(second.wrappedValue == 7)
            #expect(calls == 2)
        }
    }
}
