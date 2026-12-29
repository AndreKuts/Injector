// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import InjectorUI
import Testing

@Suite
struct RegistryValidationTests {
    private struct Config: Sendable { let id: Int }
    private struct Model: Sendable {
        @Injected
        var config: Config
        @Injected
        var optional: Int?
    }

    @Test
    func aMissingRequiredServiceFailsBeforeAnOwnerEscapes() throws {
        var builder = RegistryBuilder()
        try builder.register(for: .factory) { _ in Model() }
        let incomplete = builder.build()
        #expect(throws: InjectionError.missingDependency) { try incomplete.extractThrows() as Model }
        try builder.register(Config(id: 1))
        let complete = builder.build()
        let model: Model = try complete.extractThrows()
        #expect(model.config.id == 1)
        #expect(model.optional == nil)
        #expect(throws: InjectionError.missingDependency) { try incomplete.extractThrows() as Model }
    }

    @Test
    func aNestedFailureIsRetriedWithoutPoisoningThePropertyCache() throws {
        enum Failure: Error { case offline }
        let calls = RegistryCallCounter()
        var builder = RegistryBuilder()
        try builder.register(for: .factory) { _ -> Config in
            if calls.increment() == 1 { throw Failure.offline }
            return Config(id: 9)
        }
        try builder.register(for: .factory) { _ in Model() }
        let registry = builder.build()
        let service = Injected<Model>(using: registry)
        #expect(throws: Failure.offline) { try service.projectedValue.get() }
        #expect(try service.projectedValue.get().config.id == 9)
        #expect(service.wrappedValue.config.id == 9)
        #expect(calls.value == 2)
    }

    @Test
    func anAbsentOptionalIsDifferentFromAFailingRegistration() throws {
        struct OptionalOwner: Sendable {
            @Injected
            var config: Config?
        }
        var builder = RegistryBuilder()
        try builder.register(OptionalOwner())
        let absent: OptionalOwner = try builder.build().extractThrows()
        #expect(absent.config == nil)
        try builder.register(for: .factory) { source in Config(id: try source.extractThrows()) }
        #expect(throws: InjectionError.missingDependency) {
            try builder.register(OptionalOwner(), replacing: true)
        }
        let kept: OptionalOwner = try builder.build().extractThrows()
        #expect(kept.config == nil)
    }

    @Test
    func explicitLocalBindingOutlivesAnEagerFactorySnapshot() throws {
        struct Local: Sendable {
            @Injected
            var config: Config
            init(_ source: DependencyInjector) { _config = Injected(using: source) }
        }
        var builder = RegistryBuilder()
        try builder.register(Config(id: 8))
        try builder.register(for: .singleton) { source in Local(source) }
        let owner: Local = try builder.build().extractThrows()
        #expect(try owner.$config.get().id == 8)
    }

    @Test
    func nestedKeylessPropertiesDetectCycles() throws {
        final class Recursive: Sendable {
            let reference = Injected<Recursive>()
        }
        var builder = RegistryBuilder()
        try builder.register(for: .factory) { _ in Recursive() }
        let registry = builder.build()
        #expect(throws: InjectionError.circularDependency) { try registry.extractThrows() as Recursive }
    }

    @Test
    func boundPropertiesRetainValuesWithoutRetainingTheSnapshot() throws {
        weak var released: DependencyInjector?
        let model: Model
        do {
            var builder = RegistryBuilder()
            try builder.register(Config(id: 5))
            try builder.register(for: .factory) { _ in Model() }
            let registry = builder.build()
            released = registry
            model = try registry.extractThrows()
        }
        #expect(released == nil)
        #expect(model.config.id == 5)
    }
}
