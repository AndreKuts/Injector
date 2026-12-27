// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import Testing

@Suite
struct GraphLifetimeTests {
    private final class Session {}
    private struct Deferred {
        let read: () throws -> Session?
    }

    @Test(arguments: [false, true])
    func singletonCannotReadFirstSessionAfterConstruction(weakCapture: Bool) throws {
        let sessionKey = DependencyKey<Session>()
        let deferredKey = DependencyKey<Deferred>()
        let builder = ContainerBuilder()
        try builder.register(sessionKey, lifetime: .scoped) { _ in Session() }
        try builder.register(deferredKey, lifetime: .singleton) { resolver in
            if weakCapture {
                return Deferred { [weak resolver] in try resolver?.resolve(sessionKey) }
            }
            return Deferred { try resolver.resolveIfPresent(sessionKey) }
        }

        let root = builder.build()
        let second = try root.makeScope()
        weak var previous: Session?
        do {
            let first = try root.makeScope()
            previous = try first.resolve(sessionKey)
            _ = try first.resolve(deferredKey)
            let deferred = try second.resolve(deferredKey)
            try withExtendedLifetime(first) {
                #expect(try second.resolve(sessionKey) !== previous)
                do {
                    _ = try deferred.read()
                    Issue.record("A singleton accessed the first session.")
                } catch let error as ResolutionError {
                    #expect(error.kind == .scopeViolation)
                }
            }
        }
        #expect(previous == nil)
    }

    @Test
    func deferredAccessThroughIntermediateFactoryAndNewScopeStaysRestricted() throws {
        let sessionKey = DependencyKey<Session>()
        let deferredKey = DependencyKey<Deferred>()
        let helper = DependencyKey<Deferred>()
        let builder = ContainerBuilder()
        try builder.register(sessionKey, lifetime: .scoped) { _ in Session() }
        try builder.register(helper) { resolver in
            Deferred { try resolver.makeScope().resolve(sessionKey) }
        }
        try builder.register(deferredKey, lifetime: .singleton) { resolver in
            try resolver.resolve(helper)
        }
        let graph = builder.build()
        let shared = try graph.resolve(deferredKey)
        #expect(throws: ResolutionError.self) { try shared.read() }
        let local = try graph.resolve(helper)
        #expect(try local.read() != nil)
    }

    @Test
    func retainedFactoryResolverDoesNotRetainGraphOrSession() throws {
        let sessionKey = DependencyKey<Session>()
        let deferredKey = DependencyKey<Deferred>()
        weak var session: Resolver?
        weak var token: Session?
        var deferred: Deferred?
        do {
            let builder = ContainerBuilder()
            try builder.register(sessionKey, lifetime: .singleton) { _ in Session() }
            try builder.register(deferredKey, lifetime: .singleton) { resolver in
                Deferred { try resolver.resolve(sessionKey) }
            }
            let graph = try builder.build().makeScope()
            session = graph
            deferred = try graph.resolve(deferredKey)
            token = try graph.resolve(sessionKey)
            try withExtendedLifetime(graph) { () throws -> Void in
                let resolved = try deferred?.read()
                #expect(resolved === token)
            }
        }
        #expect(session == nil)
        #expect(token == nil)
        #expect(throws: ResolutionError.self) { try deferred?.read() }
    }

    @Test
    func singletonDropsFactoryAfterFirstSuccessOnly() throws {
        let number = DependencyKey<Int>()
        weak var capture: Session?
        let graph: Resolver
        var attempts = 0
        do {
            let builder = ContainerBuilder()
            let input = Session()
            capture = input
            try builder.register(number, lifetime: .singleton) { _ in
                attempts += 1
                if attempts == 1 { throw Failure.retry }
                return withExtendedLifetime(input) { 42 }
            }
            graph = builder.build()
        }
        #expect(throws: ResolutionError.self) { try graph.resolve(number) }
        #expect(capture != nil)
        #expect(try graph.makeScope().resolve(number) == 42)
        #expect(capture == nil)
        #expect(try graph.resolve(number) == 42)
        #expect(attempts == 2)
    }

    private enum Failure: Error { case retry }

    private final class FactoryInput {
        var onRelease: (() -> Void)?
        deinit { onRelease?() }
    }

    @Test
    func factoryInputCanReenterAfterSingletonIsPublished() throws {
        let number = DependencyKey<Int>()
        let sessionKey = DependencyKey<Session>()
        let graph: Resolver
        var observed: Int?
        var session: Session?
        do {
            let builder = ContainerBuilder()
            let input = FactoryInput()
            try builder.register(sessionKey, lifetime: .scoped) { _ in Session() }
            try builder.register(number, lifetime: .singleton) { _ in
                withExtendedLifetime(input) { 42 }
            }
            graph = builder.build()
            input.onRelease = { [weak graph] in
                observed = try? graph?.resolve(number)
                session = try? graph?.resolve(sessionKey)
            }
        }
        #expect(observed == nil)
        #expect(try graph.resolve(number) == 42)
        #expect(observed == 42)
        #expect(try graph.resolve(sessionKey) === session)
    }

    @Test
    func invalidInstanceCannotDisplaceValidRegistration() throws {
        let number = DependencyKey<Int??>()
        let string = DependencyKey<String?>()
        let builder = ContainerBuilder()
        try builder.register(number, instance: 7)
        let before = builder.build()
        do {
            try builder.register(number, instance: .some(nil), replacing: true, file: "Input", line: 42)
            Issue.record("Accepted a nil instance.")
        } catch let error as ResolutionError {
            #expect(error.kind == .invalidValue)
            #expect(error.file == "Input" && error.line == 42)
            #expect(error.path.count == 1)
        }
        #expect(try before.resolve(number) == 7)
        #expect(try builder.build().resolve(number) == 7)
        #expect(throws: ResolutionError.self) { try builder.register(string, instance: nil) }
        #expect(try builder.build().resolveIfPresent(string) == nil)
    }
}

extension GraphLifetimeTests {
    @Test
    func nestedFailureContributesOneFramePerKeyAndUnwindsForRetry() throws {
        let builder = ContainerBuilder()
        let keys = (0...16).map { _ in DependencyKey<Int>() }
        var fail = true
        for (index, key) in keys.dropLast().enumerated() {
            try builder.register(key) { resolver in
                if index == keys.count - 2 && !fail { return 1 }
                return 1 + (try resolver.resolve(keys[index + 1]))
            }
        }
        let graph = builder.build()
        do {
            _ = try graph.resolve(keys[0])
            Issue.record("Expected missing leaf.")
        } catch let error as ResolutionError {
            #expect(error.kind == .missingRegistration)
            #expect(error.path.count == keys.count)
            #expect(Set(error.path).count == keys.count)
        }
        fail = false
        #expect(try graph.resolve(keys[0]) == keys.count - 1)
    }

    @Test
    func multipleSnapshotsReleaseTheirCopiesOfTheFactoryIndependently() throws {
        let number = DependencyKey<Int>()
        weak var capture: Session?
        let first: Resolver
        let second: Resolver
        do {
            let builder = ContainerBuilder()
            let token = Session()
            capture = token
            try builder.register(number, lifetime: .singleton) { _ in
                withExtendedLifetime(token) { 1 }
            }
            first = builder.build()
            second = builder.build()
        }
        #expect(try first.resolve(number) == 1)
        #expect(capture != nil)
        #expect(try second.resolve(number) == 1)
        #expect(capture == nil)
        #expect(try first.resolve(number) == 1)
    }
}
