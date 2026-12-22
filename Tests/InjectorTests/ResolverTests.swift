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

    private enum Failure: Error { case offline }

    private func registerFeature(_ builder: ContainerBuilder) throws {
        try builder.register(Repo.self) { Repo(client: try $0.resolve((any Client).self)) }
        try builder.register(Screen.self) { Screen(repo: try $0.resolve(Repo.self)) }
    }

    @Test
    func buildsSnapshotAndKeepsOverridesLocal() throws {
        let builder = ContainerBuilder()
        try registerFeature(builder)
        let live = Live()
        try builder.register((any Client).self, instance: live)
        let production = builder.build()
        try builder.register((any Client).self, instance: Mock(), replacing: true)
        let preview = builder.build()
        #expect(try production.resolve(Screen.self).repo.client === live)
        #expect(try preview.resolve(Screen.self).repo.client is Mock)
    }

    @Test
    func namedRegistrationsAndDuplicateLocation() throws {
        let builder = ContainerBuilder()
        try builder.register(String.self, name: "api", instance: "api", file: "Config", line: 21)
        try builder.register(String.self, name: "cdn", instance: "cdn")
        do {
            try builder.register(String?.self, name: "api", instance: "other")
            Issue.record("Expected duplicate registration.")
        } catch let error as ResolutionError {
            #expect(error.kind == .duplicateRegistration)
            #expect(error.file == "Config" && error.line == 21)
            #expect(error.path == ["String[api]"])
        }
        let graph = builder.build()
        #expect(try graph.resolve(String??.self, name: "api") == "api")
        #expect(try graph.resolve(String.self, name: "cdn") == "cdn")
        #expect(try graph.resolveIfPresent(String.self) == nil)
    }

    @Test
    func lifetimesAndSessionRelease() throws {
        let builder = ContainerBuilder()
        var starts = 0
        try builder.register(Live.self, lifetime: .singleton) { _ in
            starts += 1
            return Live()
        }
        try builder.register(Mock.self, lifetime: .scoped) { _ in Mock() }
        try builder.register(Live.self, name: "factory") { _ in Live() }
        let root = builder.build()
        #expect(starts == 0)
        weak var released: Mock?
        do {
            let session = root.makeScope()
            let first = try session.resolve(Mock.self)
            released = first
            #expect(try first === session.resolve(Mock.self))
            #expect(try first !== root.resolve(Mock.self))
            #expect(try session.resolve(Live.self) === root.resolve(Live.self))
            #expect(
                try session.resolve(Live.self, name: "factory")
                    !== session.resolve(Live.self, name: "factory")
            )
        }
        #expect(released == nil)
        #expect(starts == 1)
        #expect(try builder.build().resolve(Live.self) !== root.resolve(Live.self))
        #expect(starts == 2)
    }

    @Test
    func cannotCaptureScopedObjectThroughFactoryEvenWhenCached() throws {
        let builder = ContainerBuilder()
        try builder.register((any Client).self, lifetime: .scoped) { _ in Live() }
        try registerFeature(builder)
        try builder.register(Screen.self, lifetime: .singleton, replacing: true) {
            Screen(repo: try $0.resolve(Repo.self))
        }
        let graph = builder.build()
        _ = try graph.resolve(Repo.self)
        do {
            _ = try graph.resolve(Screen.self)
            Issue.record("Expected scope error.")
        } catch let error as ResolutionError {
            #expect(error.kind == .scopeViolation)
            #expect(error.path == ["Screen", "Repo", "Client"])
        }
    }

    @Test
    func optionalOnlySuppressesMissingRoot() throws {
        let builder = ContainerBuilder()
        try registerFeature(builder)
        let graph = builder.build()
        #expect(try graph.resolveIfPresent((any Client).self) == nil)
        do {
            _ = try graph.resolveIfPresent(Screen.self)
            Issue.record("Expected missing nested service.")
        } catch let error as ResolutionError {
            #expect(error.kind == .missingRegistration)
            #expect(error.path == ["Screen", "Repo", "Client"])
            #expect(error.description.contains("Screen → Repo → Client"))
            #expect(error.file?.contains("ResolverTests.swift") == true)
        }
    }

    @Test
    func detectsCyclesAndUnwindsPath() throws {
        let builder = ContainerBuilder()
        try builder.register(Int.self) { try $0.resolve(Int.self, name: "nested") }
        try builder.register(Int.self, name: "nested") { try $0.resolve(Int.self) }
        try builder.register(String.self) { _ in "ok" }
        let graph = builder.build()
        do {
            _ = try graph.resolve(Int.self)
            Issue.record("Expected cycle.")
        } catch let error as ResolutionError {
            #expect(error.kind == .circularDependency)
            #expect(error.path == ["Int", "Int[nested]", "Int"])
        }
        #expect(try graph.resolve(String.self) == "ok")
    }

    @Test
    func lazyFailureRetainsCauseAndAllowsRetry() throws {
        var attempts = 0
        let builder = ContainerBuilder()
        try builder.register(Int.self, lifetime: .singleton) { _ in
            attempts += 1
            if attempts == 1 { throw Failure.offline }
            return 7
        }
        let graph = builder.build()
        do {
            _ = try graph.resolveIfPresent(Int.self)
            Issue.record("Expected failure.")
        } catch let error as ResolutionError {
            #expect(error.kind == .factoryFailed)
            #expect(error.underlyingError as? Failure == .offline)
        }
        #expect(try graph.resolve(Int.self) == 7)
        #expect(try graph.resolve(Int?.self) == 7)
        #expect(attempts == 2)
    }

    @Test
    func nilFromRegisteredFactoryIsDiagnosed() throws {
        let builder = ContainerBuilder()
        try builder.register(Int?.self) { _ in nil }
        do {
            _ = try builder.build().resolveIfPresent(Int.self)
            Issue.record("Expected invalid value.")
        } catch let error as ResolutionError {
            #expect(error.kind == .invalidValue)
        }
    }

    @Test
    func independentGraphsCanRunInParallel() async throws {
        try await withThrowingTaskGroup(of: Int.self) { group in
            for index in 0..<32 {
                group.addTask {
                    let builder = ContainerBuilder()
                    try builder.register(Int.self, instance: index)
                    return try builder.build().resolve(Int.self)
                }
            }
            var results = Set<Int>()
            for try await value in group { results.insert(value) }
            #expect(results == Set(0..<32))
        }
    }
}
