// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Dispatch
import Foundation
import Injector
import Testing

@Suite
struct AsyncDependencyTests {
    // These tests deliberately block a third-party cancellation handler or deinitializer.
    // Run each job on its own thread so a blocked cleanup cannot also block unrelated
    // actor jobs scheduled on this executor or occupy the last cooperative worker.
    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    private final class CleanupExecutor: TaskExecutor {
        func enqueue(_ job: consuming ExecutorJob) {
            let pending = UnownedJob(job)
            Thread.detachNewThread { [self] in
                pending.runSynchronously(on: asUnownedTaskExecutor())
            }
        }
    }

    private func startBlockingCleanup<Value>(
        _ session: AsyncProvider<Value>.Session
    ) -> Task<Void, Never> {
        if #available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *) {
            return Task(executorPreference: CleanupExecutor()) { await session.invalidate() }
        }
        return Task { await session.invalidate() }
    }

    private actor Peer {
        private var provider: AsyncProvider<Int>?

        func set(_ provider: AsyncProvider<Int>?) { self.provider = provider }

        func read() async throws -> Int {
            guard let provider else { return 42 }
            return try await provider()
        }
    }

    @Test(arguments: [false, true])
    func independentlyStartedProvidersRejectCyclesAndCanRetry(reverse: Bool) async throws {
        let x = Peer()
        let y = Peer()
        let (readyX, startX) = AsyncStream<Void>.makeStream()
        let (readyY, startY) = AsyncStream<Void>.makeStream()
        // Neither factory can request its peer until both attempts are running.
        let a = AsyncProvider.session(context: x) { target in
            startX.finish()
            for await _ in readyY {}
            return try await target.read()
        }
        let b = AsyncProvider.session(context: y) { target in
            startY.finish()
            for await _ in readyX {}
            return try await target.read()
        }
        await x.set(b.provider)
        await y.set(a.provider)
        let timeout = Task {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            Issue.record("Independently started attempts waited for one another.")
            await a.invalidate()
            await b.invalidate()
        }
        defer { timeout.cancel() }
        let pair = reverse ? [b.provider, a.provider] : [a.provider, b.provider]
        let tasks = pair.map { provider in Task { try await provider() } }
        for task in tasks {
            do {
                _ = try await task.value
                Issue.record("The active wait cycle succeeded.")
            } catch let error as ResolutionError {
                #expect(error.kind == .circularDependency)
                #expect(error.path.count == 3)
                #expect(error.path.first == error.path.last)
                #expect(Set(error.path).count == 2)
            }
        }
        await x.set(nil)
        await y.set(nil)
        #expect(try await a.provider() == 42)
        #expect(try await b.provider() == 42)
    }

    @Test
    func cycleAcrossThreeResultTypesHasOneIdentifierPerAttempt() async throws {
        let target = Peer()
        let inner = AsyncProvider.shared { String(try await target.read()) }
        let middle = AsyncProvider.shared { try await inner().utf8.count == 2 }
        let outer = AsyncProvider.session(context: middle) { check in try await check() ? 1 : 0 }
        await target.set(outer.provider)
        let timeout = Task {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            Issue.record("A cycle through multiple result types went undetected.")
            await outer.invalidate()
        }
        defer { timeout.cancel() }
        do {
            _ = try await outer.provider()
            Issue.record("Expected a dependency cycle.")
        } catch let error as ResolutionError {
            #expect(error.kind == .circularDependency)
            #expect(error.path.count == 4)
            #expect(Set(error.path).count == 3)
            #expect(error.path.first == error.path.last)
        }
        await target.set(nil)
        #expect(try await outer.provider() == 1)
    }

    @Test
    func aChildCanOutliveItsOriginatingAttempt() async throws {
        let (work, release) = AsyncStream<Void>.makeStream()
        let leaf = AsyncProvider.shared { 7 }
        let parent = AsyncProvider.shared {
            Task {
                for await _ in work {}
                return try await leaf()
            }
        }
        let child = try await parent()
        release.finish()
        #expect(try await child.value == 7)
    }

    enum Prefetch: Sendable, CaseIterable {
        case inherited, independent, cancelled
    }

    @Test(arguments: Prefetch.allCases)
    func backgroundPrefetchCanCallBackIntoItsOrigin(_ mode: Prefetch) async throws {
        let link = Peer()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (holdOrigin, release) = AsyncStream<Void>.makeStream()
        let (handles, publish) = AsyncStream<Task<Int, Error>>.makeStream()
        let dependent = AsyncProvider.session(context: link) { target in
            signal.finish()
            return try await target.read() + 1
        }
        let origin = AsyncProvider.shared {
            // Only the external owner receives the handle. The factory never awaits it.
            let work: Task<Int, Error>
            if mode == .inherited {
                work = Task { try await dependent.provider() }
            } else {
                work = Task.detached(priority: .utility) { try await dependent.provider() }
            }
            publish.yield(work)
            publish.finish()
            for await _ in holdOrigin {}
            return 42
        }
        await link.set(origin)
        let first = Task { try await origin() }
        let timeout = Task {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            Issue.record("The prefetch did not resolve while its origin was held.")
            publish.finish()
            signal.finish()
            release.finish()
            await dependent.invalidate()
        }
        defer {
            timeout.cancel()
            release.finish()
        }
        var iterator = handles.makeAsyncIterator()
        let prefetch = try #require(await iterator.next())
        for await _ in started {}
        // Keep the originating attempt active until the callback has started. The
        // inherited task adds a conservative edge. Independent work has no such edge.
        switch mode {
        case .inherited:
            do {
                _ = try await prefetch.value
                Issue.record("An inherited wait lost its originating attempt.")
            } catch let error as ResolutionError {
                #expect(error.kind == .circularDependency)
                #expect(error.path.count == 3)
            }
        case .independent:
            break
        case .cancelled:
            prefetch.cancel()
            await #expect(throws: CancellationError.self) { try await prefetch.value }
        }
        release.finish()
        #expect(try await first.value == 42)
        if mode == .independent { #expect(try await prefetch.value == 43) }
        // A failed attempt can retry and a cancelled prefetch leaves shared work alive.
        #expect(try await dependent.provider() == 43)
        await dependent.invalidate()
        await #expect(throws: CancellationError.self) { try await dependent.provider() }
        await link.set(nil)
    }

    @Test
    func cancelledWaitIsRemovedBeforeTheDependentCanCallBack() async throws {
        let link = Peer()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (cancelled, didCancel) = AsyncStream<Void>.makeStream()
        let (callingBack, callback) = AsyncStream<Void>.makeStream()
        let (finishA, release) = AsyncStream<Void>.makeStream()
        let b = AsyncProvider.shared {
            signal.finish()
            for await _ in cancelled {}
            callback.finish()
            return try await link.read()
        }
        let a = AsyncProvider.shared {
            let nested = Task { try await b() }
            for await _ in started {}
            nested.cancel()
            await #expect(throws: CancellationError.self) { try await nested.value }
            didCancel.finish()
            for await _ in finishA {}
            return 42
        }
        await link.set(a)
        let timeout = Task {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            Issue.record("A cancelled nested wait blocked its callback.")
            signal.finish()
            didCancel.finish()
            callback.finish()
            release.finish()
        }
        defer { timeout.cancel() }
        let first = Task { try await a() }
        for await _ in callingBack {}
        // At this point A depends only on this controller, so B can safely wait for A.
        let second = Task { try await b() }
        release.finish()
        #expect(try await first.value == 42)
        #expect(try await second.value == 42)
        await link.set(nil)
    }

    @Test
    func slowCancellationHandlerDoesNotHoldTheResource() async {
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (cancelling, didCancel) = AsyncStream<Void>.makeStream()
        let (work, finish) = AsyncStream<Void>.makeStream()
        // Cancelling the factory must not resume its stream waiter while the synchronous
        // cancellation handler is still running and the task holds its cancellation lock.
        let gate = Task { for await _ in work {} }
        let release = DispatchSemaphore(value: 0)
        let owner = AsyncProvider.session(context: 1) { value in
            await withTaskCancellationHandler {
                signal.finish()
                await gate.value
                return value
            } onCancel: {
                didCancel.finish()
                // A third-party operation can synchronously wait for its own cleanup.
                if release.wait(timeout: .now() + 3) == .timedOut {
                    Issue.record("A cancellation handler blocked pending or future calls.")
                }
            }
        }
        let pending = Task { try await owner.provider() }
        for await _ in started {}
        let logout = startBlockingCleanup(owner)
        for await _ in cancelling {}
        await #expect(throws: CancellationError.self) { try await pending.value }
        await #expect(throws: CancellationError.self) { try await owner.provider() }
        await owner.invalidate()
        release.signal()
        finish.finish()
        await logout.value
    }
}

extension AsyncDependencyTests {
    @Test
    func removingOneOfTwoNestedWaitsRetainsTheOtherDependency() async throws {
        let link = Peer()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (attaching, attach) = AsyncStream<Void>.makeStream()
        let (work, release) = AsyncStream<Void>.makeStream()
        let b = AsyncProvider.session(context: link) { target in
            signal.finish()
            for await _ in work {}
            return try await target.read()
        }
        let a = AsyncProvider.shared {
            let first = Task { try await b.provider() }
            for await _ in started {}
            let second = Task {
                attach.finish()
                return try await b.provider()
            }
            for await _ in attaching {}
            first.cancel()
            await #expect(throws: CancellationError.self) { try await first.value }
            release.finish()
            return try await second.value
        }
        await link.set(a)
        let timeout = Task {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            Issue.record("Cancelling one child removed the dependency of the other.")
            await b.invalidate()
        }
        defer { timeout.cancel() }
        do {
            _ = try await a()
            Issue.record("The remaining nested wait formed a cycle.")
        } catch let error as ResolutionError {
            #expect(error.kind == .circularDependency)
        }
        await link.set(nil)
    }

    @Test
    func sharedLeafAcrossMultipleActiveFactoriesIsAcyclic() async throws {
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (work, finish) = AsyncStream<Void>.makeStream()
        let leaf = AsyncProvider.shared {
            signal.finish()
            for await _ in work {}
            return 10
        }
        let left = AsyncProvider.shared { try await leaf() + 1 }
        let right = AsyncProvider.shared { try await leaf() + 2 }
        let top = AsyncProvider.shared {
            async let x = left()
            async let y = right()
            return try await x + y
        }
        let pending = Task { try await top() }
        for await _ in started {}
        finish.finish()
        #expect(try await pending.value == 23)
        #expect(try await leaf() == 10)
    }

    @Test(arguments: [false, true])
    func explicitPriorityAppliesEvenWhenAPrefetchStartsWork(session: Bool) async throws {
        let (started, signal) = AsyncStream<Void>.makeStream()
        let factory: @Sendable () async throws -> TaskPriority = {
            let priority = Task.currentPriority
            signal.finish()
            return priority
        }
        let provider: AsyncProvider<TaskPriority>
        if session {
            provider =
                AsyncProvider.session(context: 1, priority: .high) { _ in try await factory() }.provider
        } else {
            provider = AsyncProvider.shared(priority: .high, factory)
        }
        let prefetch = Task.detached(priority: .background) { try await provider() }
        for await _ in started {}
        #expect(try await prefetch.value == .high)
        #expect(try await provider() == .high)
    }
}

extension AsyncDependencyTests {
    private final class Cleanup: Error {
        let executing: AsyncStream<Void>.Continuation
        let release: DispatchSemaphore

        init(_ executing: AsyncStream<Void>.Continuation, _ release: DispatchSemaphore) {
            self.executing = executing
            self.release = release
        }

        deinit {
            executing.finish()
            if release.wait(timeout: .now() + 3) == .timedOut {
                Issue.record("Releasing client state blocked provider bookkeeping.")
            }
        }
    }

    @Test(arguments: [false, true])
    func releasingClientStateDuringInvalidationDoesNotBlockOtherProviders(prewarm: Bool) async throws {
        let (executing, signal) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let session = AsyncProvider.session(context: Cleanup(signal, release)) { $0 }
        if prewarm { _ = try await session.provider() }
        let logout = startBlockingCleanup(session)
        let timeout = Task {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            Issue.record("The provider retained closed state.")
            signal.finish()
            release.signal()
        }
        defer { timeout.cancel() }
        for await _ in executing {}
        let other = AsyncProvider.shared { 7 }
        #expect(try await other() == 7)
        await #expect(throws: CancellationError.self) { try await session.provider() }
        release.signal()
        await logout.value
    }
}

extension AsyncDependencyTests {
    // Park only the requester, leaving the factory and the test free to run. Once
    // the next job is enqueued its continuation already owns the factory result.
    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    private final class ReplyExecutor: TaskExecutor {
        private let queue = DispatchQueue(label: "InjectorTests.reply")
        private let queued = DispatchSemaphore(value: 0)
        private let release = DispatchSemaphore(value: 0)

        func enqueue(_ job: consuming ExecutorJob) {
            let pending = UnownedJob(job)
            queued.signal()
            queue.async { [self] in
                pending.runSynchronously(on: asUnownedTaskExecutor())
            }
        }

        func parkReply(finishing factory: AsyncStream<Void>.Continuation) async -> Bool {
            await withCheckedContinuation { continuation in
                // Run after all requester jobs leading up to the factory. Neither
                // bounded semaphore wait occupies a Swift cooperative worker.
                queue.async { [self] in
                    while queued.wait(timeout: .now()) == .success {}
                    factory.finish()
                    let received = queued.wait(timeout: .now() + 3) == .success
                    continuation.resume(returning: received)
                    if release.wait(timeout: .now() + 3) == .timedOut {
                        Issue.record("The requester was not released after the reply was queued.")
                    }
                }
            }
        }

        func resume() { release.signal() }
    }

    enum DeliveryRace: CaseIterable, Sendable {
        case logoutAfterSuccess, cancellationAfterFailure
    }

    @Test(.serialized, arguments: DeliveryRace.allCases)
    func discardingAnUndeliveredReplyDoesNotBlockOtherProviders(_ race: DeliveryRace) async throws {
        guard #available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *) else { return }
        let executor = ReplyExecutor()
        let (started, start) = AsyncStream<Void>.makeStream()
        let (gate, finish) = AsyncStream<Void>.makeStream()
        let (dropping, dropped) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let owner = AsyncProvider.session(context: race) { mode in
            start.finish()
            for await _ in gate {}
            let payload = Cleanup(dropped, release)
            if mode == .cancellationAfterFailure { throw payload }
            return payload
        }
        let other = AsyncProvider.shared { 11 }
        #expect(try await other() == 11)
        let request = Task(executorPreference: executor) { _ = try await owner.provider() }
        let timeout = Task {
            try await Task.sleep(nanoseconds: 5_000_000_000)
            Issue.record("The undelivered reply was not discarded.")
            start.finish()
            finish.finish()
            dropped.finish()
            release.signal()
            executor.resume()
            await owner.invalidate()
        }
        defer {
            timeout.cancel()
            release.signal()
        }
        for await _ in started {}
        let queued = await executor.parkReply(finishing: finish)
        if race == .logoutAfterSuccess {
            await owner.invalidate()
        } else {
            request.cancel()
        }
        executor.resume()
        try #require(queued)
        for await _ in dropping {}
        // The independent provider must complete before the last reference
        // to the discarded result can finish deinitializing.
        #expect(try await other() == 11)
        release.signal()
        await #expect(throws: CancellationError.self) { try await request.value }
        await owner.invalidate()
        await #expect(throws: CancellationError.self) { try await owner.provider() }
    }
}
