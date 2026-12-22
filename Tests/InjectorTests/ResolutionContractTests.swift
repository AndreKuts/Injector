// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

import Dispatch
import Foundation
import Injector
import Testing

@Suite
struct ResolutionContractTests {
    @Test
    func defaultLookupFallsBackToFactory() throws {
        let container = DependencyInjector()
        container.inject(for: .factory) { _ in 42 }
        let plain: Int = container.extract()
        let optional: Int? = container.extract()
        let throwing: Int? = try container.extractThrows(from: .both)
        let explicitOptional: Int? = container.extractOptional(from: .both)
        #expect(plain == 42)
        #expect(optional == 42)
        #expect(throwing == 42)
        #expect(explicitOptional == 42)
    }

    @Test(arguments: [InjectingType.singleton, .factory, .both])
    func actorUsesBaseKey(_ kind: InjectingType) async throws {
        let container = AsyncDependencyInjector()
        await container.inject(for: kind) { _ in 42 }
        let plain: Int = await container.extract(from: kind)
        let optional: Int? = await container.extract(from: kind)
        let throwing: Int? = try await container.extractThrows(from: kind)
        let explicitOptional: Int? = await container.extractOptional(from: kind)
        #expect(plain == 42)
        #expect(optional == 42)
        #expect(throwing == 42)
        #expect(explicitOptional == 42)
    }

    @Test
    func missingOptionalStillThrowsForRequiredLookup() async {
        let sync = DependencyInjector()
        let actor = AsyncDependencyInjector()
        #expect(throws: InjectorError.self) {
            let _: Int? = try sync.extractThrows(from: .both)
        }
        await #expect(throws: InjectorError.self) {
            let _: Int? = try await actor.extractThrows(from: .both)
        }
    }

    // This probe bounds the wait so a lock held during deinit cannot hang the suite.
    private final class Token {
        let onRelease: () -> Void

        init(_ onRelease: @escaping () -> Void) { self.onRelease = onRelease }

        deinit { onRelease() }
    }

    private final class ReadProbe {
        let started = DispatchSemaphore(value: 0)
        let completed = DispatchSemaphore(value: 0)
        var finishedDuringRelease = false

        func run(_ read: @escaping @Sendable () -> Void) {
            // The test runner can saturate the shared worker pool while these probes wait.
            Thread.detachNewThread { [started, completed] in
                started.signal()
                read()
                completed.signal()
            }
            guard started.wait(timeout: .now() + 3) == .success else {
                Issue.record("Reader did not start.")
                return
            }
            finishedDuringRelease = completed.wait(timeout: .now() + 1) == .success
        }

        func verify() {
            if !finishedDuringRelease {
                #expect(completed.wait(timeout: .now() + 3) == .success)
            }
            #expect(finishedDuringRelease)
        }
    }

    @Test
    func ejectionReleasesSingletonOutsideLock() {
        let container = ConcurrentTestInjector()
        let probe = ReadProbe()
        container.inject(for: .singleton) { [weak container] _ in
            Token { [weak container] in
                probe.run { [weak container] in let _: Int? = container?.extractOptional(from: .both) }
            }
        }
        container.eject(type: Token.self, from: .both)
        probe.verify()
    }

    @Test
    func replacementReleasesPreviousValueOutsideLock() {
        let box = LockedValueBox<Token>()
        let probe = ReadProbe()
        box.register(Token { [weak box] in probe.run { [weak box] in _ = box?.resolve() } })
        box.register(Token {})
        probe.verify()
    }
}

extension ResolutionContractTests {
    @Test
    func lookupMatrixAndEjectionByOptionalKey() async throws {
        let strategies: [InjectingType] = [.singleton, .factory, .both]
        for registration in strategies {
            let container = DependencyInjector()
            let actor = AsyncDependencyInjector()
            container.inject(for: registration) { _ in 42 as Int??? }
            await actor.inject(for: registration) { _ in 42 as Int??? }
            for lookup in strategies {
                let found = registration == .both || lookup == .both || registration == lookup
                let sync: Int??? = container.extractOptional(from: lookup)
                let other: Int??? = await actor.extractOptional(from: lookup)
                if found {
                    #expect(sync == 42)
                    #expect(other == 42)
                    let a: Int?? = try container.extractThrows(from: lookup)
                    let b: Int?? = try await actor.extractThrows(from: lookup)
                    #expect(a == 42 && b == 42)
                } else {
                    #expect(sync == nil && other == nil)
                    #expect(throws: InjectorError.self) {
                        let _: Int? = try container.extractThrows(from: lookup)
                    }
                    await #expect(throws: InjectorError.self) {
                        let _: Int? = try await actor.extractThrows(from: lookup)
                    }
                }
            }
            container.eject(type: Int?.self, from: .both)
            await actor.eject(type: Int??.self, from: .both)
            let a: Int? = container.extractOptional(from: .both)
            let b: Int? = await actor.extractOptional(from: .both)
            #expect(a == nil && b == nil)
        }
    }

    @Test
    func instanceTakesPrecedenceAndFactoryCanMutateContainer() {
        let injector = DependencyInjector()
        injector.inject(for: .singleton) { _ in 1 }
        var calls = 0
        injector.inject(for: .factory) { resolver in
            calls += 1
            resolver.inject(for: .singleton) { _ in "ready" }
            resolver.eject(type: Int.self, from: .factory)
            return 2
        }
        let first: Int? = injector.extract()
        #expect(first == 1 && calls == 0)
        injector.eject(type: Int.self, from: .singleton)
        let second: Int? = injector.extract()
        #expect(second == 2 && calls == 1)
        let ready: String = injector.extract()
        #expect(ready == "ready")
        let gone: Int? = injector.extractOptional(from: .both)
        #expect(gone == nil)
    }

    @Test
    func handlesLegacyFactoryRecursionAndClearsPath() {
        let first = DependencyInjector()
        let second = DependencyInjector()
        second.inject(for: .factory) { _ in 7 }
        first.inject(for: .factory) { resolver -> Int in
            do {
                let _: Int = try resolver.extractThrows(from: .both)
                Issue.record("Expected cycle.")
            } catch let error as ResolutionError {
                #expect(error.kind == .circularDependency)
                #expect(error.path == ["Int", "Int"])
            } catch { Issue.record(error) }
            return second.extract()
        }
        for _ in 0..<2 {
            let result: Int = first.extract()
            #expect(result == 7)
        }
    }

    @Test
    func concurrentReadReplaceAndEject() async {
        let container = ConcurrentTestInjector()
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<500 {
                group.addTask {
                    container.inject(for: .both) { _ in i }
                    let value: Int? = container.extractOptional(from: .factory)
                    if let value { #expect((0..<500).contains(value)) }
                    container.eject(type: Int.self, from: .both)
                }
            }
        }
    }
}

extension ResolutionContractTests {
    @Test
    func optionalExtractionOfMissingEntryRemainsNonfatal() async {
        let container = DependencyInjector()
        let actor = AsyncDependencyInjector()
        let a: Int? = container.extract()
        let b: Int?? = await actor.extract()
        #expect(a == nil && b == nil)
    }

    @Test
    func nilFactoryIsDistinctFromMissingKey() async throws {
        let container = DependencyInjector()
        let actor = AsyncDependencyInjector()
        container.inject(for: .factory) { _ -> Int? in nil }
        await actor.inject(for: .factory) { _ -> Int? in nil }
        let a: Int? = try container.extractThrows(from: .both)
        let b: Int? = try await actor.extractThrows(from: .both)
        #expect(a == nil && b == nil)
        let c: Int?? = container.extractOptional(from: .both)
        let d: Int?? = await actor.extractOptional(from: .both)
        #expect(c != nil && d != nil)
        #expect(throws: InjectorError.self) {
            let _: Int = try container.extractThrows(from: .both)
        }
    }

    @Test
    func replacementReleasesFactoryCapturesOutsideLock() {
        let container = ConcurrentTestInjector()
        let probe = ReadProbe()

        func register() {
            let token = Token { [weak container] in
                probe.run { [weak container] in
                    let _: Int? = container?.extractOptional(from: .both)
                }
            }
            container.inject(for: .factory) { _ in token }
        }
        register()
        container.inject(for: .factory) { _ in Token {} }
        probe.verify()
    }
}

extension ResolutionContractTests {
    @Test
    func nilFromAnOptionalAnyFactoryCannotSatisfyARequiredLookup() async throws {
        let sync = DependencyInjector()
        sync.inject(for: .factory) { _ -> Any? in nil }
        #expect(throws: InjectorError.self) {
            let _: Any = try sync.extractThrows(from: .factory)
        }
        let optional: Any? = try sync.extractThrows(from: .factory)
        #expect(optional == nil)

        func check(_ actor: isolated AsyncDependencyInjector) async throws {
            await actor.inject(for: .factory) { _ -> Any? in nil }
            do {
                let _: Any = try await actor.extractThrows(from: .factory)
                Issue.record("An absent value satisfied a required lookup.")
            } catch is InjectorError {}
            let optional: Any? = try await actor.extractThrows(from: .factory)
            #expect(optional == nil)
        }

        try await check(AsyncDependencyInjector())
    }
}
