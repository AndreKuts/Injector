// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

import Foundation
import Injector
import Testing

@Suite
struct InjectorTests {
    struct TestService: Equatable {
        let id: UUID
    }

    @Test
    func extractReturnsSameInstance() {
        let injector: any Injector = DependencyInjector()
        let service = TestService(id: UUID())
        injector.inject(for: .singleton) { _ in service }
        let extracted: TestService = injector.extract(from: .singleton)

        #expect(extracted == service)
    }

    @Test
    func extractReturnsNewInstanceEachTime() {
        let injector: any Injector = DependencyInjector()
        injector.inject(for: .factory) { _ in TestService(id: UUID()) }
        let a: TestService = injector.extract(from: .factory)
        let b: TestService = injector.extract(from: .factory)

        #expect(a != b)
    }

    @Test
    func extractSingletonThenFactory() {
        let injector: any Injector = DependencyInjector()
        let uuid = UUID()
        injector.inject(for: .both) { _ in TestService(id: uuid) }
        let singleton: TestService = injector.extract(from: .singleton)
        let factory: TestService = injector.extract(from: .factory)

        #expect(singleton.id == uuid)
        #expect(factory.id == uuid)
    }

    @Test
    func removesBoth() {
        let injector: any Injector = DependencyInjector()
        injector.inject(for: .both) { _ in TestService(id: UUID()) }
        injector.eject(type: TestService.self, from: .both)

        #expect(throws: InjectorError.self) { try injector.extractThrows(from: .singleton) as TestService }
        #expect(throws: InjectorError.self) { try injector.extractThrows(from: .factory) as TestService }
    }

    @Test
    func missingSingletonThrowsError() {
        let injector: any Injector = DependencyInjector()

        #expect(throws: InjectorError.self) { try injector.extractThrows(from: .singleton) as TestService }
    }

    @Test
    func missingFactoryThrowsError() {
        let injector: any Injector = DependencyInjector()

        #expect(throws: InjectorError.self) { try injector.extractThrows(from: .factory) as TestService }
    }

    @Test
    func missingBothThrowsError() {
        let injector: any Injector = DependencyInjector()

        #expect(throws: InjectorError.self) { try injector.extractThrows(from: .both) as TestService }
    }

    @Test
    func getBothByDefault() {
        let injector: any Injector = DependencyInjector()
        let id = UUID()
        injector.inject(for: .both) { _ in TestService(id: id) }
        let extracted: TestService = injector.extract()

        #expect(extracted.id == id)
    }

    @Test
    func removesOnlySingleton() {
        let injector: any Injector = DependencyInjector()
        injector.inject(for: .both) { _ in TestService(id: UUID()) }
        injector.eject(type: TestService.self, from: .singleton)
        let factoryValue = try? injector.extractThrows(from: .factory) as TestService

        #expect(throws: InjectorError.self) {
            _ = try injector.extractThrows(from: .singleton) as TestService
        }
        #expect(factoryValue != nil)
    }

    @Test
    func removesOnlyFactory() {
        let injector: any Injector = DependencyInjector()
        injector.inject(for: .both) { _ in TestService(id: UUID()) }
        injector.eject(type: TestService.self, from: .factory)
        let singletonValue = try? injector.extractThrows(from: .singleton) as TestService

        #expect(singletonValue != nil)
        #expect(throws: InjectorError.self) { _ = try injector.extractThrows(from: .factory) as TestService }
    }

    @Test
    func extractOptionalReturnsNilForMissingDependency() {
        let injector: any Injector = DependencyInjector()
        let result = injector.extractOptional(from: .singleton) as TestService?

        #expect(result == nil)
    }

    @Test
    func extractOptionalViaFactory() {
        let injector: any Injector = DependencyInjector()
        injector.inject(for: .factory) { _ in TestService(id: UUID()) }
        let result = injector.extractOptional(from: .factory) as TestService?

        #expect(result != nil)
    }

    @Test
    func extractOptionalViaBothFallsBackToFactory() {
        let injector: any Injector = DependencyInjector()
        injector.inject(for: .factory) { _ in TestService(id: UUID()) }
        let result = injector.extractOptional(from: .both) as TestService?

        #expect(result != nil)
    }

    @Test
    func extractDoubleOptionalReturnsValueWhenRegistered() {
        let injector: any Injector = DependencyInjector()
        injector.inject(for: .singleton) { _ in TestService(id: UUID()) }
        let result = injector.extractOptional(from: .singleton) as TestService??

        #expect(result.flatMap { $0 } != nil)
    }

    @Test
    func extractDoubleOptionalReturnsNilWhenNotRegistered() {
        let injector: any Injector = DependencyInjector()
        let result = injector.extractOptional(from: .singleton) as TestService??

        #expect(result == nil)
    }

    @Test
    func injectTripleOptionalResolvesAsPlain() {
        let id = UUID()
        let injector: any Injector = DependencyInjector()
        injector.inject(for: .factory) { _ in TestService(id: id) as TestService??? }
        let result: TestService = injector.extract(from: .factory)

        #expect(result.id == id)
    }

    @Test
    func injectTripleOptionalResolvesAsSingleOptional() {
        let injector: any Injector = DependencyInjector()
        injector.inject(for: .factory) { _ in TestService(id: UUID()) as TestService??? }
        let result = injector.extractOptional(from: .factory) as TestService?

        #expect(result != nil)
    }

    @Test
    func injectTripleOptionalResolvesAsTripleOptional() {
        let injector: any Injector = DependencyInjector()
        injector.inject(for: .factory) { _ in TestService(id: UUID()) as TestService??? }
        let result = injector.extractOptional(from: .factory) as TestService???

        #expect(result.flatMap { $0 }.flatMap { $0 } != nil)
    }

    @Test
    func concurrentInjectAndExtract() async {
        let id = UUID()
        let injector = ConcurrentTestInjector()
        injector.inject(for: .singleton) { _ in TestService(id: id) }

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<1_000 {
                group.addTask {
                    let value: TestService = injector.extract(from: .singleton)
                    #expect(value.id == id)
                }
                group.addTask {
                    injector.inject(for: .singleton) { _ in TestService(id: id) }
                }
            }
        }
    }

    @Test
    func replacingAFactoryChangesSubsequentLookups() {
        let injector: any Injector = DependencyInjector()
        injector.inject(for: .factory) { _ in 1 }
        let first: Int? = injector.extractOptional(from: .factory)
        injector.inject(for: .factory) { _ in 2 }
        let second: Int? = injector.extractOptional(from: .factory)
        #expect(first == 1 && second == 2)
    }

    @Test
    func extractOptionalReturnsNilWhenFactoryNotRegistered() {
        let injector: any Injector = DependencyInjector()
        let result: TestService? = injector.extractOptional(from: .factory)

        #expect(result == nil)
    }
}

// Only used with isolated factories and immutable values in concurrency tests.
final class ConcurrentTestInjector: DependencyInjector, @unchecked Sendable {}
