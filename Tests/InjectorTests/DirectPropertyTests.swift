// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import InjectorUI
import Testing

@Suite
struct DirectPropertyTests {
    private final class Account: Sendable {
        let id: String
        init(_ id: String) { self.id = id }
    }

    private enum Keys {
        static let account = DependencyKey<Account>("account")
        static let other = DependencyKey<Account>("account")
    }

    private struct Service: Sendable {
        @Injected(Keys.account)
        private var account: Account

        var id: String { account.id }
        func checked() throws -> Account { try $account.get() }
    }

    @Test(arguments: [Lifetime.scoped, .singleton])
    func aFailedNestedBindingNeverPoisonsACache(_ lifetime: Lifetime) throws {
        enum Failure: Error { case unavailable }
        let service = DependencyKey<Service>("service")
        let builder = ContainerBuilder()
        var attempts = 0
        try builder.register(Keys.account) { _ in
            attempts += 1
            if attempts == 1 { throw Failure.unavailable }
            return Account("ready")
        }
        var builds = 0
        try builder.register(service, lifetime: lifetime) { _ in
            builds += 1
            return Service()
        }
        let root = builder.build()
        do {
            _ = try root.resolve(service)
            Issue.record("The service was returned despite a failed property.")
        } catch let error as ResolutionError {
            #expect(error.kind == .factoryFailed)
            #expect(error.underlyingError as? Failure == .unavailable)
            #expect(error.steps.compactMap(\.label) == ["service", "account"])
        }
        let valid = try root.resolve(service)
        #expect(valid.id == "ready")
        #expect(try root.resolve(service).checked() === valid.checked())
        #expect(attempts == 2 && builds == 2)
    }

    @Test
    func nestedFactoriesUseTheirOwnScopeAndRestoreTheCaller() throws {
        let service = DependencyKey<Service>()
        let singleton = DependencyKey<Service>("singleton")
        let builder = ContainerBuilder()
        try builder.registerScopeInput(Keys.account)
        try builder.register(service, lifetime: .scoped) { _ in Service() }
        try builder.register(singleton, lifetime: .singleton) { _ in Service() }
        let root = builder.build()
        let a = try root.makeScope(with: Keys.account, value: Account("A"))
        let b = try root.makeScope(with: Keys.account, value: Account("B"))
        let owner = try a.inject {
            #expect(try b.resolve(service).id == "B")
            do {
                _ = try b.resolve(singleton)
                Issue.record("A singleton inherited an account.")
            } catch let error as ResolutionError {
                #expect(error.kind == .scopeViolation)
            }
            return Service()
        }
        #expect(owner.id == "A")
        #expect(try a.resolve(service).id == "A")
        #expect(try b.resolve(service).id == "B")
    }

    @Test
    func cyclicPropertyResolutionUnwindsWithoutPublishingAPartialValue() throws {
        let service = DependencyKey<Service>()
        let builder = ContainerBuilder()
        try builder.register(service, lifetime: .scoped) { _ in Service() }
        try builder.register(Keys.account) { resolver in
            try resolver.resolve(service).checked()
        }
        let graph = builder.build()
        for _ in 0..<2 {
            do {
                _ = try graph.resolve(service)
                Issue.record("The cyclic service was cached.")
            } catch let error as ResolutionError {
                #expect(error.kind == .circularDependency)
                #expect(error.steps.map(\.id) == [1, 2, 1])
            }
        }
    }

    @Test
    func reentryBindsEachLoginOnceAndOnlyTheValueTravelsToDetachedTasks() async throws {
        let builder = ContainerBuilder()
        try builder.registerScopeInput(Keys.account)
        let root = builder.build()
        let accounts = [Account("A"), Account("B"), Account("A")]
        var retained: [Service] = []
        for account in accounts {
            let scope = try root.makeScope(with: Keys.account, value: account)
            retained.append(try scope.inject { Service() })
            await scope.close()
        }
        for (service, account) in zip(retained, accounts) {
            let result = try await Task.detached {
                (service.id, try service.checked())
            }.value
            #expect(result.0 == account.id)
            #expect(result.1 === account)
        }
    }

    @Test
    func explicitAndInferredPropertiesUseTheExactKey() throws {
        struct Pair {
            @Injected(Keys.account)
            var account: Account

            @Injected(Keys.other)
            var other: Account

            @Injected(Keys.account)
            var inferred
        }
        let a = Account("A")
        let b = Account("B")
        let builder = ContainerBuilder()
        try builder.register(Keys.account, instance: a)
        try builder.register(Keys.other, instance: b)
        let pair = try builder.build().inject { Pair() }
        #expect(pair.account === a)
        #expect(pair.other === b)
        #expect(try pair.inferred() === a)
    }

    @Test
    func unresolvedPropertiesFailAssemblyBeforeAnyDirectRead() async throws {
        let builder = ContainerBuilder()
        let missing = builder.build()
        try builder.registerScopeInput(Keys.account)
        let unbound = builder.build()
        let closed = try unbound.makeScope(with: Keys.account, value: Account("A"))
        await closed.close()
        let cases: [(Resolver, ResolutionError.Kind)] = [
            (missing, .missingRegistration), (unbound, .missingScopeInput), (closed, .scopeClosed),
        ]
        for (scope, expected) in cases {
            do {
                _ = try scope.inject { Service() }
                Issue.record("Published a service with no account.")
            } catch let error as ResolutionError {
                #expect(error.kind == expected)
            }
        }
        #expect(throws: InjectionError.missingContext) { try Service().checked() }
    }

    #if compiler(>=6.2)
        @Test
        func immediateTasksCannotInheritAScope() async throws {
            guard #available(macOS 26, iOS 26, tvOS 26, watchOS 26, macCatalyst 26, visionOS 26, *) else {
                return
            }
            let builder = ContainerBuilder()
            try builder.registerScopeInput(Keys.account)
            let scope = try builder.build().makeScope(with: Keys.account, value: Account("A"))
            let (task, detached, service) = try scope.inject {
                let task = Task.immediate { try Service().checked() }
                let detached = Task.immediateDetached { try Service().checked() }
                return (task, detached, Service())
            }
            await #expect(throws: InjectionError.missingContext) { try await task.value }
            await #expect(throws: InjectionError.missingContext) { try await detached.value }
            #expect(service.id == "A")
        }
    #endif

    @Test
    func nestedAssemblyOnTheSameResolverKeepsFailuresLocal() throws {
        let service = DependencyKey<Service>()
        let builder = ContainerBuilder()
        try builder.register(service) { _ in Service() }
        let scope = builder.build()
        let value = try scope.inject {
            #expect(throws: ResolutionError.self) { try scope.resolve(service) }
            return try scope.inject { 42 }
        }
        #expect(value == 42)
        // A successful nested construction cannot clear an earlier failure of its parent.
        #expect(throws: ResolutionError.self) {
            try scope.inject {
                _ = Service()
                return try scope.inject { 42 }
            }
        }
    }

    @Test
    func closedAndExpiredScopesRejectConstructionBeforeRunningUserCode() async throws {
        let singleton = DependencyKey<Resolver>()
        let builder = ContainerBuilder()
        try builder.register(singleton, lifetime: .singleton) { $0 }
        let root = builder.build()
        let borrowed = try root.resolve(singleton)
        #expect(try borrowed.inject { 1 } == 1)
        await root.close()

        let cases: [(Resolver, ResolutionError.Kind)] = [(root, .scopeClosed), (borrowed, .scopeViolation)]
        var calls = 0
        for (scope, expected) in cases {
            do {
                try scope.inject { calls += 1 }
                Issue.record("Construction ran without a live scope.")
            } catch let error as ResolutionError {
                #expect(error.kind == expected)
            }
        }
        #expect(calls == 0)
    }

    @Test
    func throwingInitializerCanCheckItsPropertyBeforeUsingIt() throws {
        struct Checked {
            @Injected(Keys.account)
            private var account: Account

            init() throws { _ = try $account.get() }
            var id: String { account.id }
        }
        #expect(throws: InjectionError.missingContext) { try Checked() }
        let builder = ContainerBuilder()
        #expect(throws: ResolutionError.self) { try builder.build().inject { try Checked() } }
        try builder.register(Keys.account, instance: Account("A"))
        let checked = try builder.build().inject { try Checked() }
        #expect(checked.id == "A")
    }
}
