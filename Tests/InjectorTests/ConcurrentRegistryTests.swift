// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Dispatch
import Foundation
import InjectorUI
import Testing

@Suite
struct ConcurrentRegistryTests {
    private final class Service: Sendable {}
    private enum Failure: Error { case timeout }

    // Dedicated threads can rendezvous even on a single-worker cooperative executor.
    // Only the result array is mutable and every access is under lock.
    private final class Reads: @unchecked Sendable {
        private let lock = NSLock()
        private let finished = DispatchGroup()
        private var results: [Result<Service, any Error>] = []

        func start(_ read: @escaping @Sendable () throws -> Service) {
            finished.enter()
            Thread.detachNewThread { [self] in
                defer { finished.leave() }
                let result = Result { try read() }
                lock.lock()
                results.append(result)
                lock.unlock()
            }
        }

        func collect() throws -> [Service] {
            guard finished.wait(timeout: .now() + 5) == .success else { throw Failure.timeout }
            lock.lock()
            let snapshot = results
            lock.unlock()
            return try snapshot.map { try $0.get() }
        }
    }

    @Test
    func concurrentFirstReadsPublishOneFactoryResult() throws {
        let dependencies = DependencyInjector()
        defer { withExtendedLifetime(dependencies) {} }
        let started = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchGroup()
        release.enter()
        try dependencies.inject(for: .factory) { _ -> Service in
            entered.signal()
            guard release.wait(timeout: .now() + 10) == .success else { throw Failure.timeout }
            return Service()
        }
        let property = Injector<Service>(using: dependencies)
        let reads = Reads()
        let count = 8
        for _ in 0..<count {
            reads.start {
                started.signal()
                return try property.projectedValue.get()
            }
        }
        let deadline = DispatchTime.now() + 5
        let ready = (0..<count).allSatisfy { _ in started.wait(timeout: deadline) == .success }
        let building = entered.wait(timeout: deadline)
        release.leave()
        #expect(ready && building == .success)
        let values = try reads.collect()
        #expect(values.count == count)
        let cached = try property.projectedValue.get()
        #expect(values.allSatisfy { $0 === cached })
        #expect(entered.wait(timeout: .now()) == .timedOut)
    }

    @Test
    func independentLookupsCanOverlapWhileTheRegistrationChanges() throws {
        let dependencies = DependencyInjector()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchGroup()
        release.enter()
        try dependencies.inject(for: .factory) { _ -> Service in
            entered.signal()
            guard release.wait(timeout: .now() + 10) == .success else { throw Failure.timeout }
            return Service()
        }
        let reads = Reads()
        for _ in 0..<2 {
            reads.start { try dependencies.extractThrows() }
        }
        let deadline = DispatchTime.now() + 5
        let overlapping = (0..<2).allSatisfy { _ in entered.wait(timeout: deadline) == .success }
        let replacement = Service()
        let updated = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            dependencies.eject(type: Service.self)
            dependencies.inject { _ in replacement }
            updated.signal()
        }
        let changedBeforeRelease = updated.wait(timeout: deadline)
        release.leave()
        #expect(overlapping)
        try #require(changedBeforeRelease == .success)
        let originals = try reads.collect()
        try #require(originals.count == 2)
        #expect(originals[0] !== originals[1])
        #expect(originals.allSatisfy { $0 !== replacement })
        let current: Service = try dependencies.extractThrows()
        #expect(current === replacement)
    }

    @Test
    func crossThreadWaitCycleFailsForBothReadersAndCanRetry() throws {
        let left = DependencyInjector()
        let right = DependencyInjector()
        let a = Injector<Service>(using: left)
        let b = Injector<Int>(using: right)
        let ready = DispatchGroup()
        ready.enter()
        ready.enter()
        let calls = RegistryCallCounter()
        @Sendable
        func rendezvous() throws {
            guard calls.increment() <= 2 else { throw Failure.timeout }
            ready.leave()
            guard ready.wait(timeout: .now() + 3) == .success else { throw Failure.timeout }
        }
        try left.inject(for: .factory) { _ -> Service in
            try rendezvous()
            _ = try b.projectedValue.get()
            return Service()
        }
        try right.inject(for: .factory) { _ -> Int in
            try rendezvous()
            _ = try a.projectedValue.get()
            return 1
        }
        let reads = Reads()
        for first in [true, false] {
            reads.start {
                do {
                    if first {
                        _ = try a.projectedValue.get()
                    } else {
                        _ = try b.projectedValue.get()
                    }
                    throw Failure.timeout
                } catch InjectionError.circularDependency {
                    return Service()
                }
            }
        }
        #expect(try reads.collect().count == 2)
        #expect(calls.value == 2)
        let restored = Service()
        left.inject { _ in restored }
        right.inject { _ in 42 }
        #expect(try a.projectedValue.get() === restored)
        #expect(try b.projectedValue.get() == 42)
    }

    @Test
    func recursiveReadOfTheSamePropertyFailsWithoutBlocking() throws {
        let dependencies = DependencyInjector()
        let property = Injector<Service>(using: dependencies)
        try dependencies.inject(for: .factory) { _ in try property.projectedValue.get() }
        let reads = Reads()
        reads.start {
            do {
                return try property.projectedValue.get()
            } catch InjectionError.circularDependency {
                return Service()
            }
        }
        #expect(try reads.collect().count == 1)
        withExtendedLifetime(dependencies) {}
    }
}
