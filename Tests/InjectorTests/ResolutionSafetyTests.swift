// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import Testing

@Suite
struct ResolutionSafetyTests {
    @Test
    func redactedPathsDistinguishLabelsAndScopesWithoutLoggingClientValues() throws {
        struct PrivatePayload {}
        let a = DependencyKey<PrivatePayload>("keyed#1")
        let b = DependencyKey<PrivatePayload>("keyed#1")
        let c = DependencyKey<PrivatePayload>("private")
        let builder = ContainerBuilder()
        weak var peer: Resolver?
        try builder.register(a, lifetime: .scoped) { resolver in
            if let peer, resolver !== peer { return try peer.resolve(a) }
            return try resolver.resolve(b)
        }
        try builder.register(b, file: "Hidden.swift", line: 42) { try $0.resolve(c) }
        let graph = builder.build()
        let other = try graph.makeScope()
        peer = other
        try withExtendedLifetime(other) {
            do {
                _ = try graph.resolve(a)
                Issue.record("Missing service resolved.")
            } catch let error as ResolutionError {
                #expect(error.kind == .missingRegistration)
                #expect(error.file == "Hidden.swift")
                #expect(error.line == 42)
                #expect(error.steps.map(\.id) == [1, 1, 2, 3])
                #expect(error.steps.map(\.scope) == [1, 2, 2, 2])
                #expect(error.steps.map(\.lifetime) == [.scoped, .scoped, .factory, nil])
                #expect(error.steps.map(\.label) == ["keyed#1", "keyed#1", "keyed#1", "private"])
                #expect(error.steps.allSatisfy { $0.subject == .service })
                #expect(Set(error.path).count == 4)
                for forbidden in ["keyed#1", "private", "PrivatePayload", "$", "0x", "context", "Hidden"] {
                    #expect(!String(describing: error).contains(forbidden))
                    #expect(!String(reflecting: error).contains(forbidden))
                }
            }
        }
    }

    @Test
    func closedScopeDiagnosticContainsNoSyntheticKey() async throws {
        let root = ContainerBuilder().build()
        await root.close()
        do {
            _ = try root.makeScope()
            Issue.record("Closed scope was reused.")
        } catch let error as ResolutionError {
            #expect(error.description == "scopeClosed")
            #expect(error.steps.isEmpty)
        }
    }

    @Test
    func boundsFactoriesOnAWorkerAndRestoresDepthAfterFailure() async throws {
        let result = await Task.detached { () throws -> Int in
            let builder = ContainerBuilder()
            let depth = Resolver.maximumFactoryDepth
            let chain = (0...depth).map { _ in DependencyKey<Int>() }
            let leaf = DependencyKey<Int>()
            try builder.register(leaf, instance: 1)
            var invocations = 0
            for (index, key) in chain.enumerated() {
                try builder.register(key) { resolver in
                    invocations += 1
                    let next = index == depth ? leaf : chain[index + 1]
                    return 1 + (try resolver.resolve(next))
                }
            }
            let graph = builder.build()
            do {
                _ = try graph.resolve(chain[0])
                Issue.record("Expected depth guard.")
            } catch let error as ResolutionError {
                #expect(error.kind == .depthLimitExceeded)
                #expect(error.steps.count == depth + 1)
                #expect(invocations == depth)
            }
            return try graph.resolve(chain[1])
        }.result
        #expect(try result.get() == Resolver.maximumFactoryDepth + 1)
    }

    @Test
    func depthLimitAlsoAppliesAcrossFreshGraphs() throws {
        let key = DependencyKey<Int>()
        let builder = ContainerBuilder()
        var remaining = Resolver.maximumFactoryDepth + 2
        try builder.register(key) { [unowned builder] _ in
            remaining -= 1
            guard remaining > 0 else { return 0 }
            return try builder.build().resolve(key)
        }
        do {
            _ = try builder.build().resolve(key)
            Issue.record("Building another graph bypassed depth protection.")
        } catch let error as ResolutionError {
            #expect(error.kind == .depthLimitExceeded)
            #expect(remaining == 2)
        }
        #expect(try builder.build().resolve(key) == 0)
    }
}
