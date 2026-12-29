// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import InjectorUI
import Testing

@MainActor
@Suite
struct AssemblyBoundaryTests {
    private enum Keys {
        static let account = DependencyKey<String>()
        static let worker = DependencyKey<Worker>()
    }

    private struct Worker: Sendable {
        @Injected(Keys.account)
        var account: String

        init() throws { _ = try $account.get() }
    }

    private struct Accessor {
        @Injected(Keys.account)
        var account
    }

    @Test
    func typedAndInferredPropertiesCheckDifferentValues() throws {
        #expect(throws: InjectionError.missingContext) { try Worker() }
        let outside = Accessor()
        let call = try outside.$account.get()
        #expect(throws: InjectionError.missingContext) { try call() }
        let scope = ContainerBuilder().build()
        #expect(throws: ResolutionError.self) { try scope.inject { Accessor() } }
        #expect(throws: ResolutionError.self) { try scope.inject { try Worker() } }
    }

    @Test
    func throwingInitializerPreventsPublishingAMixedOwnerAndPermitsRetry() async throws {
        let app = DependencyInjector()
        try app.inject(for: .factory) { _ in try Worker() }
        let builder = ContainerBuilder()
        try builder.registerScopeInput(Keys.account)
        var calls = 0
        try builder.register(Keys.worker, lifetime: .scoped) { _ in
            calls += 1
            if calls == 1 { return try app.extractThrows() }
            return try Worker()
        }
        let scope = try builder.build().makeScope(with: Keys.account, value: "A")
        do {
            _ = try scope.resolve(Keys.worker)
            Issue.record("The registry returned a session-bound worker")
        } catch let failure as ResolutionError {
            #expect(failure.kind == .factoryFailed)
            #expect(failure.underlyingError as? InjectionError == .missingContext)
        }
        #expect(try scope.resolve(Keys.worker).account == "A")
        #expect(try scope.resolve(Keys.worker).account == "A")
        #expect(calls == 2)
        await scope.close()
    }

    @Test
    func aDeferredSessionOwnerMustBeScopedAcrossLogins() async throws {
        final class Directory {
            lazy var current = Accessor()
        }
        let directory = DependencyKey<Directory>()
        let label = DependencyKey<String>()
        let builder = ContainerBuilder()
        try builder.registerScopeInput(Keys.account)
        try builder.register(directory, lifetime: .scoped) { _ in Directory() }
        try builder.register(label) { resolver in
            try resolver.resolve(directory).current.account()
        }
        let root = builder.build()
        for id in ["A", "B", "A"] {
            let scope = try root.makeScope(with: Keys.account, value: id)
            #expect(try scope.resolve(label) == id)
            await scope.close()
        }
        await root.close()
    }

    @Test
    func independentPropertyOwnersCanRunInParallelWithoutReplacingTheRegistry() async throws {
        struct Consumer: Sendable {
            @Injected
            var name: String
            init(_ local: DependencyInjector) { _name = Injected(using: local) }
        }
        try await withThrowingTaskGroup(of: String.self) { group in
            for id in ["test-A", "test-B"] {
                group.addTask {
                    let local = DependencyInjector()
                    local.inject { _ in id }
                    let owner = Consumer(local)
                    await Task.yield()
                    return try withExtendedLifetime(local) { try owner.$name.get() }
                }
            }
            var matches: [String] = []
            for try await match in group { matches.append(match) }
            #expect(matches.sorted() == ["test-A", "test-B"])
        }
    }

    private final class Observer: Sendable {
        let onRelease: @Sendable () -> Void
        init(_ onRelease: @escaping @Sendable () -> Void) { self.onRelease = onRelease }
        deinit { onRelease() }
    }

    private static func install(_ app: DependencyInjector, removeDuringLookup: Bool) {
        let observer = Observer {
            #expect(throws: InjectionError.missingContext) { try Accessor().account() }
        }
        app.inject(for: .factory) { source in
            if removeDuringLookup { source.eject(type: Int.self) }
            withExtendedLifetime(observer) {}
            return 42
        }
    }

    @Test(arguments: [true, false])
    func releasingALocalRegistrationCannotReadOrPoisonTheCallingScope(removeDuringLookup: Bool) throws {
        let builder = ContainerBuilder()
        try builder.register(Keys.account, instance: "A")
        for scope in [builder.build(), ContainerBuilder().build()] {
            let app = DependencyInjector()
            Self.install(app, removeDuringLookup: removeDuringLookup)
            let number = try scope.inject {
                let answer: Int = try app.extractThrows()
                if !removeDuringLookup {
                    app.inject(for: .factory) { _ in 99 }
                    let next: Int = try app.extractThrows()
                    #expect(next == 99)
                }
                return answer
            }
            #expect(number == 42)
        }
    }
}
