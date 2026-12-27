// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import Testing

@Suite
struct ProviderIsolationTests {
    private enum Failure: Error { case offline }

    private actor Counter {
        private(set) var count = 0
        private(set) var wasCancelled: Bool?

        func next() -> Int {
            count += 1
            return count
        }

        func recordCancellation() { wasCancelled = Task.isCancelled }
    }

    private final class Capture: Sendable {
        let release: AsyncStream<Void>.Continuation

        init(_ release: AsyncStream<Void>.Continuation) { self.release = release }

        deinit { release.finish() }
    }

    private static let caller = TaskLocal(wrappedValue: "unset")

    @Test
    func sharedDoesNotCaptureTheFirstCallersTaskLocals() async throws {
        let provider = AsyncProvider.shared { Self.caller.wrappedValue }
        let a = try await Self.caller.withValue("A") { try await provider() }
        let b = try await Self.caller.withValue("B") { try await provider() }
        #expect(a == "unset" && b == "unset")
    }

    @Test
    func sessionsShareOnlyWithinTheirExplicitContext() async throws {
        let count = Counter()
        func session(for account: String) -> AsyncProvider<String>.Session {
            AsyncProvider.session(context: account) { id in
                _ = await count.next()
                return id + "-" + Self.caller.wrappedValue
            }
        }

        let a = session(for: "A")
        let b = session(for: "B")
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<32 {
                group.addTask {
                    let useA = index.isMultiple(of: 2)
                    let provider = useA ? a.provider : b.provider
                    let value = try await Self.caller.withValue("unrelated") { try await provider() }
                    #expect(value == (useA ? "A-unset" : "B-unset"))
                }
            }
            try await group.waitForAll()
        }
        let copy = a.provider
        await a.invalidate()
        await #expect(throws: CancellationError.self) { try await copy() }
        #expect(try await b.provider() == "B-unset")
        #expect(await count.count == 2)
    }

    @Test(arguments: [false, true])
    func invalidationReleasesIdleContextOrCachedValue(prewarm: Bool) async throws {
        let (released, signal) = AsyncStream<Void>.makeStream()
        let owner = AsyncProvider.session(context: Capture(signal)) { $0 }
        if prewarm { _ = try await owner.provider() }
        await owner.invalidate()
        await owner.invalidate()
        let timeout = Task {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            Issue.record("Invalidating the session did not release the value.")
            signal.finish()
        }
        defer { timeout.cancel() }
        for await _ in released {}
        await #expect(throws: CancellationError.self) { try await owner.provider() }
    }

    @Test(arguments: [false, true])
    func logoutStopsWaitersAndDiscardsLateCompletion(fails: Bool) async {
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (paused, release) = AsyncStream<Void>.makeStream()
        let (released, finish) = AsyncStream<Void>.makeStream()
        // This independent gate deliberately ignores cancellation of the factory task.
        let gate = Task { for await _ in paused {} }
        let count = Counter()
        let owner = AsyncProvider.session(context: Capture(finish)) { _ in
            let attempt = await count.next()
            signal.finish()
            await gate.value
            await count.recordCancellation()
            if fails { throw Failure.offline }
            return attempt
        }
        let timeout = Task {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            Issue.record("Logout blocked on the factory or retained the invalidated attempt.")
            signal.finish()
            release.finish()
            finish.finish()
        }
        defer { timeout.cancel() }
        let waiters = (0..<16).map { _ in Task { try await owner.provider() } }
        for await _ in started {}
        waiters[0].cancel()
        await owner.invalidate()
        for waiter in waiters {
            await #expect(throws: CancellationError.self) { try await waiter.value }
        }
        release.finish()
        // The operation has released its last capture after publishing or discarding its result.
        for await _ in released {}
        await #expect(throws: CancellationError.self) { try await owner.provider() }
        #expect(await count.count == 1)
        #expect(await count.wasCancelled == true)
    }

    @Test
    func cancellingAllWaitersStillAllowsTheOwnerToRetryAfterFailure() async throws {
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (paused, release) = AsyncStream<Void>.makeStream()
        let count = Counter()
        let owner = AsyncProvider.session(context: count) { attempts in
            let attempt = await attempts.next()
            if attempt == 1 {
                signal.finish()
                for await _ in paused {}
                await attempts.recordCancellation()
                try Task.checkCancellation()
                throw Failure.offline
            }
            return attempt
        }
        let timeout = Task {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            Issue.record("A cancelled waiter remained attached to the factory.")
            signal.finish()
            release.finish()
        }
        defer { timeout.cancel() }
        let pending = Task { try await owner.provider() }
        for await _ in started {}
        pending.cancel()
        await #expect(throws: CancellationError.self) { try await pending.value }
        release.finish()
        do { _ = try await owner.provider() } catch Failure.offline {}
        #expect(try await owner.provider() == 2)
        #expect(await count.count == 2)
        #expect(await count.wasCancelled == false)
    }
}

extension ProviderIsolationTests {
    private actor Link {
        var next: AsyncProvider<Int>?
        func connect(_ provider: AsyncProvider<Int>?) { next = provider }
        func load() async throws -> Int { try await next?() ?? 12 }
    }

    @Test(arguments: [false, true])
    func reentrantAttemptFailsInsteadOfWaitingForItself(indirect: Bool) async throws {
        let link = Link()
        let owner = AsyncProvider.session(context: link) { link in
            if indirect {
                let nested = AsyncProvider.shared { String(try await link.load()) }
                return Int(try await nested()) ?? 0
            }
            return try await link.load()
        }
        await link.connect(owner.provider)
        let timeout = Task {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            Issue.record("A provider waited for its own active attempt.")
            await owner.invalidate()
        }
        defer { timeout.cancel() }
        do {
            _ = try await owner.provider()
            Issue.record("Expected a cycle.")
        } catch let error as ResolutionError {
            #expect(error.kind == .circularDependency)
            #expect(error.path.count == (indirect ? 3 : 2))
            #expect(error.path.first == error.path.last)
        }
        await link.connect(nil)
        #expect(try await owner.provider() == 12)
    }
}

extension ProviderIsolationTests {
    @Test
    func cancellationBeforeFactoryFailureWinsForTheCancelledWaiter() async {
        for _ in 0..<64 {
            let (started, signal) = AsyncStream<Void>.makeStream()
            let (gate, release) = AsyncStream<Void>.makeStream()
            let shared = AsyncProvider<Int>.shared {
                signal.finish()
                for await _ in gate {}
                throw Failure.offline
            }
            let pending = Task { try await shared() }
            for await _ in started {}
            pending.cancel()
            release.finish()
            await #expect(throws: CancellationError.self) { try await pending.value }
        }
    }
}
