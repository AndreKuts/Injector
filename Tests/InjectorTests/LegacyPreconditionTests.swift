// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

#if compiler(>=6.2) && os(macOS)
    import Foundation
    import Injector
    import Testing

    /// Each body runs in a fresh subprocess with an empty registry.
    @Suite
    struct LegacyPreconditionTests {
        // A subprocess that failed to launch must not satisfy a failure expectation.
        private static let marker = Array("Injector precondition reached\n".utf8)

        private static func markCallSite() {
            FileHandle.standardError.write(Data(marker))
        }

        @Test
        func requiredValueMustBeRegistered() async throws {
            let result = try await #require(processExitsWith: .failure, observing: [\.standardErrorContent]) {
                Self.markCallSite()
                let _: Int = DependencyInjector().extract()
            }
            #expect(result.standardErrorContent.starts(with: Self.marker))
        }

        @Test
        func requiredAsyncValueMustBeRegistered() async throws {
            let result = try await #require(processExitsWith: .failure, observing: [\.standardErrorContent]) {
                Self.markCallSite()
                let _: Int = await AsyncDependencyInjector().extract(from: .both)
            }
            #expect(result.standardErrorContent.starts(with: Self.marker))
        }

        @Test
        func requiredPropertyNeedsContainer() async throws {
            let result = try await #require(processExitsWith: .failure, observing: [\.standardErrorContent]) {
                var property = Injected<Int>()
                Self.markCallSite()
                _ = property.wrappedValue
            }
            #expect(result.standardErrorContent.starts(with: Self.marker))
        }

        @Test
        func expiredBindingCannotResolveARequiredProperty() async throws {
            let result = try await #require(processExitsWith: .failure, observing: [\.standardErrorContent]) {
                let global = DependencyInjector()
                global.inject(for: .singleton) { _ in 1 }
                InjectorRegistry.register(global)
                var property: Injected<Int>
                do {
                    let local = DependencyInjector()
                    local.inject(for: .singleton) { _ in 2 }
                    property = Injected(using: local)
                }
                Self.markCallSite()
                _ = property.wrappedValue
            }
            #expect(result.standardErrorContent.starts(with: Self.marker))
        }

        @Test
        func singletonCannotBeNil() async throws {
            let result = try await #require(processExitsWith: .failure, observing: [\.standardErrorContent]) {
                Self.markCallSite()
                DependencyInjector().inject(for: .singleton) { _ -> Int? in nil }
            }
            #expect(result.standardErrorContent.starts(with: Self.marker))
        }
    }
#endif
