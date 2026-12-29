// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import InjectorUI
import Testing

@Suite
struct RegistryBuilderTests {
    private protocol API: Sendable { var id: Int { get } }
    private struct Client: API { let id: Int }
    private enum Failure: Error { case offline }

    @Test
    func snapshotsAndBuilderCopiesKeepIndependentRegistrations() throws {
        var original = RegistryBuilder()
        try original.register(Client(id: 1))
        let first = original.build()
        var copy = original
        try copy.register(Client(id: 2), replacing: true)
        try original.register(Client(id: 3), replacing: true)
        let second = copy.build()
        let third = original.build()
        #expect(first.isFrozen && second.isFrozen && third.isFrozen)
        #expect(try (first.extractThrows() as Client).id == 1)
        #expect(try (second.extractThrows() as Client).id == 2)
        #expect(try (third.extractThrows() as Client).id == 3)
        #expect(DependencyInjector().isFrozen == false)
    }

    @Test
    func duplicateInstanceDoesNotEvaluateItsArgument() throws {
        var builder = RegistryBuilder()
        let calls = RegistryCallCounter()
        try builder.register(17)
        #expect(throws: RegistryError.duplicateRegistration) {
            try builder.register(calls.increment())
        }
        #expect(calls.value == 0)
        #expect(try builder.build().extractThrows() as Int == 17)
    }

    @Test(arguments: [InjectingType.singleton, .factory])
    func duplicateBothRejectsTheEntireUpdateBeforeInvokingTheFactory(_ existing: InjectingType) throws {
        var builder = RegistryBuilder()
        let calls = RegistryCallCounter()
        try builder.register(for: existing) { _ in 17 }
        #expect(throws: RegistryError.duplicateRegistration) {
            try builder.register(for: .both) { _ in calls.increment() }
        }
        #expect(calls.value == 0)
        let registry = builder.build()
        #expect(try registry.extractThrows(from: existing) as Int == 17)
        let missing: InjectingType = existing == .singleton ? .factory : .singleton
        #expect(throws: InjectionError.missingDependency) {
            try registry.extractThrows(from: missing) as Int
        }
    }

    @Test
    func independentSlotsCanBeRegisteredAndReplacedSeparately() throws {
        var builder = RegistryBuilder()
        try builder.register(for: .factory) { _ in 1 }
        try builder.register(2)
        #expect(throws: RegistryError.duplicateRegistration) {
            try builder.register(for: .factory) { _ in 3 }
        }
        try builder.register(for: .factory, replacing: true) { _ in 4 }
        let first = builder.build()
        #expect(try first.extractThrows() as Int == 2)
        #expect(try first.extractThrows(from: .factory) as Int == 4)
        try builder.register(5, replacing: true)
        let second = builder.build()
        #expect(try second.extractThrows(from: .singleton) as Int == 5)
        #expect(try second.extractThrows(from: .factory) as Int == 4)
    }

    @Test
    func bothBuildsOnceEagerlyAndRunsAgainOnlyForFactoryLookups() throws {
        let calls = RegistryCallCounter()
        var builder = RegistryBuilder()
        try builder.register(for: .both) { _ in calls.increment() }
        #expect(calls.value == 1)
        let first = builder.build()
        let second = builder.build()
        #expect(try first.extractThrows() as Int == 1)
        #expect(try second.extractThrows(from: .singleton) as Int == 1)
        #expect(try first.extractThrows(from: .factory) as Int == 2)
        #expect(try second.extractThrows(from: .factory) as Int == 3)
        #expect(calls.value == 3)
    }

    @Test
    func failedReplacementPreservesBothSlots() throws {
        var builder = RegistryBuilder()
        try builder.register(10)
        try builder.register(for: .factory) { _ in 11 }
        #expect(throws: Failure.offline) {
            try builder.register(for: .both, replacing: true) { _ -> Int in throw Failure.offline }
        }
        #expect(throws: InjectionError.invalidValue) {
            try builder.register(for: .both, replacing: true) { _ -> Int?? in .some(nil) }
        }
        let registry = builder.build()
        #expect(try registry.extractThrows(from: .singleton) as Int == 10)
        #expect(try registry.extractThrows(from: .factory) as Int == 11)
        try builder.register(for: .both, replacing: true) { _ in 12 }
        let next = builder.build()
        #expect(try next.extractThrows(from: .singleton) as Int == 12)
        #expect(try next.extractThrows(from: .factory) as Int == 12)
    }

    @Test
    func optionalLayersUseTheSameKeyAndOnlyFactoriesCanSupplyNil() throws {
        var builder = RegistryBuilder()
        #expect(throws: InjectionError.invalidValue) { try builder.register(Int?.none) }
        try builder.register(7 as Int??)
        #expect(throws: RegistryError.duplicateRegistration) { try builder.register(8) }
        try builder.register(for: .factory) { _ -> Int? in nil }
        let registry = builder.build()
        let nested: Int??? = try registry.extractThrows()
        #expect(nested == 7)
        let missing: Int? = try registry.extractThrows(from: .factory)
        #expect(missing == nil)
        #expect(throws: InjectionError.invalidValue) { try registry.extractThrows(from: .factory) as Int }
    }

    @Test
    func declaredProtocolAndConcreteTypeAreIndependent() throws {
        var builder = RegistryBuilder()
        try builder.register(Client(id: 1))
        try builder.register(Client(id: 2), as: (any API).self)
        #expect(throws: RegistryError.duplicateRegistration) {
            try builder.register(for: .singleton) { _ -> any API in Client(id: 3) }
        }
        try builder.register(Client(id: 4), as: (any API).self, replacing: true)
        let registry = builder.build()
        let api: any API = try registry.extractThrows()
        let concrete: Client = try registry.extractThrows()
        #expect(api.id == 4)
        #expect(concrete.id == 1)
    }

    @Test
    func eagerFactoriesReadPriorEntriesAndLazyFactoriesUseTheirOwnSnapshot() throws {
        var builder = RegistryBuilder()
        try builder.register(1)
        try builder.register(for: .singleton) { source in
            #expect(source.isFrozen)
            return Client(id: try source.extractThrows())
        }
        try builder.register(for: .factory) { source in
            #expect(source.isFrozen)
            let client: Client = try source.extractThrows()
            let current: Int = try source.extractThrows()
            return [client.id, current]
        }
        let earlier = builder.build()
        try builder.register(2, replacing: true)
        let later = builder.build()
        #expect(try earlier.extractThrows() as [Int] == [1, 1])
        #expect(try later.extractThrows() as [Int] == [1, 2])
    }

    @Test
    func failedLazyResolutionRetriesBeforeCachingTheFirstSuccess() throws {
        var builder = RegistryBuilder()
        let calls = RegistryCallCounter()
        try builder.register(for: .factory) { _ -> Int in
            if calls.increment() == 1 { throw Failure.offline }
            return calls.value
        }
        let registry = builder.build()
        let property = Injected<Int>(using: registry)
        #expect(throws: Failure.offline) { try property.projectedValue.get() }
        #expect(try property.projectedValue.get() == 2)
        #expect(property.wrappedValue == 2)
        #expect(try registry.extractThrows() as Int == 3)
        #expect(property.wrappedValue == 2)
    }

    @Test
    func cyclesThrowAndUnwindBeforeTheNextAttempt() throws {
        var builder = RegistryBuilder()
        let calls = RegistryCallCounter()
        try builder.register(for: .factory) { source -> Int in
            if calls.increment() > 1 { return 42 }
            let text: String = try source.extractThrows()
            return text.count
        }
        try builder.register(for: .factory) { source in String(try source.extractThrows() as Int) }
        let registry = builder.build()
        #expect(throws: InjectionError.circularDependency) { try registry.extractThrows() as Int }
        #expect(try registry.extractThrows() as String == "42")
    }

    @Test
    func depthLimitIsSharedByDistinctSnapshotsAndResetsAfterFailure() throws {
        @Sendable
        func resolve(_ count: Int) throws -> Int {
            guard count > 0 else { return 0 }
            var builder = RegistryBuilder()
            try builder.register(for: .factory) { _ in try resolve(count - 1) + 1 }
            return try builder.build().extractThrows()
        }

        let limit = Resolver.maximumFactoryDepth
        #expect(try resolve(limit) == limit)
        #expect(throws: InjectionError.depthLimitExceeded) { try resolve(limit + 1) }
        #expect(try resolve(limit) == limit)
    }
}
