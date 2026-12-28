// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import Testing

@Suite
@MainActor
struct ScopeLifecycleTests {
    private typealias Session = AsyncProvider<String>.Session

    private actor Resource: ScopeResource {
        private(set) var calls = 0
        func invalidate() { calls += 1 }
    }

    private final class Token {
        var onRelease: (() -> Void)?
        deinit { onRelease?() }
    }

    @Test
    func logoutRejectsRetainedHandlesAndFirstAccessToAnotherService() async throws {
        let input = DependencyKey<String>()
        let first = DependencyKey<Session>()
        let second = DependencyKey<Session>()
        let lazy = DependencyKey<Int>()
        let b = ContainerBuilder()
        var lateCalls = 0
        try b.registerScopeInput(input)
        for key in [first, second] {
            try b.register(key, lifetime: .scoped) { resolver in
                AsyncProvider.session(context: try resolver.resolve(input)) { $0 }
            }
        }
        try b.register(lazy, lifetime: .scoped) { _ in
            lateCalls += 1
            return lateCalls
        }
        let app = b.build()
        let a = try app.makeScope(with: input, value: "A")
        let other = try app.makeScope(with: input, value: "B")
        let prewarmed = try a.resolve(first).provider
        let idle = try a.resolve(second).provider
        let sibling = try other.resolve(first).provider
        #expect(try await prewarmed() == "A")
        await a.close()
        #expect(a.isClosed)
        #expect(!app.isClosed && !other.isClosed)
        await #expect(throws: CancellationError.self) { try await prewarmed() }
        await #expect(throws: CancellationError.self) { try await idle() }
        #expect(try await sibling() == "B")
        let requests: [() throws -> Void] = [
            { _ = try a.makeScope() },
            { _ = try a.makeScope(with: input, value: "C") },
            { _ = try a.resolve(lazy) },
            { _ = try a.resolve(first) },
            { _ = try a.resolve(input) },
            { _ = try a.resolveIfPresent(DependencyKey<Int>()) },
        ]
        for lookup in requests {
            do {
                try lookup()
                Issue.record("A closed scope accepted an operation.")
            } catch let error as ResolutionError {
                #expect(error.kind == .scopeClosed)
            }
        }
        #expect(lateCalls == 0)
        await other.close()
    }

    @Test
    func resourceOwnershipExcludesInputsInstancesSingletonsAndTransients() async throws {
        let builder = ContainerBuilder()
        let input = DependencyKey<Resource>()
        let instance = DependencyKey<Resource>()
        let singleton = DependencyKey<Resource>()
        let transient = DependencyKey<Resource>()
        let owned = DependencyKey<Resource>()
        let existing = Resource()
        let callerInput = Resource()
        try builder.registerScopeInput(input)
        try builder.register(instance, instance: existing)
        try builder.register(singleton, lifetime: .singleton) { _ in Resource() }
        try builder.register(transient) { _ in Resource() }
        try builder.register(owned, lifetime: .scoped) { _ in Resource() }
        let scope = try builder.build().makeScope(with: input, value: callerInput)
        let first = try scope.resolve(owned)
        let single = try scope.resolve(singleton)
        let temporary = try scope.resolve(transient)
        await scope.close()
        await scope.close()
        #expect(await first.calls == 1)
        for other in [existing, callerInput, single, temporary] {
            #expect(await other.calls == 0)
        }
    }

    @Test(arguments: [Lifetime.scoped, .factory])
    func resourceExposedThroughAProtocolAliasIsInvalidatedOnce(_ aliasLifetime: Lifetime) async throws {
        let concrete = DependencyKey<Resource>()
        let alias = DependencyKey<any ScopeResource>()
        let builder = ContainerBuilder()
        try builder.register(concrete, lifetime: .scoped) { _ in Resource() }
        try builder.register(alias, lifetime: aliasLifetime) { try $0.resolve(concrete) }
        let scope = builder.build()
        let store = try scope.resolve(concrete)
        #expect(try scope.resolve(alias) as? Resource === store)
        await scope.close()
        await scope.close()
        #expect(await store.calls == 1)
    }

    @Test
    func independentValueResourcesEachReceiveInvalidation() async throws {
        struct Handle: ScopeResource {
            let counter: Resource
            func invalidate() async { await counter.invalidate() }
        }
        let counter = Resource()
        let keys = [DependencyKey<Handle>(), DependencyKey<Handle>()]
        let builder = ContainerBuilder()
        for key in keys {
            try builder.register(key, lifetime: .scoped) { _ in Handle(counter: counter) }
        }
        let scope = builder.build()
        for key in keys { _ = try scope.resolve(key) }
        await scope.close()
        #expect(await counter.calls == 2)
    }

    @Test
    func retainedClosedScopeDropsInputsCacheAndGraph() async throws {
        let key = DependencyKey<Token>()
        let instance = DependencyKey<Token>()
        let local = DependencyKey<Token>()
        weak var input: Token?
        weak var cached: Token?
        weak var shared: Token?
        let scope: Resolver
        var reentrantFailure: ResolutionError.Kind?
        do {
            let b = ContainerBuilder()
            try b.registerScopeInput(key)
            try b.register(instance, instance: Token())
            try b.register(local, lifetime: .scoped) { _ in Token() }
            scope = try b.build().makeScope(with: key, value: Token())
            input = try scope.resolve(key)
            cached = try scope.resolve(local)
            shared = try scope.resolve(instance)
            cached?.onRelease = { [weak scope] in
                do { _ = try scope?.resolve(key) } catch let error as ResolutionError {
                    reentrantFailure = error.kind
                } catch { Issue.record("Unexpected error during release.") }
            }
        }
        #expect(input != nil && cached != nil && shared != nil)
        await scope.close()
        #expect(reentrantFailure == .scopeClosed)
        #expect(input == nil && cached == nil && shared == nil)
        #expect(scope.isClosed)
    }

    @Test
    func borrowedViewCannotCloseTheOwnerAndRootDoesNotRevokeItsPeers() async throws {
        let key = DependencyKey<Resolver>()
        let b = ContainerBuilder()
        try b.register(key, lifetime: .singleton) { $0 }
        let root = b.build()
        let child = try root.makeScope()
        let borrowed = try root.resolve(key)
        await borrowed.close()
        #expect(!root.isClosed)
        await root.close()
        #expect(try child.resolve(key) === borrowed)
        #expect(!borrowed.isClosed)
        await child.close()
        #expect(borrowed.isClosed)
    }

    @Test
    func overlappingClosuresDrainAllResourcesOnceEvenIfFirstCallerCancels() async throws {
        actor Paused: ScopeResource {
            private let started: AsyncStream<Void>.Continuation
            private let gate: AsyncStream<Void>
            private(set) var calls = 0
            private(set) var finished = false
            init(_ started: AsyncStream<Void>.Continuation, _ gate: AsyncStream<Void>) {
                self.started = started
                self.gate = gate
            }
            func invalidate() async {
                calls += 1
                started.finish()
                for await _ in gate {}
                finished = true
            }
        }

        let (began, start) = AsyncStream<Void>.makeStream()
        let (waiting, release) = AsyncStream<Void>.makeStream()
        let (beganOther, startOther) = AsyncStream<Void>.makeStream()
        let (waitingOther, releaseOther) = AsyncStream<Void>.makeStream()
        let token = DependencyKey<Paused>()
        let peer = DependencyKey<Paused>()
        let builder = ContainerBuilder()
        try builder.register(token, lifetime: .scoped) { _ in Paused(start, waiting) }
        try builder.register(peer, lifetime: .scoped) { _ in Paused(startOther, waitingOther) }
        let scope = builder.build()
        let first = try scope.resolve(token)
        let second = try scope.resolve(peer)
        let timeout = Task {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            Issue.record("Closures blocked one another.")
            start.finish()
            startOther.finish()
            release.finish()
            releaseOther.finish()
        }
        defer { timeout.cancel() }
        let logout = Task { await scope.close() }
        for await _ in began {}
        for await _ in beganOther {}
        logout.cancel()
        #expect(scope.isClosed)
        #expect(throws: ResolutionError.self) { try scope.resolve(token) }
        let joiner = Task {
            await scope.close()
            #expect(await first.finished)
            #expect(await second.finished)
        }
        await Task.yield()
        release.finish()
        releaseOther.finish()
        await joiner.value
        await logout.value
        #expect(await first.calls == 1)
        #expect(await second.calls == 1)
    }

    @Test
    func logoutCancelsPendingSessionRequest() async throws {
        let (began, start) = AsyncStream<Void>.makeStream()
        let (waiting, release) = AsyncStream<Void>.makeStream()
        let token = DependencyKey<Session>()
        let builder = ContainerBuilder()
        try builder.register(token, lifetime: .scoped) { _ in
            AsyncProvider.session(context: "old") { id in
                start.finish()
                for await _ in waiting {}
                return id
            }
        }
        let scope = builder.build()
        let provider = try scope.resolve(token).provider
        let timeout = Task {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            Issue.record("Scope closure did not end the pending call.")
            start.finish()
            release.finish()
        }
        defer { timeout.cancel() }
        let pending = Task { try await provider() }
        for await _ in began {}
        await scope.close()
        await #expect(throws: CancellationError.self) { try await pending.value }
        release.finish()
    }

    @Test
    func sessionIdentityRejectsAlreadyDeliveredResultsAfterReentry() async throws {
        let account = DependencyKey<String>()
        let builder = ContainerBuilder()
        try builder.registerScopeInput(account)
        let root = builder.build()
        var current: Resolver?
        var visible: String?
        func apply(_ result: String, from generation: ScopeID) {
            guard let current, !current.isClosed, current.id === generation else { return }
            visible = result
        }

        let first = try root.makeScope(with: account, value: "A")
        current = first
        let previous = first.id
        let delivered = try first.resolve(account)
        await first.close()
        apply(delivered, from: previous)
        #expect(visible == nil)
        for accountID in ["B", "A"] {
            let next = try root.makeScope(with: account, value: accountID)
            current = next
            apply("new", from: next.id)
            apply(delivered, from: previous)
            #expect(visible == "new")
            await next.close()
            visible = nil
        }
    }
}
