// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import Testing

@Suite
struct ResolverTests {
    private protocol Client: AnyObject {}
    private final class Live: Client {}
    private final class Mock: Client {}

    private struct Repo { let client: any Client }
    private struct Screen { let repo: Repo }

    private enum Feature {
        static let client = DependencyKey<any Client>()
        static let repo = DependencyKey<Repo>()
        static let screen = DependencyKey<Screen>()

        static func register(in builder: ContainerBuilder) throws {
            try builder.register(repo) { Repo(client: try $0.resolve(client)) }
            try builder.register(screen) { Screen(repo: try $0.resolve(repo)) }
        }
    }

    private enum Failure: Error { case offline }

    @Test
    func buildsSnapshotAndKeepsOverridesLocal() throws {
        let builder = ContainerBuilder()
        try Feature.register(in: builder)
        let live = Live()
        try builder.register(Feature.client, instance: live)
        let production = builder.build()
        try builder.register(Feature.client, instance: Mock(), replacing: true)
        let preview = builder.build()
        #expect(try production.resolve(Feature.screen).repo.client === live)
        #expect(try preview.resolve(Feature.screen).repo.client is Mock)
    }

    @Test
    func distinctKeysAndDuplicateLocation() throws {
        let api = DependencyKey<String>()
        let cdn = DependencyKey<String>()
        let builder = ContainerBuilder()
        try builder.register(api, instance: "api", file: "Config", line: 21)
        try builder.register(cdn, instance: "cdn")
        do {
            try builder.register(api, instance: "other")
            Issue.record("Expected duplicate registration.")
        } catch let error as ResolutionError {
            #expect(error.kind == .duplicateRegistration)
            #expect(error.file == "Config" && error.line == 21)
            #expect(error.path.count == 1)
        }
        let graph = builder.build()
        #expect(try graph.resolve(api) == "api")
        #expect(try graph.resolve(cdn) == "cdn")
        #expect(try graph.resolveIfPresent(DependencyKey<String>()) == nil)
    }

    @Test
    func lifetimesAndSessionRelease() throws {
        let shared = DependencyKey<Live>()
        let scoped = DependencyKey<Mock>()
        let fresh = DependencyKey<Live>()
        let builder = ContainerBuilder()
        var starts = 0
        try builder.register(shared, lifetime: .singleton) { _ in
            starts += 1
            return Live()
        }
        try builder.register(scoped, lifetime: .scoped) { _ in Mock() }
        try builder.register(fresh) { _ in Live() }
        let root = builder.build()
        #expect(starts == 0)
        weak var released: Mock?
        do {
            let session = try root.makeScope()
            let first = try session.resolve(scoped)
            released = first
            #expect(try first === session.resolve(scoped))
            #expect(try first !== root.resolve(scoped))
            #expect(try session.resolve(shared) === root.resolve(shared))
            #expect(try session.resolve(fresh) !== session.resolve(fresh))
        }
        #expect(released == nil)
        #expect(starts == 1)
        #expect(try builder.build().resolve(shared) !== root.resolve(shared))
        #expect(starts == 2)
    }

    @Test
    func cannotCaptureScopedObjectThroughFactoryEvenWhenCached() throws {
        let builder = ContainerBuilder()
        try builder.register(Feature.client, lifetime: .scoped) { _ in Live() }
        try Feature.register(in: builder)
        try builder.register(Feature.screen, lifetime: .singleton, replacing: true) {
            Screen(repo: try $0.resolve(Feature.repo))
        }
        let graph = builder.build()
        _ = try graph.resolve(Feature.repo)
        do {
            _ = try graph.resolve(Feature.screen)
            Issue.record("Expected scope error.")
        } catch let error as ResolutionError {
            #expect(error.kind == .scopeViolation)
            #expect(error.path.count == 3)
            #expect(Set(error.path).count == 3)
        }
    }

    @Test
    func optionalOnlySuppressesMissingRoot() throws {
        let builder = ContainerBuilder()
        try Feature.register(in: builder)
        let graph = builder.build()
        #expect(try graph.resolveIfPresent(Feature.client) == nil)
        do {
            _ = try graph.resolveIfPresent(Feature.screen)
            Issue.record("Expected missing nested service.")
        } catch let error as ResolutionError {
            #expect(error.kind == .missingRegistration)
            #expect(error.path.count == 3)
            #expect(Set(error.path).count == 3)
            #expect(error.file?.contains("ResolverTests.swift") == true)
        }
    }

    @Test
    func detectsCyclesAndUnwindsPath() throws {
        let first = DependencyKey<Int>()
        let second = DependencyKey<Int>()
        let independent = DependencyKey<String>()
        let builder = ContainerBuilder()
        try builder.register(first) { try $0.resolve(second) }
        try builder.register(second) { try $0.resolve(first) }
        try builder.register(independent) { _ in "ok" }
        let graph = builder.build()
        do {
            _ = try graph.resolve(first)
            Issue.record("Expected cycle.")
        } catch let error as ResolutionError {
            #expect(error.kind == .circularDependency)
            #expect(error.path.count == 3)
            #expect(error.path.first == error.path.last)
            #expect(Set(error.path).count == 2)
        }
        #expect(try graph.resolve(independent) == "ok")
    }

    @Test
    func lazyFailureRetainsCauseAndAllowsRetry() throws {
        let resource = DependencyKey<Int>()
        var attempts = 0
        let builder = ContainerBuilder()
        try builder.register(resource, lifetime: .singleton) { _ in
            attempts += 1
            if attempts == 1 { throw Failure.offline }
            return 7
        }
        let graph = builder.build()
        do {
            _ = try graph.resolveIfPresent(resource)
            Issue.record("Expected failure.")
        } catch let error as ResolutionError {
            #expect(error.kind == .factoryFailed)
            #expect(error.underlyingError as? Failure == .offline)
        }
        #expect(try graph.resolve(resource) == 7)
        #expect(try graph.resolveIfPresent(resource) == 7)
        #expect(attempts == 2)
    }

    @Test(arguments: [Lifetime.factory, .singleton, .scoped])
    func nilFromRegisteredFactoryIsDiagnosedAndCanRetry(_ lifetime: Lifetime) throws {
        let key = DependencyKey<Int?>()
        let builder = ContainerBuilder()
        var attempts = 0
        try builder.register(key, lifetime: lifetime) { _ in
            attempts += 1
            return attempts == 1 ? nil : 15
        }
        let graph = builder.build()
        do {
            _ = try graph.resolveIfPresent(key)
            Issue.record("Expected invalid value.")
        } catch let error as ResolutionError {
            #expect(error.kind == .invalidValue)
        }
        #expect(try graph.resolve(key) == 15)
        #expect(attempts == 2)
    }

    @Test
    func independentGraphsCanRunInParallelWithOneSharedKey() async throws {
        let key = DependencyKey<Int>()
        try await withThrowingTaskGroup(of: Int.self) { group in
            for index in 0..<32 {
                group.addTask {
                    let builder = ContainerBuilder()
                    try builder.register(key, instance: index)
                    return try builder.build().resolve(key)
                }
            }
            var results = Set<Int>()
            for try await value in group { results.insert(value) }
            #expect(results == Set(0..<32))
        }
    }
}
