// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import Testing

@Suite
struct ResolutionRegressionTests {
    private final class Token {
        weak var builder: ContainerBuilder?

        init(_ builder: ContainerBuilder? = nil) {
            self.builder = builder
        }

        deinit {
            try? builder?.register(Int.self, instance: 7)
        }
    }

    @Test
    func replacingInstanceAllowsRegistrationFromDeinit() throws {
        let builder = ContainerBuilder()
        try builder.register(Token.self, instance: Token(builder))
        try builder.register(Token.self, instance: Token(), replacing: true)
        #expect(try builder.build().resolve(Int.self) == 7)
    }

    @Test
    func replacingFactoryAllowsRegistrationFromCaptureDeinit() throws {
        let builder = ContainerBuilder()
        try builder.register(Token.self) { [token = Token(builder)] _ in token }
        try builder.register(Token.self, replacing: true) { _ in Token() }
        #expect(try builder.build().resolve(Int.self) == 7)
    }

    private struct Session {
        let name: String
    }

    @Test(arguments: [false, true])
    func scopedLookupDoesNotDependOnPriorRootLookup(prewarm: Bool) throws {
        let builder = ContainerBuilder()
        weak var root: Resolver?
        try builder.register(Session.self, lifetime: .scoped) { current in
            if let root, current !== root {
                let base = try root.resolve(Session.self)
                return Session(name: base.name + "-child")
            }
            return Session(name: "root")
        }
        let application = builder.build()
        root = application
        try withExtendedLifetime(application) {
            if prewarm { _ = try application.resolve(Session.self) }
            let result = try application.makeScope().resolve(Session.self)
            #expect(result.name == "root-child")
        }
    }

    @Test(arguments: [false, true])
    func optionalLookupPreservesBoxedValue(boxedNil: Bool) throws {
        let payload: Int? = boxedNil ? nil : 42
        let builder = ContainerBuilder()
        try builder.register(Any.self, instance: payload as Any)
        let graph = builder.build()
        let optional = try graph.resolve(Any?.self)
        let maybe = try graph.resolveIfPresent(Any.self)
        let expected = ObjectIdentifier(Int?.self)
        #expect(optional.map { ObjectIdentifier(type(of: $0)) } == expected)
        #expect(maybe.map { ObjectIdentifier(type(of: $0)) } == expected)
    }

    @Test
    func nestedGraphFailureKeepsOuterContext() throws {
        let inner = ContainerBuilder().build()
        let builder = ContainerBuilder()
        try builder.register(String.self) { String(try $0.resolve(Double.self)) }
        try builder.register(Double.self, file: "Outer", line: 23) { _ in
            Double(try inner.resolve(Int.self))
        }
        do {
            _ = try builder.build().resolve(String.self)
            Issue.record("Expected a missing dependency.")
        } catch let error as ResolutionError {
            #expect(error.kind == .missingRegistration)
            #expect(error.path == ["String", "Double", "Int"])
            #expect(error.file == "Outer" && error.line == 23)
        }
    }
}

extension ResolutionRegressionTests {
    @Test(arguments: [Lifetime.scoped, .singleton, .factory])
    func cyclesReturningToAnActiveRegistrationAreRejected(_ lifetime: Lifetime) throws {
        weak var first: Resolver?
        weak var second: Resolver?
        let builder = ContainerBuilder()
        try builder.register(Int.self, lifetime: lifetime) { current in
            let other = try #require(current === first ? second : first)
            return try other.resolve(Int.self)
        }
        let root = builder.build()
        let child = root.makeScope()
        first = root
        second = child
        try withExtendedLifetime(child) {
            do {
                _ = try root.resolve(Int.self)
                Issue.record("Expected a real cycle.")
            } catch let error as ResolutionError {
                #expect(error.kind == .circularDependency)
                #expect(error.path == (lifetime == .scoped ? ["Int", "Int", "Int"] : ["Int", "Int"]))
            }
        }
    }

    @Test
    func creatingAnotherScopeCannotHideUnboundedRecursion() throws {
        let builder = ContainerBuilder()
        try builder.register(Int.self, lifetime: .scoped) { try $0.makeScope().resolve(Int.self) }
        do {
            _ = try builder.build().resolve(Int.self)
            Issue.record("Expected a cycle.")
        } catch let error as ResolutionError {
            #expect(error.kind == .circularDependency)
        }
    }

    @Test
    func scopedCacheRemainsIndependentAcrossSiblings() throws {
        let builder = ContainerBuilder()
        var created = 0
        try builder.register(Int.self, lifetime: .scoped) { _ in
            created += 1
            return created
        }
        let root = builder.build()
        let first = root.makeScope()
        let second = root.makeScope()
        #expect(try first.resolve(Int.self) == 1)
        #expect(try second.resolve(Int.self) == 2)
        #expect(try first.resolve(Int.self) == 1)
        #expect(try root.resolve(Int.self) == 3)
    }

    private enum SourceError: Error { case failed }

    @Test
    func repeatedTypeAcrossGraphsRetainsOriginalFailureAndLocation() throws {
        let inner = ContainerBuilder()
        try inner.register(Int.self, file: "Inner", line: 17) { _ in throw SourceError.failed }
        let graph = inner.build()
        let outer = ContainerBuilder()
        try outer.register(Int.self, name: "root") { _ in try graph.resolve(Int.self) }
        do {
            _ = try outer.build().resolveIfPresent(Int.self, name: "root")
            Issue.record("Expected factory failure.")
        } catch let error as ResolutionError {
            #expect(error.path == ["Int[root]", "Int"])
            #expect(error.kind == .factoryFailed)
            #expect(error.file == "Inner" && error.line == 17)
            #expect(error.underlyingError as? SourceError == .failed)
            #expect(error.description == "factoryFailed: Int[named] → Int")
        }
    }

    private enum A { struct Client {} }
    private enum B { struct Client {} }

    @Test
    func diagnosticsDisambiguateSameNamedServices() throws {
        let builder = ContainerBuilder()
        try builder.register(A.Client.self) { graph in
            _ = try graph.resolve(B.Client.self)
            return A.Client()
        }
        do {
            _ = try builder.build().resolve(A.Client.self)
            Issue.record("Expected missing service.")
        } catch let error as ResolutionError {
            #expect(error.path == [String(reflecting: A.Client.self), String(reflecting: B.Client.self)])
        }
    }

    @Test(arguments: [true, false])
    func legacyAndCachedLookupsPreserveNestedTypeErasure(boxedNil: Bool) async throws {
        let payload: Int? = boxedNil ? nil : 42
        let expected = ObjectIdentifier(Int?.self)
        let builder = ContainerBuilder()
        try builder.register(Any.self, lifetime: .singleton) { _ in payload as Any }
        let resolver = builder.build()
        let legacy = DependencyInjector()
        legacy.inject(for: .both) { _ -> Any in payload as Any }
        var property = Injected<Any?>(using: legacy)
        for strategy: InjectingType in [.factory, .singleton] {
            let value = try resolver.resolve(Any??.self)
            let stored: Any? = try legacy.extractThrows(from: strategy)
            #expect(value.flatMap { $0 }.map { ObjectIdentifier(type(of: $0)) } == expected)
            #expect(stored.map { ObjectIdentifier(type(of: $0)) } == expected)
            #expect(property.wrappedValue.map { ObjectIdentifier(type(of: $0)) } == expected)
        }

        func check(_ container: isolated AsyncDependencyInjector) async throws {
            await container.inject(for: .both) { _ -> Any in payload as Any }
            for strategy: InjectingType in [.factory, .singleton] {
                let value: Any? = try await container.extractThrows(from: strategy)
                #expect(value.map { ObjectIdentifier(type(of: $0)) } == expected)
            }
        }

        try await check(AsyncDependencyInjector())
    }
}

extension ResolutionRegressionTests {
    private struct ClientFailure: Error, CustomStringConvertible {
        let formatted: LockedValueBox<Bool>

        var description: String {
            formatted.register(true)
            return "synthetic-payload"
        }
    }

    @Test
    func diagnosticsKeepClientDataOutOfDefaultOutput() throws {
        let formatted = LockedValueBox<Bool>()
        let builder = ContainerBuilder()
        try builder.register(Int.self, name: "synthetic-name", file: "synthetic-source", line: 17) { _ in
            throw ClientFailure(formatted: formatted)
        }

        do {
            _ = try builder.build().resolve(Int.self, name: "synthetic-name")
            Issue.record("Expected a factory failure.")
        } catch let error as ResolutionError {
            let output = [error.description, String(describing: error), String(reflecting: error)]
            #expect(output.allSatisfy { !$0.contains("synthetic-") })
            #expect(formatted.resolve() == nil)
            #expect(error.path == ["Int[synthetic-name]"])
            #expect(error.file == "synthetic-source" && error.line == 17)
            #expect(error.underlyingError is ClientFailure)
        }
    }
}
