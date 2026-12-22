// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import Testing

@Suite
struct RegistrationRegressionTests {
    @Test
    func replacementIsANewFactoryEvenForTheSameType() {
        let container = DependencyInjector()
        container.inject(for: .factory) { resolver -> Int in
            resolver.inject(for: .factory) { _ in 42 }
            do {
                return try resolver.extractThrows(from: .factory)
            } catch {
                Issue.record(error)
                return -1
            }
        }
        let first: Int = container.extract()
        let second: Int = container.extract()
        #expect(first == 42)
        #expect(second == 42)
    }

    private final class Owner {
        @Injected
        var number: Int

        init(_ container: any Injector) { _number = Injected(using: container) }
    }

    @Test(arguments: [true, false])
    func boundPropertyDoesNotKeepSingletonOwnerAlive(readBeforeRelease: Bool) {
        weak var weakContainer: DependencyInjector?
        weak var weakOwner: Owner?
        do {
            let container = DependencyInjector()
            container.inject(for: .singleton) { _ in 42 }
            container.inject(for: .singleton) { Owner($0) }
            let owner: Owner = container.extract()
            if readBeforeRelease { #expect(owner.number == 42) }
            weakContainer = container
            weakOwner = owner
        }
        #expect(weakContainer == nil)
        #expect(weakOwner == nil)
    }

    private class Base {}
    private final class Sub: Base {}

    @Test
    func rejectsInconsistentMetatypeBeforeFactoryRuns() throws {
        let key: Base.Type = Sub.self
        let builder = ContainerBuilder()
        var calls = 0
        try builder.register(Sub.self, lifetime: .singleton) { _ in Sub() }
        do {
            try builder.register(key, lifetime: .singleton, replacing: true, file: "Module", line: 12) {
                _ -> Base in
                calls += 1
                return Base()
            }
            Issue.record("Expected a registration error.")
        } catch let error as ResolutionError {
            #expect(error.kind == .invalidMetatype)
            #expect(error.expectedType == String(reflecting: Base.self))
            #expect(error.actualType == String(reflecting: Sub.self))
            #expect(error.description.contains("expected"))
            #expect(error.description.contains("got"))
            #expect(error.path == ["Sub"])
            #expect(error.file == "Module" && error.line == 12)
        }
        let graph = builder.build()
        let first = try graph.resolve(key)
        let second = try graph.resolve(Sub.self)
        #expect(first === second)
        #expect(calls == 0)
    }

    @Test
    func instanceCannotBeRegisteredUnderANarrowerMetatype() throws {
        let builder = ContainerBuilder()
        let key: Base.Type = Sub.self
        #expect(throws: ResolutionError.self) {
            try builder.register(key, instance: Base())
        }
        #expect(try builder.build().resolveIfPresent(Sub.self) == nil)
    }

    @Test
    func preservesDynamicTypeInAnErasedRegistration() throws {
        let builder = ContainerBuilder()
        let boxed: Any = Optional(42) as Any
        try builder.register(Any.self, instance: boxed)
        let result = try builder.build().resolve(Any.self)
        #expect(ObjectIdentifier(type(of: result)) == ObjectIdentifier(type(of: boxed)))
    }

    @Test
    func cachedPropertyOutlivesContainer() {
        var owner: Owner
        do {
            let container = DependencyInjector()
            container.inject(for: .singleton) { _ in 7 }
            owner = Owner(container)
            withExtendedLifetime(container) { #expect(owner.number == 7) }
        }
        #expect(owner.number == 7)
    }

    @Test
    func boxedNilSurvivesNestedOptionalAndCache() throws {
        let builder = ContainerBuilder()
        let boxed: Any = Optional<Int>.none as Any
        try builder.register(Any??.self, lifetime: .singleton) { _ in .some(.some(boxed)) }
        let graph = builder.build()
        for _ in 0..<2 {
            let result = try graph.resolve(Any.self)
            #expect(ObjectIdentifier(type(of: result)) == ObjectIdentifier(Int?.self))
        }
    }

    @Test
    func legacyContainersKeepBoxedOptionals() async throws {
        let container = DependencyInjector()
        container.inject(for: .both) { _ -> Any in Optional<Int>.none as Any }
        for strategy: InjectingType in [.factory, .singleton] {
            let sync: Any = try container.extractThrows(from: strategy)
            #expect(ObjectIdentifier(type(of: sync)) == ObjectIdentifier(Int?.self))
        }

        // Inspect Any on the actor that owns it.
        func check(_ actor: isolated AsyncDependencyInjector) async throws {
            await actor.inject(for: .both) { _ -> Any in Optional(7) as Any }
            for strategy: InjectingType in [.factory, .singleton] {
                let other: Any = try await actor.extractThrows(from: strategy)
                #expect(ObjectIdentifier(type(of: other)) == ObjectIdentifier(Int?.self))
            }
        }
        try await check(AsyncDependencyInjector())
    }

    @Test
    func registrationPreservesOptionalConformingToProtocol() throws {
        let builder = ContainerBuilder()

        func erase<T: OptionalService>(_ value: T) -> any OptionalService { value }
        let value = erase(Optional<Int>.none)
        try builder.register((any OptionalService).self, instance: value)
        let resolved = try builder.build().resolve((any OptionalService).self)
        #expect(resolved.isMissing)
        let wrapped = try builder.build().resolve((any OptionalService)?.self)
        #expect(wrapped?.isMissing == true)
    }

    // A conformer from a client module can have value semantics.
    private struct ValueInjector: Injector {
        let storage = DependencyInjector()

        func inject<T>(for strategy: InjectingType, typeBuilder builder: @escaping (any Injector) -> T) {
            storage.inject(for: strategy, typeBuilder: builder)
        }

        func eject<T>(type: T.Type, from strategy: InjectingType) {
            storage.eject(type: type, from: strategy)
        }

        func extract<T>(from strategy: InjectingType) -> T { storage.extract(from: strategy) }
        func extractThrows<T>(from strategy: InjectingType) throws -> T {
            try storage.extractThrows(from: strategy)
        }

        func extractOptional<T>(from strategy: InjectingType) -> T? {
            storage.extractOptional(from: strategy)
        }
    }

    @Test
    func wrapperRetainsValueTypeBinding() {
        func makeOwner() -> Owner {
            let container = ValueInjector()
            container.inject(for: .singleton) { _ in 8 }
            return Owner(container)
        }
        #expect(makeOwner().number == 8)
    }
}

private protocol OptionalService {
    var isMissing: Bool { get }
}

extension Optional: OptionalService {
    fileprivate var isMissing: Bool { self == nil }
}
