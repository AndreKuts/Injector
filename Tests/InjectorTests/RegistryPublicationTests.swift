// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Dispatch
import Foundation
import Injector
import InjectorUI
import Testing

// Keep all process-wide registry tests in the same serialized suite.
extension RegistryPropertyTests {
    private enum StrictKeys {
        static let account = DependencyKey<String>()
    }

    private struct Policy: Sendable { let version: Int }
    private struct Endpoint: Sendable { let version: Int }

    private struct Service: Sendable {
        @Injected
        var policy: Policy
        let endpoint: Endpoint
    }

    private struct Screen: Sendable {
        @Injected
        var service: Service
        @Injected(StrictKeys.account)
        var account: String
    }

    private struct InvalidOwner: Sendable {
        @Injected(StrictKeys.account)
        var account: String
    }

    @Test
    func checkedPublicationSupportsBothWrapperFormsWithoutAnAccountFallback() async throws {
        defer { InjectorRegistry.reset() }
        try InjectorRegistry.configure { builder in
            try builder.register(Endpoint(version: 7))
            try builder.register(Policy(version: 7))
            try builder.register(for: .factory) { source in Service(endpoint: try source.extractThrows()) }
            try builder.register("global")
        }
        let snapshot = try #require(InjectorRegistry.resolve())
        #expect(snapshot.isFrozen)
        let builder = ContainerBuilder()
        try builder.registerScopeInput(StrictKeys.account)
        let root = builder.build()
        let a = try root.makeScope(with: StrictKeys.account, value: "A")
        let b = try root.makeScope(with: StrictKeys.account, value: "B")
        let first = try a.inject { Screen() }
        let second = try b.inject { Screen() }
        #expect(first.account == "A" && second.account == "B")
        #expect(first.service.policy.version == 7)
        await a.close()
        #expect(second.service.endpoint.version == 7)
        #expect(throws: InjectionError.missingContext) { try Screen().$account.get() }
        await b.close()
        await root.close()
    }

    @Test
    func failedConfigurationNeverDisplacesThePreviousSnapshot() throws {
        defer { InjectorRegistry.reset() }
        try InjectorRegistry.configure { try $0.register(1) }
        let prior = try #require(InjectorRegistry.resolve())
        #expect(throws: RegistryError.duplicateRegistration) {
            try InjectorRegistry.configure {
                try $0.register(2)
                try $0.register(3)
            }
        }
        #expect(throws: InjectionError.missingContext) {
            try InjectorRegistry.configure { try $0.register(InvalidOwner()) }
        }
        #expect(InjectorRegistry.resolve() === prior)
        let cached = Injected<Int>()
        #expect(try cached.projectedValue.get() == 1)
        try InjectorRegistry.configure { try $0.register(2) }
        #expect(try cached.projectedValue.get() == 1)
        #expect(try Injected<Int>().projectedValue.get() == 2)
    }

    @Test
    func publicationBetweenTwoReadsDoesNotMixSnapshots() throws {
        enum Failure: Error { case timedOut }
        defer { InjectorRegistry.reset() }
        let entered = DispatchSemaphore(value: 0)
        let published = DispatchSemaphore(value: 0)
        var next = RegistryBuilder()
        try next.register(Policy(version: 2))
        try next.register(Endpoint(version: 2))
        try next.register(for: .factory) { source in Service(endpoint: try source.extractThrows()) }
        let replacement = next.build()

        try InjectorRegistry.configure { builder in
            try builder.register(Endpoint(version: 1))
            try builder.register(Policy(version: 1))
            try builder.register(for: .factory) { source in
                let endpoint: Endpoint = try source.extractThrows()
                entered.signal()
                guard published.wait(timeout: .now() + 5) == .success else { throw Failure.timedOut }
                #expect(InjectorRegistry.resolve() === source)
                return Service(endpoint: endpoint)
            }
        }
        Thread.detachNewThread {
            guard entered.wait(timeout: .now() + 5) == .success else { return }
            InjectorRegistry.register(replacement)
            published.signal()
        }
        let original = Injected<Service>()
        let first = try original.projectedValue.get()
        // First use of the nested property occurs after the replacement and after
        // leaving the factory. The result must retain the value, not the registry.
        #expect(InjectorRegistry.resolve() === replacement)
        #expect(first.endpoint.version == 1 && first.policy.version == 1)
        #expect(try original.projectedValue.get().policy.version == 1)
        let second = try Injected<Service>().projectedValue.get()
        #expect(second.endpoint.version == 2 && second.policy.version == 2)
    }

    @Test
    func eagerAndLocalFactoriesUseTheirOwnKeylessRegistrations() throws {
        defer { InjectorRegistry.reset() }
        InjectorRegistry.inject(Policy(version: 99))
        let external = try #require(InjectorRegistry.resolve())
        var local = RegistryBuilder()
        #expect(throws: InjectionError.missingDependency) {
            try local.register(Service(endpoint: Endpoint(version: 0)))
        }
        try local.register(Policy(version: 3))
        try local.register(Service(endpoint: Endpoint(version: 3)))
        try local.register(for: .factory) { _ in Service(endpoint: Endpoint(version: 3)) }
        let registry = local.build()
        let eager: Service = try registry.extractThrows()
        let lazy: Service = try registry.extractThrows(from: .factory)
        #expect(eager.policy.version == 3 && lazy.policy.version == 3)
        #expect(InjectorRegistry.resolve() === external)
    }
}
