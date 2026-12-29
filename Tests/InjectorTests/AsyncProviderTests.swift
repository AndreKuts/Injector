// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import Testing

@Suite
struct AsyncProviderTests {
    private actor Counter {
        var count = 0

        func next() -> Int {
            count += 1
            return count
        }
    }

    private enum Failure: Error { case offline }

    @Test
    func registersProviderWithResolvedInputs() async throws {
        let builder = ContainerBuilder()
        let counterKey = DependencyKey<Counter>()
        let providerKey = DependencyKey<AsyncProvider<Int>>()
        try builder.register(counterKey, instance: Counter())
        try builder.register(providerKey) { graph in
            let counter = try graph.resolve(counterKey)
            return AsyncProvider { await counter.next() }
        }
        let provider = try builder.build().resolve(providerKey)
        #expect(try await provider() == 1)
        #expect(try await provider() == 2)
    }

    @Test
    func concurrentWaitersShareWorkAndCacheSuccess() async throws {
        let counter = Counter()
        let provider = AsyncProvider.shared { await counter.next() }
        try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<64 {
                group.addTask { try await provider() }
            }
            for try await result in group { #expect(result == 1) }
        }
        #expect(try await provider() == 1)
        #expect(await counter.count == 1)
    }

    @Test
    func failureIsRetried() async throws {
        let counter = Counter()
        let provider = AsyncProvider.shared {
            let value = await counter.next()
            if value == 1 { throw Failure.offline }
            return value
        }
        await #expect(throws: Failure.self) { try await provider() }
        #expect(try await provider() == 2)
        #expect(try await provider() == 2)
    }

    @Test(arguments: [false, true])
    func cancelledCallerSkipsWorkAndCachedResults(prewarm: Bool) async throws {
        let counter = Counter()
        let provider = AsyncProvider.shared { await counter.next() }
        if prewarm { #expect(try await provider() == 1) }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await provider()
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(await counter.count == (prewarm ? 1 : 0))
        #expect(try await provider() == 1)
    }

    @Test
    func cancellingWaiterDoesNotCancelSharedResource() async throws {
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (gate, release) = AsyncStream<Void>.makeStream()
        let provider = AsyncProvider.shared {
            signal.finish()
            for await _ in gate {}
            try Task.checkCancellation()
            return 5
        }
        let first = Task { try await provider() }
        for await _ in started {}
        first.cancel()
        release.finish()
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(try await provider() == 5)
    }
}

extension AsyncProviderTests {
    private final class Capture: Sendable {
        let number = 19
        let released: AsyncStream<Void>.Continuation

        init(released: AsyncStream<Void>.Continuation) { self.released = released }

        deinit { released.finish() }
    }

    @Test
    func sharedProviderReleasesFactoryAfterSuccess() async throws {
        let (released, signal) = AsyncStream<Void>.makeStream()
        weak var captured: Capture?
        let provider: AsyncProvider<Int>
        do {
            let object = Capture(released: signal)
            captured = object
            provider = .shared { object.number }
        }
        #expect(captured != nil)
        #expect(try await provider() == 19)
        // Synchronize with deinit. The timeout only bounds a failing test.
        let timeout = Task {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            Issue.record("The shared provider retained its completed factory.")
            signal.finish()
        }
        for await _ in released {}
        timeout.cancel()
        _ = await timeout.result
        #expect(captured == nil)
        #expect(try await provider() == 19)
    }

    @Test
    func cancellationDoesNotWaitForSharedFactory() async throws {
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (gate, release) = AsyncStream<Void>.makeStream()
        let counter = Counter()
        let provider = AsyncProvider.shared {
            let number = await counter.next()
            signal.finish()
            for await _ in gate {}
            return number
        }
        let cancelled = Task { try await provider() }
        for await _ in started {}
        let survivor = Task { try await provider() }
        // Bound the wait even if the implementation regresses.
        let timeout = Task {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            Issue.record("The cancelled waiter did not leave before the shared work finished.")
            release.finish()
        }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        timeout.cancel()
        _ = await timeout.result
        release.finish()
        #expect(try await survivor.value == 1)
        #expect(try await provider() == 1)
    }

    @Test
    func retriesAfterFailureEvenWhenAllPreviousWaitersCancelled() async throws {
        let counter = Counter()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (gate, release) = AsyncStream<Void>.makeStream()
        let provider = AsyncProvider.shared {
            let count = await counter.next()
            if count == 1 {
                signal.finish()
                for await _ in gate {}
                throw Failure.offline
            }
            return count
        }
        let first = Task { try await provider() }
        let timeout = Task {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            Issue.record("The only waiter could not leave the pending attempt.")
            signal.finish()
            release.finish()
        }
        defer { timeout.cancel() }
        for await _ in started {}
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        release.finish()
        // A caller can join the finishing attempt or start the retry.
        do { _ = try await provider() } catch Failure.offline {}
        #expect(try await provider() == 2)
    }

    @Test
    func concurrentCancellationPreservesOtherWaitersAndCachedValue() async throws {
        let (gate, release) = AsyncStream<Void>.makeStream()
        let counter = Counter()
        let provider = AsyncProvider.shared {
            let number = await counter.next()
            for await _ in gate {}
            return number
        }
        let tasks = (0..<64).map { _ in Task { try await provider() } }
        for index in tasks.indices where index.isMultiple(of: 2) {
            tasks[index].cancel()
        }
        release.finish()
        for (index, task) in tasks.enumerated() {
            if index.isMultiple(of: 2) {
                await #expect(throws: CancellationError.self) { try await task.value }
            } else {
                #expect(try await task.value == 1)
            }
        }
        #expect(try await provider() == 1)
        #expect(await counter.count == 1)
    }
}
