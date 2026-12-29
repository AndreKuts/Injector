// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import InjectorUI
import Testing

@MainActor
@Suite
struct RejectedResourceTests {
    private enum Keys {
        static let config = DependencyKey<String>()
    }

    private struct Binding {
        @Injected(Keys.config)
        var config: String
    }

    private actor Handle: ScopeResource {
        private(set) var calls = 0
        func invalidate() { calls += 1 }
    }

    private struct Subscription: ScopeResource {
        @Injected(Keys.config)
        var config: String
        let handle: Handle

        func invalidate() async { await handle.invalidate() }
    }

    @Test
    func everyRejectedValueIsStoppedAndOnlySuccessIsCached() async throws {
        let builder = ContainerBuilder()
        let service = DependencyKey<Subscription>()
        var attempts = 0
        let handles = [Handle(), Handle(), Handle(), Handle()]
        try builder.register(Keys.config) { _ in
            if attempts < 4 { throw Unavailable() }
            return "ready"
        }
        try builder.register(service, lifetime: .scoped) { _ in
            attempts += 1
            return Subscription(handle: handles[attempts - 1])
        }
        let scope = builder.build()
        for _ in 0..<3 {
            do {
                _ = try scope.resolve(service)
                Issue.record("Unexpected success")
            } catch let error as ResolutionError {
                #expect(error.kind == .factoryFailed)
                #expect(error.underlyingError is Unavailable)
            }
        }
        let result = try scope.resolve(service)
        #expect(result.config == "ready")
        #expect(try scope.resolve(service).handle === result.handle)
        #expect(attempts == 4)
        #expect(await result.handle.calls == 0)
        await scope.close()
        await scope.close()
        for handle in handles { #expect(await handle.calls == 1) }
    }

    private struct Unavailable: Error {}

    @Test(arguments: [Lifetime.scoped, .factory, .singleton])
    func onlyScopedResultsTransferOwnership(_ lifetime: Lifetime) async throws {
        let builder = ContainerBuilder()
        let key = DependencyKey<Handle>()
        let handle = Handle()
        try builder.register(key, lifetime: lifetime) { _ in
            _ = Binding()
            return handle
        }
        let scope = builder.build()
        for _ in 1...3 {
            do {
                _ = try scope.resolveIfPresent(key)
                Issue.record("Returned an unbound owner")
            } catch let failure as ResolutionError {
                #expect(failure.kind == .missingRegistration)
            }
        }
        await scope.close()
        #expect(await handle.calls == (lifetime == .scoped ? 1 : 0))
    }

    @Test
    func rejectedAliasLeavesAnOwnedResourceUsableUntilClose() async throws {
        let builder = ContainerBuilder()
        let key = DependencyKey<Handle>()
        let alias = DependencyKey<any ScopeResource>()
        try builder.register(key, lifetime: .scoped) { _ in Handle() }
        try builder.register(alias, lifetime: .scoped) { resolver in
            let handle = try resolver.resolve(key)
            _ = Binding()
            return handle
        }
        let scope = builder.build()
        let handle = try scope.resolve(key)
        #expect(throws: ResolutionError.self) { try scope.resolve(alias) }
        #expect(try scope.resolve(key) === handle)
        #expect(await handle.calls == 0)
        await scope.close()
        #expect(await handle.calls == 1)
    }

    @Test
    func returningAnAlreadyRejectedObjectCannotPublishAStoppedService() async throws {
        let builder = ContainerBuilder()
        let key = DependencyKey<Handle>()
        let service = Handle()
        var invalid = true
        try builder.register(key, lifetime: .scoped) { _ in
            if invalid { _ = Binding() }
            return service
        }
        let scope = builder.build()
        #expect(throws: ResolutionError.self) { try scope.resolve(key) }
        invalid = false
        do {
            _ = try scope.resolve(key)
            Issue.record("Reused a rejected object")
        } catch let error as ResolutionError {
            #expect(error.kind == .invalidValue)
        }
        await scope.close()
        #expect(await service.calls == 1)
    }

    @Test
    func rejectionDoesNotTransferOwnershipOfTheScopeInput() async throws {
        let input = DependencyKey<Handle>()
        let alias = DependencyKey<Handle>()
        let builder = ContainerBuilder()
        try builder.registerScopeInput(input)
        try builder.register(alias, lifetime: .scoped) { resolver in
            let handle = try resolver.resolve(input)
            _ = Binding()
            return handle
        }
        let handle = Handle()
        let scope = try builder.build().makeScope(with: input, value: handle)
        #expect(throws: ResolutionError.self) { try scope.resolve(alias) }
        await scope.close()
        #expect(await handle.calls == 0)
    }

    @Test(arguments: [false, true])
    func scopedAliasOfAnInputRemainsCallerOwned(closeInsideFactory: Bool) async throws {
        let input = DependencyKey<Handle>()
        let alias = DependencyKey<any ScopeResource>()
        let builder = ContainerBuilder()
        try builder.registerScopeInput(input)
        try builder.register(alias, lifetime: .scoped) { scope in
            let handle = try scope.resolve(input)
            if closeInsideFactory {
                if #available(macOS 26, iOS 26, tvOS 26, watchOS 26, macCatalyst 26, visionOS 26, *) {
                    Task.immediate { @MainActor in await scope.close() }
                }
            }
            return handle
        }
        let handle = Handle()
        let scope = try builder.build().makeScope(with: input, value: handle)
        do {
            #expect(try scope.resolve(alias) as? Handle === handle)
            if #available(macOS 26, iOS 26, tvOS 26, watchOS 26, macCatalyst 26, visionOS 26, *) {
                #expect(!closeInsideFactory)
            }
        } catch let error as ResolutionError {
            #expect(closeInsideFactory && error.kind == .scopeClosed)
        }
        await scope.close()
        #expect(await handle.calls == 0)
    }

    @Test
    func rollbackStartsBeforeCloseAndAllClosersWaitForIt() async throws {
        guard #available(macOS 26, iOS 26, tvOS 26, watchOS 26, macCatalyst 26, visionOS 26, *) else {
            return
        }
        struct Slow: ScopeResource {
            let started: AsyncStream<Void>.Continuation
            let gate: AsyncStream<Void>
            let handle: Handle

            func invalidate() async {
                started.finish()
                for await _ in gate {}
                await handle.invalidate()
            }
        }
        let (start, started) = AsyncStream<Void>.makeStream()
        let (gate, release) = AsyncStream<Void>.makeStream()
        let handle = Handle()
        let builder = ContainerBuilder()
        let key = DependencyKey<Slow>()
        try builder.register(key, lifetime: .scoped) { _ in
            _ = Binding()
            return Slow(started: started, gate: gate, handle: handle)
        }
        let scope = builder.build()
        let timeout = Task {
            try await Task.sleep(nanoseconds: 5_000_000_000)
            Issue.record("Rollback did not start before close")
            started.finish()
            release.finish()
        }
        defer { timeout.cancel() }
        #expect(throws: ResolutionError.self) { try scope.resolve(key) }
        for await _ in start {}
        #expect(!scope.isClosed)
        let closes = (0..<2).map { _ in
            Task.immediate { @MainActor in
                await scope.close()
                return await handle.calls
            }
        }
        #expect(scope.isClosed)
        #expect(await handle.calls == 0)
        release.finish()
        for close in closes { #expect(await close.value == 1) }
    }

    @Test
    func rejectedWorkerCannotProcessAnEventAfterLogout() async throws {
        struct Worker: ScopeResource {
            @Injected(Keys.config)
            var config: String
            let work: Task<Void, Never>
            func invalidate() async {
                work.cancel()
                await work.value
            }
        }
        let builder = ContainerBuilder()
        let key = DependencyKey<Worker>()
        let (signals, send) = AsyncStream<Void>.makeStream()
        let (events, record) = AsyncStream<Void>.makeStream()
        try builder.register(key, lifetime: .scoped) { _ in
            Worker(
                work: Task {
                    defer { record.finish() }
                    for await _ in signals where !Task.isCancelled { record.yield(()) }
                }
            )
        }
        let scope = builder.build()
        #expect(throws: ResolutionError.self) { try scope.resolve(key) }
        await scope.close()
        send.yield(())
        send.finish()
        for await _ in events { Issue.record("Worker was still running after close") }
    }
}
