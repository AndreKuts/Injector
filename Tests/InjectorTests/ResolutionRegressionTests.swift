// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import Testing

@Suite
struct ResolutionRegressionTests {
    private final class Token {
        static let number = DependencyKey<Int>()
        weak var builder: ContainerBuilder?

        init(_ builder: ContainerBuilder? = nil) {
            self.builder = builder
        }

        deinit {
            try? builder?.register(Token.number, instance: 7)
        }
    }

    @Test
    func replacingInstanceAllowsRegistrationFromDeinit() throws {
        let key = DependencyKey<Token>()
        let builder = ContainerBuilder()
        try builder.register(key, instance: Token(builder))
        try builder.register(key, instance: Token(), replacing: true)
        #expect(try builder.build().resolve(Token.number) == 7)
    }

    @Test
    func replacingFactoryAllowsRegistrationFromCaptureDeinit() throws {
        let key = DependencyKey<Token>()
        let builder = ContainerBuilder()
        try builder.register(key) { [token = Token(builder)] _ in token }
        try builder.register(key, replacing: true) { _ in Token() }
        #expect(try builder.build().resolve(Token.number) == 7)
    }

    private struct Session {
        let name: String
    }

    @Test(arguments: [false, true])
    func scopedLookupDoesNotDependOnPriorRootLookup(prewarm: Bool) throws {
        let key = DependencyKey<Session>()
        let builder = ContainerBuilder()
        weak var root: Resolver?
        try builder.register(key, lifetime: .scoped) { current in
            if let root, current !== root {
                let base = try root.resolve(key)
                return Session(name: base.name + "-child")
            }
            return Session(name: "root")
        }
        let application = builder.build()
        root = application
        try withExtendedLifetime(application) {
            if prewarm { _ = try application.resolve(key) }
            let result = try application.makeScope().resolve(key)
            #expect(result.name == "root-child")
        }
    }

    @Test(arguments: [false, true])
    func optionalLookupPreservesBoxedValue(boxedNil: Bool) throws {
        let optionalKey = DependencyKey<Any?>()
        let key = DependencyKey<Any>()
        let payload: Int? = boxedNil ? nil : 42
        let builder = ContainerBuilder()
        try builder.register(optionalKey, instance: .some(payload as Any))
        try builder.register(key, instance: payload as Any)
        let graph = builder.build()
        let optional = try graph.resolve(optionalKey)
        let maybe = try graph.resolveIfPresent(key)
        let expected = ObjectIdentifier(Int?.self)
        #expect(optional.map { ObjectIdentifier(type(of: $0)) } == expected)
        #expect(maybe.map { ObjectIdentifier(type(of: $0)) } == expected)
    }

    @Test
    func nestedGraphFailureKeepsOuterContext() throws {
        let outerKey = DependencyKey<String>()
        let middleKey = DependencyKey<Double>()
        let key = DependencyKey<Int>()
        let inner = ContainerBuilder().build()
        let builder = ContainerBuilder()
        try builder.register(outerKey) { String(try $0.resolve(middleKey)) }
        try builder.register(middleKey, file: "Outer", line: 23) { _ in
            Double(try inner.resolve(key))
        }
        do {
            _ = try builder.build().resolve(outerKey)
            Issue.record("Expected a missing dependency.")
        } catch let error as ResolutionError {
            #expect(error.kind == .missingRegistration)
            #expect(error.path.count == 3)
            #expect(error.file == "Outer" && error.line == 23)
        }
    }
}

extension ResolutionRegressionTests {
    @Test(arguments: [Lifetime.scoped, .singleton, .factory])
    func cyclesReturningToAnActiveRegistrationAreRejected(_ lifetime: Lifetime) throws {
        let key = DependencyKey<Int>()
        weak var first: Resolver?
        weak var second: Resolver?
        let builder = ContainerBuilder()
        try builder.register(key, lifetime: lifetime) { current in
            let other = try #require(current === first ? second : first)
            return try other.resolve(key)
        }
        let root = builder.build()
        let child = try root.makeScope()
        first = root
        second = child
        try withExtendedLifetime(child) {
            do {
                _ = try root.resolve(key)
                Issue.record("Expected a real cycle.")
            } catch let error as ResolutionError {
                #expect(error.kind == .circularDependency)
                #expect(error.path.count == (lifetime == .scoped ? 3 : 2))
            }
        }
    }

    @Test
    func creatingAnotherScopeCannotHideUnboundedRecursion() throws {
        let key = DependencyKey<Int>()
        let builder = ContainerBuilder()
        try builder.register(key, lifetime: .scoped) { try $0.makeScope().resolve(key) }
        do {
            _ = try builder.build().resolve(key)
            Issue.record("Expected a cycle.")
        } catch let error as ResolutionError {
            #expect(error.kind == .circularDependency)
        }
    }

    @Test
    func cycleAcrossTwelveExistingScopesUnwindsBeforeRetry() throws {
        let index = DependencyKey<Int>()
        let path = DependencyKey<[Int]>()
        var scopes = [Resolver]()
        defer { scopes.removeAll() }
        var cycle = true
        let builder = ContainerBuilder()
        try builder.registerScopeInput(index)
        try builder.register(path, lifetime: .scoped) { current in
            let position = try current.resolve(index)
            let next = (position + 1) % scopes.count
            if next == 0 && !cycle { return [position] }
            return [position] + (try scopes[next].resolve(path))
        }
        let root = builder.build()
        scopes = try (0..<12).map { try root.makeScope(with: index, value: $0) }
        do {
            _ = try scopes[0].resolve(path)
            Issue.record("Expected a cycle across scopes.")
        } catch let error as ResolutionError {
            #expect(error.kind == .circularDependency)
            let steps = error.steps
            #expect(steps.count == 13)
            #expect(Set(steps.map(\.id)).count == 1)
            #expect(Set(steps.compactMap(\.scope)).count == 12)
            #expect(steps.first?.scope == steps.last?.scope)
        }
        cycle = false
        #expect(try scopes[0].resolve(path) == Array(0..<12))
        #expect(try scopes[4].resolve(path) == Array(4..<12))
    }

    @Test
    func scopedCacheRemainsIndependentAcrossSiblings() throws {
        let key = DependencyKey<Int>()
        let builder = ContainerBuilder()
        var created = 0
        try builder.register(key, lifetime: .scoped) { _ in
            created += 1
            return created
        }
        let root = builder.build()
        let first = try root.makeScope()
        let second = try root.makeScope()
        #expect(try first.resolve(key) == 1)
        #expect(try second.resolve(key) == 2)
        #expect(try first.resolve(key) == 1)
        #expect(try root.resolve(key) == 3)
    }

    private enum SourceError: Error { case failed }

    @Test
    func repeatedTypeAcrossGraphsRetainsOriginalFailureAndLocation() throws {
        let outerKey = DependencyKey<Int>()
        let key = DependencyKey<Int>()
        let inner = ContainerBuilder()
        try inner.register(key, file: "Inner", line: 17) { _ in throw SourceError.failed }
        let graph = inner.build()
        let outer = ContainerBuilder()
        try outer.register(outerKey) { _ in try graph.resolve(key) }
        do {
            _ = try outer.build().resolveIfPresent(outerKey)
            Issue.record("Expected factory failure.")
        } catch let error as ResolutionError {
            #expect(error.path.count == 2)
            #expect(error.kind == .factoryFailed)
            #expect(error.file == "Inner" && error.line == 17)
            #expect(error.underlyingError as? SourceError == .failed)
            #expect(error.path.first != error.path.last)
        }
    }

    private enum A { struct Client {} }
    private enum B { struct Client {} }

    @Test
    func diagnosticsDisambiguateSameNamedServices() throws {
        let a = DependencyKey<A.Client>()
        let b = DependencyKey<B.Client>()
        let builder = ContainerBuilder()
        try builder.register(a) { graph in
            _ = try graph.resolve(b)
            return A.Client()
        }
        do {
            _ = try builder.build().resolve(a)
            Issue.record("Expected missing service.")
        } catch let error as ResolutionError {
            #expect(error.path.count == 2)
            #expect(error.path.first != error.path.last)
        }
    }

    @Test(arguments: [true, false])
    func cachedLookupsPreserveNestedTypeErasure(boxedNil: Bool) throws {
        let key = DependencyKey<Any??>()
        let payload: Int? = boxedNil ? nil : 42
        let expected = ObjectIdentifier(Int?.self)
        let builder = ContainerBuilder()
        try builder.register(key, lifetime: .singleton) { _ in .some(.some(payload as Any)) }
        let resolver = builder.build()
        for _ in 0..<2 {
            let value = try resolver.resolve(key)
            #expect(value.flatMap { $0 }.map { ObjectIdentifier(type(of: $0)) } == expected)
        }
    }
}

extension ResolutionRegressionTests {
    private struct ClientFailure: Error, CustomStringConvertible {
        var description: String {
            Issue.record("Default diagnostics formatted the underlying client error.")
            return "synthetic-payload"
        }
    }

    @Test
    func diagnosticsKeepClientDataOutOfDefaultOutput() throws {
        let key = DependencyKey<Int>("synthetic-name")
        let builder = ContainerBuilder()
        try builder.register(key, file: "synthetic-source", line: 17) { _ in
            throw ClientFailure()
        }

        do {
            _ = try builder.build().resolve(key)
            Issue.record("Expected a factory failure.")
        } catch let error as ResolutionError {
            let output = [error.description, String(describing: error), String(reflecting: error)]
            #expect(output.allSatisfy { !$0.contains("synthetic-") })
            #expect(error.path.count == 1)
            #expect(error.steps.first?.label == "synthetic-name")
            #expect(error.file == "synthetic-source" && error.line == 17)
            #expect(error.underlyingError is ClientFailure)
        }
    }
}
