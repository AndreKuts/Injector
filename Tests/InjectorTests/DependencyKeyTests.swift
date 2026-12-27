// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Foundation
import Injector
import Testing

@Suite
struct DependencyKeyTests {
    private protocol Service: AnyObject {}
    private protocol ConcurrentService: Service, Sendable {}
    private final class MutableService: Service { var count = 0 }
    private actor SharedService: ConcurrentService {
        private var count = 0

        func next() -> Int {
            count += 1
            return count
        }
    }

    private struct Envelope<Value> { let value: Value }

    @Test
    func aliasesShareAnIdentityAndReplacementsAreLocalToLaterBuilds() throws {
        let a = DependencyKey<Int>("same-label")
        let copy = a
        let b = DependencyKey<Int>("same-label")
        let builder = ContainerBuilder()
        try builder.register(a, instance: 3, file: "Feature", line: 77)
        let first = builder.build()
        do {
            try builder.register(copy, instance: 4)
            Issue.record("Expected duplicate registration.")
        } catch let error as ResolutionError {
            #expect(error.kind == .duplicateRegistration && error.line == 77)
        }
        try builder.register(a, replacing: true) { _ in 4 }
        try builder.register(b) { try $0.resolve(copy) + 1 }
        let second = builder.build()
        #expect(try first.resolve(copy) == 3)
        #expect(try first.resolveIfPresent(b) == nil)
        #expect(try second.resolve(a) == 4)
        #expect(try second.resolveIfPresent(b) == 5)
    }

    @Test(arguments: [Lifetime.factory, .singleton, .scoped])
    func markerCompositionCannotSelectAnExistingFactory(_ lifetime: Lifetime) throws {
        let local = DependencyKey<any Service>("service")
        let shared = DependencyKey<any Service & Sendable>("service")
        let builder = ContainerBuilder()
        var starts = 0
        try builder.register(local, lifetime: lifetime) { _ in
            starts += 1
            return MutableService()
        }
        let graph = try builder.build().makeScope()
        #expect(try graph.resolveIfPresent(shared) == nil)
        #expect(starts == 0)
        #expect(try graph.resolve(local) is MutableService)
        do {
            _ = try graph.resolve(shared)
            Issue.record("An unrelated Sendable key selected a mutable service.")
        } catch let error as ResolutionError {
            #expect(error.kind == .missingRegistration)
        }
        #expect(starts == 1)
    }

    @Test
    func markerCompositionCannotSelectAnInstanceEvenWithErasedOrWrappedTypes() throws {
        let instance = MutableService()
        let local = DependencyKey<any Service>()
        let erased = DependencyKey<Any>()
        let collection = DependencyKey<[String: Any]>()
        let wrapped = DependencyKey<Envelope<any Service>>()
        let builder = ContainerBuilder()
        try builder.register(local, instance: instance)
        try builder.register(erased, instance: instance)
        try builder.register(collection, instance: ["service": instance])
        try builder.register(wrapped, instance: Envelope(value: instance))
        let graph = builder.build()

        // Swift may give both sides of each pair the same runtime metadata.
        #expect(try graph.resolveIfPresent(DependencyKey<any Service & Sendable>()) == nil)
        #expect(try graph.resolveIfPresent(DependencyKey<any ConcurrentService>()) == nil)
        #expect(try graph.resolveIfPresent(DependencyKey<any Sendable>()) == nil)
        #expect(try graph.resolveIfPresent(DependencyKey<[String: any Sendable]>()) == nil)
        #expect(try graph.resolveIfPresent(DependencyKey<Envelope<any Service & Sendable>>()) == nil)
        #expect(try graph.resolve(local) === instance)
        #expect(try graph.resolve(erased) as? MutableService === instance)
        #expect(try graph.resolve(collection)["service"] as? MutableService === instance)
        #expect(try graph.resolve(wrapped).value === instance)
    }

    @Test
    func concreteActorAndSendableProtocolsCanCrossTaskBoundaries() async throws {
        let local = DependencyKey<any Service>()
        let concurrent = DependencyKey<any Service & Sendable>()
        let nominal = DependencyKey<any ConcurrentService>()
        let actor = SharedService()
        let builder = ContainerBuilder()
        try builder.register(local, instance: MutableService())
        try builder.register(concurrent, instance: actor)
        try builder.register(nominal, lifetime: .singleton) { _ in actor }
        let graph = builder.build()
        let shared = try graph.resolve(concurrent)
        let declared = try graph.resolve(nominal)
        #expect(try graph.resolve(local) is MutableService)
        let result = await Task.detached { @Sendable in
            guard let service = shared as? SharedService, service === declared else { return -1 }
            return await service.next()
        }.value
        #expect(result == 1)
        #expect(await actor.next() == 2)
    }

    @Test
    func keyedFactoriesEnforceLifetimesAndUnwindErrors() throws {
        let scoped = DependencyKey<MutableService>()
        let shared = DependencyKey<MutableService>()
        let builder = ContainerBuilder()
        try builder.register(scoped, lifetime: .scoped) { _ in MutableService() }
        try builder.register(shared, lifetime: .singleton) { try $0.resolve(scoped) }
        let graph = builder.build()
        let first = try graph.resolve(scoped)
        #expect(try graph.resolve(scoped) === first)
        #expect(try graph.makeScope().resolve(scoped) !== first)
        do {
            _ = try graph.resolveIfPresent(shared)
            Issue.record("Expected scope violation.")
        } catch let error as ResolutionError {
            #expect(error.kind == .scopeViolation)
            #expect(error.path.count == 2)
            #expect(error.path.first != error.path.last)
        }
        #expect(try graph.resolve(scoped) === first)
    }

    @Test
    func nilReplacementPreservesOriginalAndBoxedValues() throws {
        let key = DependencyKey<Int?>()
        let erased = DependencyKey<Any>()
        let builder = ContainerBuilder()
        try builder.register(key, instance: 7)
        #expect(throws: ResolutionError.self) { try builder.register(key, instance: nil, replacing: true) }
        try builder.register(erased, instance: Optional<Int>.none as Any)
        let graph = builder.build()
        #expect(try graph.resolve(key) == 7)
        let value = try graph.resolve(erased)
        #expect(ObjectIdentifier(type(of: value)) == ObjectIdentifier(Int?.self))
    }

    #if canImport(ObjectiveC)
        private typealias Numbers = NSCache<NSString, NSNumber>
        private typealias Text = NSCache<NSString, NSString>

        @Test
        func objectiveCCachesRemainDistinctDespiteErasedTypeArguments() throws {
            let numbers = DependencyKey<Numbers>()
            let text = DependencyKey<Text>()
            let cache = Numbers()
            let builder = ContainerBuilder()
            try builder.register(numbers, instance: cache)
            let first = builder.build()
            #expect(try first.resolveIfPresent(text) == nil)
            try builder.register(text, lifetime: .singleton) { _ in Text() }
            let graph = builder.build()
            let words = try graph.resolve(text)
            #expect(try graph.resolve(numbers) === cache)
            #expect(try graph.resolve(text) === words)
            #expect(words !== cache)
        }

        @Test
        func genericCacheInputRejectsAnotherSpecializationAndSeparatesSessions() throws {
            let numbers = DependencyKey<Envelope<Numbers>>("cache")
            let text = DependencyKey<Envelope<Text>>("cache")
            let cache = Numbers()
            let words = Text()
            let builder = ContainerBuilder()
            try builder.registerScopeInput(numbers)
            let first = builder.build()
            do {
                _ = try first.makeScope(with: text, value: Envelope(value: words))
                Issue.record("A different generic specialization supplied a numeric cache input.")
            } catch let error as ResolutionError {
                #expect(error.kind == .missingScopeInput)
            }
            try builder.registerScopeInput(text)
            let graph = builder.build()
            let a = try graph.makeScope(with: numbers, value: Envelope(value: cache))
            let b = try graph.makeScope(with: text, value: Envelope(value: words))
            #expect(try a.resolve(numbers).value === cache)
            #expect(try b.resolve(text).value === words)
            #expect(throws: ResolutionError.self) { try a.resolveIfPresent(text) }
            #expect(throws: ResolutionError.self) { try b.resolveIfPresent(numbers) }
        }
    #endif

    @Test
    func diagnosticsDistinguishKeysWithoutRevealingTheirAddresses() throws {
        let first = DependencyKey<Int>("keyed#1")
        let second = DependencyKey<Int>("keyed#1")
        let builder = ContainerBuilder()
        try builder.register(first) { try $0.resolve(second) }
        try builder.register(second) { try $0.resolve(first) }
        do {
            _ = try builder.build().resolve(first)
            Issue.record("Expected a cycle.")
        } catch let error as ResolutionError {
            #expect(error.kind == .circularDependency)
            #expect(error.path.count == 3)
            #expect(error.path.first == error.path.last)
            #expect(Set(error.path).count == 2)
            #expect(!error.description.contains("keyed#1"))
            #expect(!error.description.contains("0x"))
        }
    }
}
