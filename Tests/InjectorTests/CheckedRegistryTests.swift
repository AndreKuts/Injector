// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import InjectorUI
import Testing

@Suite
struct CheckedRegistryTests {
    private enum Keys {
        static let account = DependencyKey<String>()
        static let owner = DependencyKey<Owner>()
    }

    private struct Owner: Sendable {
        @Injected(Keys.account)
        var account: String
    }

    private struct Accessor: Sendable {
        @Injected(Keys.account)
        var account
    }

    private static func scope(_ account: String) throws -> Resolver {
        let builder = ContainerBuilder()
        try builder.registerScopeInput(Keys.account)
        return try builder.build().makeScope(with: Keys.account, value: account)
    }

    @Test
    func checkedValueExpressionsCannotInheritTheCallersGraph() throws {
        let session = try Self.scope("A")
        var registry = RegistryBuilder()
        let owner = try session.inject {
            #expect(throws: InjectionError.missingContext) { try registry.register(Owner()) }
            #expect(throws: InjectionError.missingContext) { try registry.register(Accessor()) }
            return Owner()
        }
        #expect(try owner.$account.get() == "A")
        let snapshot = registry.build()
        #expect(throws: InjectionError.missingDependency) { try snapshot.extractThrows() as Owner }
        #expect(throws: InjectionError.missingDependency) { try snapshot.extractThrows() as Accessor }
    }

    @Test(arguments: [InjectingType.singleton, .both])
    func eagerFailuresLeaveBothSlotsEmpty(_ strategy: InjectingType) throws {
        var registry = RegistryBuilder()
        #expect(throws: InjectionError.missingContext) {
            try registry.register(for: strategy) { _ in Owner() }
        }
        #expect(throws: InjectionError.missingContext) {
            try registry.register(for: strategy) { _ in Accessor() }
        }
        let snapshot = registry.build()
        for selection in [InjectingType.singleton, .factory] {
            #expect(throws: InjectionError.missingDependency) {
                try snapshot.extractThrows(from: selection) as Owner
            }
            #expect(throws: InjectionError.missingDependency) {
                try snapshot.extractThrows(from: selection) as Accessor
            }
        }
    }

    @Test
    func aLazyInferredBindingFailsBeforeTheAccessorEscapes() throws {
        var registry = RegistryBuilder()
        try registry.register(for: .factory) { _ in Accessor() }
        let snapshot = registry.build()
        #expect(throws: InjectionError.missingContext) { try snapshot.extractThrows() as Accessor }
    }

    @Test
    func aFailedLazyFactoryCannotPoisonTheGraphOrPropertyCache() throws {
        let attempts = RegistryCallCounter()
        var registry = RegistryBuilder()
        try registry.register(for: .factory) { _ -> Owner in
            if attempts.increment() < 3 { return Owner() }
            return try Self.scope("explicit").inject { Owner() }
        }
        let snapshot = registry.build()
        defer { withExtendedLifetime(snapshot) {} }
        let property = Injected<Owner>(using: snapshot)
        let graph = ContainerBuilder()
        try graph.registerScopeInput(Keys.account)
        try graph.register(Keys.owner, lifetime: .scoped) { _ in try property.projectedValue.get() }
        let session = try graph.build().makeScope(with: Keys.account, value: "caller")
        for _ in 0..<2 {
            do {
                _ = try session.resolve(Keys.owner)
                Issue.record("A registry factory published an owner with no graph binding.")
            } catch let error as ResolutionError {
                #expect(error.kind == .factoryFailed)
                #expect(error.underlyingError as? InjectionError == .missingContext)
            }
        }
        #expect(try session.resolve(Keys.owner).$account.get() == "explicit")
        #expect(try session.resolve(Keys.owner).$account.get() == "explicit")
        #expect(try property.projectedValue.get().$account.get() == "explicit")
        #expect(attempts.value == 3)
        #expect(try session.inject { Owner() }.$account.get() == "caller")
    }

    @Test
    func nestedGraphAndRegistryCallsCannotClearAnEarlierBindingFailure() throws {
        var registry = RegistryBuilder()
        try registry.register(42)
        try registry.register(for: .factory) { source -> Int64 in
            _ = Owner()
            let nested = try Self.scope("nested").inject { Accessor() }
            #expect(try nested.account() == "nested")
            let value: Int = try source.extractThrows()
            return Int64(value)
        }
        let snapshot = registry.build()
        let outer = try Self.scope("outer")
        let owner = try outer.inject {
            #expect(throws: InjectionError.missingContext) { try snapshot.extractThrows() as Int64 }
            return Accessor()
        }
        #expect(try owner.account() == "outer")
    }

    @Test
    func explicitFactoryErrorsAndCaughtInnerFailuresStayLocal() throws {
        enum Failure: Error { case offline }
        var registry = RegistryBuilder()
        try registry.register(for: .factory) { _ -> Int in throw Failure.offline }
        try registry.register(for: .factory) { _ in Owner() }
        try registry.register(for: .factory) { source -> String in
            #expect(throws: Failure.offline) { try source.extractThrows() as Int }
            #expect(throws: InjectionError.missingContext) { try source.extractThrows() as Owner }
            return "fallback"
        }
        let snapshot = registry.build()
        let service = try Self.scope("A").inject {
            let result: String = try snapshot.extractThrows()
            #expect(result == "fallback")
            return Owner()
        }
        #expect(try service.$account.get() == "A")
        #expect(throws: InjectionError.missingContext) { try Owner().$account.get() }
    }

    #if compiler(>=6.2)
        @Test
        func immediateTasksCannotInheritOrFailTheRegistryFrame() async throws {
            guard #available(macOS 26, iOS 26, tvOS 26, watchOS 26, macCatalyst 26, visionOS 26, *) else {
                return
            }
            var registry = RegistryBuilder()
            try registry.register(for: .factory) { _ in
                Task.immediate { try Owner().$account.get() }
            }
            let snapshot = registry.build()
            let session = try Self.scope("caller")
            let (child, owner) = try session.inject {
                let task: Task<String, Error> = try snapshot.extractThrows()
                return (task, Owner())
            }
            await #expect(throws: InjectionError.missingContext) { try await child.value }
            #expect(try owner.$account.get() == "caller")
        }
    #endif
}
