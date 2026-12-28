// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import InjectorUI
import Testing

@Suite
@MainActor
struct InjectedPropertyTests {
    private final class Service: Sendable {}
    private enum Failure: Error { case stopped }

    private enum Keys {
        static let service = DependencyKey<Service>("service")
        static let account = DependencyKey<String>("account")
    }

    @MainActor
    private final class Screen {
        @Injected(Keys.service)
        var service
    }

    @MainActor
    private struct Header {
        @Injected(Keys.account)
        var account
    }

    @Test(arguments: [Lifetime.factory, .scoped, .singleton])
    func bindsOncePerPropertyAndRespectsGraphLifetimes(_ lifetime: Lifetime) throws {
        var calls = 0
        let builder = ContainerBuilder()
        try builder.register(Keys.service, lifetime: lifetime) { _ in
            calls += 1
            return Service()
        }
        let root = builder.build()
        let a = try root.makeScope()
        let b = try root.makeScope()
        let first = try a.inject { Screen() }
        #expect(calls == 1)
        let second = try a.inject { Screen() }
        let other = try b.inject { Screen() }
        let service = try first.service()
        #expect(try service === first.service())
        #expect(try (service === second.service()) == (lifetime != .factory))
        #expect(try (service === other.service()) == (lifetime == .singleton))
    }

    @Test
    func nestedAssemblyRestoresTheOuterAccountAfterSuccessAndFailure() throws {
        let builder = ContainerBuilder()
        try builder.registerScopeInput(Keys.account)
        let root = builder.build()
        let a = try root.makeScope(with: Keys.account, value: "A")
        let b = try root.makeScope(with: Keys.account, value: "B")
        let outside = Header()
        let header = try a.inject {
            let other = try b.inject { Header() }
            #expect(try other.account() == "B")
            #expect(try Header().account() == "A")
            #expect(throws: ResolutionError.self) { try root.inject { Header() } }
            #expect(throws: InjectionError.missingContext) { try outside.account() }
            return Header()
        }
        #expect(try header.account() == "A")
        #expect(throws: InjectionError.missingContext) { try Header().account() }
    }

    @Test
    func userErrorRestoresContextAndOverridesStayLocalToSnapshots() throws {
        let builder = ContainerBuilder()
        try builder.register(Keys.account, instance: "Live")
        let live = builder.build()
        try builder.register(Keys.account, instance: "Preview", replacing: true)
        let preview = builder.build()
        #expect(throws: Failure.stopped) {
            try preview.inject {
                _ = Header()
                throw Failure.stopped
            }
        }
        #expect(throws: InjectionError.missingContext) { try Header().account() }
        let original = try live.inject { Header() }
        let replacement = try preview.inject { Header() }
        #expect(try replacement.account() == "Preview")
        #expect(try original.account() == "Live")
    }

    @Test(arguments: [false, true])
    func failedAssemblyStopsLaterFactoriesAndPreservesTheFailurePath(registered: Bool) throws {
        let builder = ContainerBuilder()
        var calls = 0
        if registered {
            try builder.register(Keys.account) { _ in throw Failure.stopped }
        }
        try builder.register(Keys.service) { resolver in
            calls += 1
            _ = try resolver.resolve(Keys.account)
            return Service()
        }
        let graph = builder.build()
        do {
            _ = try graph.inject { (Screen(), Screen()) }
            Issue.record("Assembly returned an owner with unresolved dependencies.")
        } catch let error as ResolutionError {
            #expect(error.kind == (registered ? .factoryFailed : .missingRegistration))
            if registered {
                #expect(error.underlyingError as? Failure == .stopped)
            }
            #expect(error.steps.compactMap(\.label) == ["service", "account"])
        }
        #expect(calls == 1)
        #expect(throws: InjectionError.missingContext) { try Screen().service() }
    }

    @Test
    func deferredConstructionRequiresANewContext() async throws {
        let builder = ContainerBuilder()
        try builder.register(Keys.account, instance: "A")
        let scope = builder.build()
        let later = try scope.inject {
            Task { @MainActor in Header() }
        }
        let header = await later.value
        #expect(throws: InjectionError.missingContext) { try header.account() }
    }

    @Test
    func singletonCannotCaptureAnAccountThroughAProperty() throws {
        let builder = ContainerBuilder()
        let header = DependencyKey<Header>("header")
        try builder.registerScopeInput(Keys.account)
        try builder.register(header, lifetime: .singleton) { resolver in
            try resolver.inject { Header() }
        }
        let root = builder.build()
        for account in ["A", "B"] {
            let scope = try root.makeScope(with: Keys.account, value: account)
            do {
                _ = try scope.resolve(header)
                Issue.record("A singleton captured a per-account value.")
            } catch let error as ResolutionError {
                #expect(error.kind == .scopeViolation)
                #expect(error.steps.compactMap(\.label) == ["header", "account"])
            }
        }
    }

    @Test
    func closedScopesRejectAssemblyAndBindingsDoNotKeepResolversAlive() async throws {
        weak var resolver: Resolver?
        let screen: Screen
        let service = Service()
        do {
            let builder = ContainerBuilder()
            try builder.register(Keys.service, instance: service)
            let scope = builder.build()
            resolver = scope
            screen = try scope.inject { Screen() }
            await scope.close()
            do {
                _ = try scope.inject { Screen() }
                Issue.record("A closed scope constructed a new screen.")
            } catch let error as ResolutionError {
                #expect(error.kind == .scopeClosed)
            }
        }
        #expect(resolver == nil)
        #expect(try screen.service() === service)
    }
}
