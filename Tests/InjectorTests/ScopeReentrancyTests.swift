// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import InjectorUI
import Testing

@Suite
@MainActor
struct ScopeReentrancyTests {
    private typealias Session = AsyncProvider<String>.Session

    private func expectClosed(_ action: () throws -> Void) throws {
        do {
            try action()
            Issue.record("A result escaped its closing scope.")
        } catch let error as ResolutionError {
            #expect(error.kind == .scopeClosed)
        }
    }

    @Test(arguments: [false, true])
    func lateSessionIsRevokedBeforeCloseReturns(ifPresent: Bool) async throws {
        guard #available(macOS 26, iOS 26, tvOS 26, watchOS 26, macCatalyst 26, visionOS 26, *) else {
            return
        }
        let account = DependencyKey<String>()
        let load = DependencyKey<Session>()
        let builder = ContainerBuilder()
        try builder.registerScopeInput(account)
        var first: Task<Void, Never>?
        var retained: AsyncProvider<String>?
        try builder.register(load, lifetime: .scoped) { scope in
            let id = try scope.resolve(account)
            if first == nil {
                first = Task.immediate { @MainActor in await scope.close() }
                #expect(scope.isClosed)
                let session = AsyncProvider.session(context: id) { $0 }
                retained = session.provider
                return session
            }
            return AsyncProvider.session(context: id) { $0 }
        }
        let root = builder.build()
        let a = try root.makeScope(with: account, value: "A")
        let b = try root.makeScope(with: account, value: "B")
        try expectClosed {
            if ifPresent { _ = try a.resolveIfPresent(load) } else { _ = try a.resolve(load) }
        }
        let provider = try #require(retained)
        await first?.value
        await #expect(throws: CancellationError.self) { try await provider() }
        await a.close()
        try expectClosed { _ = try a.resolveIfPresent(load) }
        let next = try root.makeScope(with: account, value: "A")
        #expect(next.id !== a.id)
        #expect(try await b.resolve(load).provider() == "B")
        #expect(try await next.resolve(load).provider() == "A")
        await b.close()
        await next.close()
    }

    @Test
    func reentrantCloseRejectsAssemblyEvenAfterSuccessfulBinding() async throws {
        guard #available(macOS 26, iOS 26, tvOS 26, watchOS 26, macCatalyst 26, visionOS 26, *) else {
            return
        }
        struct Model {
            static let key = DependencyKey<String>()
            @Injected(key)
            var account: String
        }
        let builder = ContainerBuilder()
        try builder.registerScopeInput(Model.key)
        let scope = try builder.build().makeScope(with: Model.key, value: "A")
        try expectClosed {
            _ = try scope.inject {
                let model = Model()
                let value = try model.$account.get()
                #expect(value == "A")
                Task.immediate { @MainActor in await scope.close() }
                return model
            }
        }
        await scope.close()
    }

    @Test(arguments: [Lifetime.factory, .singleton])
    func closedCallerCannotPublishGraphOrTransientResults(_ lifetime: Lifetime) async throws {
        guard #available(macOS 26, iOS 26, tvOS 26, watchOS 26, macCatalyst 26, visionOS 26, *) else {
            return
        }
        let key = DependencyKey<Int>()
        let builder = ContainerBuilder()
        weak var caller: Resolver?
        var calls = 0
        try builder.register(key, lifetime: lifetime) { _ in
            calls += 1
            if calls == 1, let caller {
                Task.immediate { @MainActor in await caller.close() }
            }
            return calls
        }
        let root = builder.build()
        let child = try root.makeScope()
        caller = child
        try expectClosed { _ = try child.resolve(key) }
        await child.close()
        #expect(try root.resolve(key) == (lifetime == .singleton ? 1 : 2))
    }

    private actor Delayed: ScopeResource {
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

    @Test
    func releaseOfSingletonFactoryCaptureCanCloseTheCallingScope() async throws {
        guard #available(macOS 26, iOS 26, tvOS 26, watchOS 26, macCatalyst 26, visionOS 26, *) else {
            return
        }
        final class Capture {
            var onRelease: (() -> Void)?
            deinit { onRelease?() }
        }
        let key = DependencyKey<Int>()
        let root: Resolver
        let caller: Resolver
        do {
            let capture = Capture()
            let builder = ContainerBuilder()
            try builder.register(key, lifetime: .singleton) { _ in
                withExtendedLifetime(capture) { 42 }
            }
            root = builder.build()
            caller = try root.makeScope()
            capture.onRelease = { [weak caller] in
                guard let caller else { return }
                Task.immediate { @MainActor in await caller.close() }
            }
        }
        try expectClosed { _ = try caller.resolve(key) }
        #expect(caller.isClosed)
        await caller.close()
        #expect(try root.resolve(key) == 42)
        await root.close()
    }

    @Test
    func overlappingClosuresWaitForNestedFactoriesAndDiscardedBindings() async throws {
        guard #available(macOS 26, iOS 26, tvOS 26, watchOS 26, macCatalyst 26, visionOS 26, *) else {
            return
        }
        struct Missing {
            static let key = DependencyKey<Int>()
            @Injected(key)
            var value: Int
        }
        let (began, start) = AsyncStream<Void>.makeStream()
        let (waiting, release) = AsyncStream<Void>.makeStream()
        let late = Delayed(start, waiting)
        let inner = DependencyKey<Session>()
        let outer = DependencyKey<Delayed>()
        let builder = ContainerBuilder()
        var closes: [Task<Bool, Never>] = []
        var retained: AsyncProvider<String>?
        try builder.register(inner, lifetime: .scoped) { scope in
            for _ in 0..<2 {
                let task = Task.immediate { @MainActor in
                    await scope.close()
                    return await late.finished
                }
                closes.append(task)
            }
            let session = AsyncProvider.session(context: "A") { $0 }
            retained = session.provider
            return session
        }
        try builder.register(outer, lifetime: .scoped) { scope in
            try expectClosed { _ = try scope.resolve(inner) }
            _ = Missing()
            return late
        }
        let scope = builder.build()
        try expectClosed { _ = try scope.resolve(outer) }
        let timeout = Task {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            Issue.record("Late resource never started invalidation.")
            start.finish()
        }
        defer { timeout.cancel() }
        for await _ in began {}
        #expect(await late.calls == 1)
        #expect(closes.count == 2)
        closes.first?.cancel()
        release.finish()
        for task in closes { #expect(await task.value) }
        await scope.close()
        #expect(await late.calls == 1)
        let provider = try #require(retained)
        await #expect(throws: CancellationError.self) { try await provider() }
    }

    @Test
    func retainedScopeReleasesLateNonResourceAndInput() async throws {
        guard #available(macOS 26, iOS 26, tvOS 26, watchOS 26, macCatalyst 26, visionOS 26, *) else {
            return
        }
        final class Token {}
        let input = DependencyKey<Token>()
        let result = DependencyKey<Token>()
        let builder = ContainerBuilder()
        weak var late: Token?
        try builder.registerScopeInput(input)
        try builder.register(result, lifetime: .scoped) { scope in
            Task.immediate { @MainActor in await scope.close() }
            let token = Token()
            late = token
            return token
        }
        let scope = try builder.build().makeScope(with: input, value: Token())
        weak var original: Token?
        original = try scope.resolve(input)
        #expect(original != nil)
        try expectClosed { _ = try scope.resolve(result) }
        await scope.close()
        #expect(late == nil)
        #expect(original == nil)
        #expect(scope.isClosed)
    }
}
