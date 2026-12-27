// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import Testing

@Suite
struct RegistrationRegressionTests {
    private class Base {}
    private final class Sub: Base {}

    @Test
    func registeringASubclassAsItsBaseNeverCreatesASubclassRegistration() throws {
        let base = DependencyKey<Base>()
        let subtype = DependencyKey<Sub>()
        let builder = ContainerBuilder()
        let object = Sub()
        try builder.register(base, instance: object)
        let first = builder.build()
        #expect(try first.resolve(base) === object)
        #expect(try first.resolveIfPresent(subtype) == nil)
        try builder.register(subtype, lifetime: .singleton) { _ in Sub() }
        let second = builder.build()
        #expect(try second.resolve(base) === object)
        #expect(try second.resolve(subtype) !== object)
    }

    @Test
    func rejectedDuplicateNeverInvokesNewFactoryOrReplacesExistingRegistration() throws {
        let key = DependencyKey<Sub>()
        let builder = ContainerBuilder()
        var calls = 0
        try builder.register(key, lifetime: .singleton, file: "Module", line: 12) { _ in Sub() }
        do {
            try builder.register(key) { _ in
                calls += 1
                return Sub()
            }
            Issue.record("Expected a duplicate.")
        } catch let error as ResolutionError {
            #expect(error.kind == .duplicateRegistration)
            #expect(error.file == "Module" && error.line == 12)
        }
        let graph = builder.build()
        let first = try graph.resolve(key)
        #expect(try first === graph.resolve(key))
        #expect(calls == 0)
    }

    @Test
    func preservesDynamicTypeInAnErasedRegistration() throws {
        let key = DependencyKey<Any>()
        let builder = ContainerBuilder()
        let boxed: Any = Optional(42) as Any
        try builder.register(key, instance: boxed)
        let result = try builder.build().resolve(key)
        #expect(ObjectIdentifier(type(of: result)) == ObjectIdentifier(type(of: boxed)))
    }

    @Test(arguments: [Lifetime.singleton, .scoped])
    func boxedNilSurvivesNestedOptionalAndCache(_ lifetime: Lifetime) throws {
        let key = DependencyKey<Any??>()
        let builder = ContainerBuilder()
        let boxed: Any = Optional<Int>.none as Any
        var calls = 0
        try builder.register(key, lifetime: lifetime) { _ in
            calls += 1
            return .some(.some(boxed))
        }
        let graph = builder.build()
        for _ in 0..<2 {
            let result = try graph.resolve(key)
            guard case .some(.some(let payload)) = result else {
                Issue.record("Optional erasure stripped a layer.")
                return
            }
            #expect(ObjectIdentifier(type(of: payload)) == ObjectIdentifier(Int?.self))
        }
        #expect(calls == 1)
    }

    @Test
    func registrationPreservesOptionalConformingToProtocol() throws {
        let key = DependencyKey<any OptionalService>()
        let wrapped = DependencyKey<(any OptionalService)?>()
        let builder = ContainerBuilder()

        func erase<T: OptionalService>(_ value: T) -> any OptionalService { value }
        let value = erase(Optional<Int>.none)
        try builder.register(key, instance: value)
        try builder.register(wrapped, instance: .some(value))
        let graph = builder.build()
        #expect(try graph.resolve(key).isMissing)
        #expect(try graph.resolve(wrapped)?.isMissing == true)
    }
}

private protocol OptionalService {
    var isMissing: Bool { get }
}

extension Optional: OptionalService {
    fileprivate var isMissing: Bool { self == nil }
}
