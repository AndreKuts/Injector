// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import InjectorUI
import Testing

@Suite(.serialized)
struct RegistryPropertyTests {
    private final class Profile: Sendable {}

    private protocol API: Sendable {
        var name: String { get }
    }

    private struct Client: API {
        let name: String
    }

    @Test
    func explicitProtocolRegistrationPreservesAnExistentialAndItsConcretePeer() throws {
        struct Reader {
            @Injected
            var api: any API

            @Injected
            var client: Client
        }
        InjectorRegistry.reset()
        defer { InjectorRegistry.reset() }
        let reader = Reader()
        let api: any API = Client(name: "Protocol")
        InjectorRegistry.inject(Client(name: "Concrete"))
        InjectorRegistry.inject(api, as: (any API).self)
        #expect(try reader.$api.get().name == "Protocol")
        #expect(try reader.$client.get().name == "Concrete")
        #expect(reader.api.name == "Protocol")
        #expect(reader.client.name == "Concrete")
    }

    private final class Header {
        @Injected
        private var profile: Profile

        var instance: Profile { profile }

        func checked() throws -> Profile { try $profile.get() }
    }

    @Test
    func firstSuccessfulReadSurvivesRegistryReplacementAndReset() throws {
        InjectorRegistry.reset()
        defer { InjectorRegistry.reset() }
        let header = Header()
        #expect(throws: InjectionError.missingRegistry) { try header.checked() }

        let first = Profile()
        let container = DependencyInjector()
        container.inject(for: .singleton) { _ in first }
        InjectorRegistry.register(container)
        #expect(InjectorRegistry.resolve() === container)
        #expect(try header.checked() === first)

        let unread = Header()
        let second = Profile()
        let replacement = DependencyInjector()
        replacement.inject(for: .singleton) { _ in second }
        InjectorRegistry.register(replacement)
        #expect(header.instance === first)
        #expect(unread.instance === second)

        InjectorRegistry.reset()
        #expect(InjectorRegistry.resolve() == nil)
        #expect(try unread.checked() === second)
        #expect(throws: InjectionError.missingRegistry) { try Header().checked() }
    }

    private final class Card {
        @Injected
        var shared: Profile

        @Injected(.factory)
        var fresh: Profile
    }

    @Test
    func defaultAndExplicitFactoryCacheEachSuccessfulReadPerProperty() throws {
        InjectorRegistry.reset()
        defer { InjectorRegistry.reset() }
        let injector = DependencyInjector()
        let calls = RegistryCallCounter()
        injector.inject(for: .both) { _ in
            calls.increment()
            return Profile()
        }
        InjectorRegistry.register(injector)
        let callsAfterRegistration = calls.value
        let a = Card()
        let b = Card()
        #expect(calls.value == callsAfterRegistration)
        #expect(a.shared === b.shared)
        let fresh = try a.$fresh.get()
        #expect(fresh !== a.shared)
        #expect(fresh === a.fresh)
        #expect(fresh !== b.fresh)
        #expect(calls.value == 3)
    }

    private final class Badge {
        @Injected
        var profile: Profile?
    }

    @Test
    func optionalRetriesMissingContainerAndMissingRegistrationUntilFirstSuccess() {
        InjectorRegistry.reset()
        defer { InjectorRegistry.reset() }
        let badge = Badge()
        #expect(badge.profile == nil)
        InjectorRegistry.register(DependencyInjector())
        #expect(badge.profile == nil)
        let profile = Profile()
        InjectorRegistry.inject(profile)
        #expect(badge.profile === profile)
        InjectorRegistry.reset()
        #expect(badge.profile === profile)
        #expect(Badge().profile == nil)
    }

    @Test
    func optionalCachesAnExplicitNilFromARegisteredFactory() {
        InjectorRegistry.reset()
        defer { InjectorRegistry.reset() }
        let injector = DependencyInjector()
        let calls = RegistryCallCounter()
        injector.inject(for: .factory) { _ -> Profile? in
            calls.increment() == 1 ? nil : Profile()
        }
        InjectorRegistry.register(injector)
        let badge = Badge()
        #expect(badge.profile == nil)
        #expect(badge.profile == nil)
        #expect(calls.value == 1)
        #expect(Badge().profile != nil)
    }

    private final class LocalHeader {
        @Injected
        var profile: Profile

        init(_ injector: DependencyInjector) {
            _profile = Injected(using: injector)
        }
    }

    @Test
    func localBindingIsWeakAndNeverFallsBackToTheRegistry() throws {
        InjectorRegistry.reset()
        defer { InjectorRegistry.reset() }
        let global = Profile()
        InjectorRegistry.inject(global)
        let local = Profile()
        weak var owner: DependencyInjector?
        let read: LocalHeader
        let unread: LocalHeader
        do {
            let injector = DependencyInjector()
            owner = injector
            read = LocalHeader(injector)
            unread = LocalHeader(injector)
            #expect(throws: InjectionError.missingDependency) { try read.$profile.get() }
            injector.inject(for: .singleton) { _ in local }
            #expect(read.profile === local)
        }
        #expect(owner == nil)
        #expect(try read.$profile.get() === local)
        #expect(throws: InjectionError.missingRegistry) { try unread.$profile.get() }
        #expect(Header().instance === global)
    }

    private static let local = DependencyKey<Profile>()

    private final class Screen {
        @Injected
        var global: Profile

        @Injected(RegistryPropertyTests.local)
        var account: Profile
    }

    @Test
    func keyedAndGlobalPropertiesOfTheSameTypeNeverSubstituteForEachOther() throws {
        InjectorRegistry.reset()
        defer { InjectorRegistry.reset() }
        let builder = ContainerBuilder()
        try builder.registerScopeInput(Self.local)
        let app = builder.build()
        let a = Profile()
        let b = Profile()
        let first = try app.makeScope(with: Self.local, value: a).inject { Screen() }
        let second = try app.makeScope(with: Self.local, value: b).inject { Screen() }
        #expect(throws: InjectionError.missingRegistry) { try first.$global.get() }
        let global = Profile()
        InjectorRegistry.inject(global)
        #expect(first.global === global)
        #expect(second.global === global)
        #expect(first.account === a)
        #expect(second.account === b)
        #expect(throws: InjectionError.missingContext) { try Screen().$account.get() }
        do {
            _ = try ContainerBuilder().build().inject { Screen() }
            Issue.record("A global instance satisfied a missing keyed registration.")
        } catch let error as ResolutionError {
            #expect(error.kind == .missingRegistration)
        }
    }

    private struct Worker: Sendable {
        @Injected
        var global: Profile

        @Injected(RegistryPropertyTests.local)
        var account: Profile

        func matches(_ app: Profile, _ session: Profile) -> Bool {
            global === app && account === session
        }
    }

    @Test
    func ordinaryServicesCanCombineBothFormsInDetachedTasks() async throws {
        let app = Profile()
        InjectorRegistry.inject(app)
        defer { InjectorRegistry.reset() }

        try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<32 {
                group.addTask {
                    let session = Profile()
                    let builder = ContainerBuilder()
                    try builder.registerScopeInput(Self.local)
                    let scope = try builder.build().makeScope(with: Self.local, value: session)
                    let worker = try scope.inject { Worker() }
                    let result = await Task.detached { worker.matches(app, session) }.value
                    await scope.close()
                    return result
                }
            }
            for try await matched in group { #expect(matched) }
        }
    }

    @Test
    func registryFactoriesCannotReadTheAmbientAccountDuringAssembly() throws {
        let app = DependencyInjector()
        let builder = ContainerBuilder()
        try builder.registerScopeInput(Self.local)
        let session = Profile()
        let scope = try builder.build().makeScope(with: Self.local, value: session)
        let bound = try scope.inject {
            app.inject(for: .both) { _ in Worker() }
            for strategy in [InjectingType.singleton, .factory] {
                let service: Worker = try app.extractThrows(from: strategy)
                #expect(throws: InjectionError.missingContext) { try service.$account.get() }
            }
            return Worker()
        }
        #expect(bound.account === session)
    }
}
