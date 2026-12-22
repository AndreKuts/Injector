// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

import Foundation
import Injector
import Testing

@Suite
struct AsyncInjectorTests {
    final class AsyncMockService: Sendable {
        let id: UUID

        init(id: UUID = UUID()) {
            self.id = id
        }
    }

    @Test
    func extractReturnsSameInstanceForSingleton() async {
        let injector: any AsyncInjector = AsyncDependencyInjector()
        let service = AsyncMockService()
        await injector.inject(for: .singleton) { _ in service }
        let extracted: AsyncMockService = await injector.extract(from: .singleton)

        #expect(extracted === service)
    }

    @Test
    func extractReturnsNewInstanceForFactory() async {
        let injector: any AsyncInjector = AsyncDependencyInjector()
        await injector.inject(for: .factory) { _ in AsyncMockService() }
        let a: AsyncMockService = await injector.extract(from: .factory)
        let b: AsyncMockService = await injector.extract(from: .factory)

        #expect(a !== b)
    }

    @Test
    func extractBothYieldsSameValueForSingletonAndFactory() async {
        let injector: any AsyncInjector = AsyncDependencyInjector()
        let id = UUID()
        await injector.inject(for: .both) { _ in AsyncMockService(id: id) }
        let singleton: AsyncMockService = await injector.extract(from: .singleton)
        let factory: AsyncMockService = await injector.extract(from: .factory)

        #expect(singleton.id == id)
        #expect(factory.id == id)
    }

    @Test
    func ejectSingletonRemovesOnlySingleton() async {
        let injector: any AsyncInjector = AsyncDependencyInjector()
        await injector.inject(for: .both) { _ in AsyncMockService() }
        await injector.eject(type: AsyncMockService.self, from: .singleton)
        let factoryResolved = try? await injector.extractThrows(from: .factory) as AsyncMockService

        await #expect(throws: InjectorError.self) {
            _ = try await injector.extractThrows(from: .singleton) as AsyncMockService
        }
        #expect(factoryResolved != nil)
    }

    @Test
    func ejectFactoryRemovesOnlyFactory() async {
        let injector: any AsyncInjector = AsyncDependencyInjector()
        await injector.inject(for: .both) { _ in AsyncMockService() }
        await injector.eject(type: AsyncMockService.self, from: .factory)
        let singletonResolved = try? await injector.extractThrows(from: .singleton) as AsyncMockService

        await #expect(throws: InjectorError.self) {
            _ = try await injector.extractThrows(from: .factory) as AsyncMockService
        }
        #expect(singletonResolved != nil)
    }

    @Test
    func ejectBothRemovesAll() async {
        let injector: any AsyncInjector = AsyncDependencyInjector()
        await injector.inject(for: .both) { _ in AsyncMockService() }
        await injector.eject(type: AsyncMockService.self, from: .both)

        await #expect(throws: InjectorError.self) {
            _ = try await injector.extractThrows(from: .singleton) as AsyncMockService
        }
        await #expect(throws: InjectorError.self) {
            _ = try await injector.extractThrows(from: .factory) as AsyncMockService
        }
    }

    @Test
    func extractOptionalReturnsNilForMissingDependency() async {
        let injector: any AsyncInjector = AsyncDependencyInjector()
        let resolved = await injector.extractOptional(from: .singleton) as AsyncMockService?

        #expect(resolved == nil)
    }

    @Test
    func extractOptionalViaFactory() async {
        let injector: any AsyncInjector = AsyncDependencyInjector()
        await injector.inject(for: .factory) { _ in AsyncMockService() }
        let resolved = await injector.extractOptional(from: .factory) as AsyncMockService?

        #expect(resolved != nil)
    }

    @Test
    func extractOptionalViaBothFallsBackToFactory() async {
        let injector: any AsyncInjector = AsyncDependencyInjector()
        await injector.inject(for: .factory) { _ in AsyncMockService() }
        let resolved = await injector.extractOptional(from: .both) as AsyncMockService?

        #expect(resolved != nil)
    }

    @Test
    func extractDoubleOptionalReturnsValueWhenRegistered() async {
        let injector: any AsyncInjector = AsyncDependencyInjector()
        await injector.inject(for: .singleton) { _ in AsyncMockService() }
        let result = await injector.extractOptional(from: .singleton) as AsyncMockService??

        #expect(result.flatMap { $0 } != nil)
    }

    @Test
    func extractDoubleOptionalReturnsNilWhenNotRegistered() async {
        let injector: any AsyncInjector = AsyncDependencyInjector()
        let result = await injector.extractOptional(from: .singleton) as AsyncMockService??

        #expect(result == nil)
    }

    @Test
    func injectTripleOptionalResolvesAsPlain() async {
        let id = UUID()
        let injector: any AsyncInjector = AsyncDependencyInjector()
        await injector.inject(for: .factory) { _ in AsyncMockService(id: id) as AsyncMockService??? }
        let result: AsyncMockService = await injector.extract(from: .factory)

        #expect(result.id == id)
    }

    @Test
    func injectTripleOptionalResolvesAsSingleOptional() async {
        let injector: any AsyncInjector = AsyncDependencyInjector()
        await injector.inject(for: .factory) { _ in AsyncMockService() as AsyncMockService??? }
        let result = await injector.extractOptional(from: .factory) as AsyncMockService?

        #expect(result != nil)
    }

    @Test
    func injectTripleOptionalResolvesAsTripleOptional() async {
        let injector: any AsyncInjector = AsyncDependencyInjector()
        await injector.inject(for: .factory) { _ in AsyncMockService() as AsyncMockService??? }
        let result = await injector.extractOptional(from: .factory) as AsyncMockService???

        #expect(result.flatMap { $0 }.flatMap { $0 } != nil)
    }
}
