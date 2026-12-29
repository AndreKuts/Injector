// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

#if compiler(>=6.2) && os(macOS)
    import Foundation
    import Injector
    import InjectorUI
    import MachO
    import Testing

    // The macOS exit-test helper loads an instrumented test bundle too late for TSan
    // to install its interceptors. It exits before either test reaches the library.
    private func runsWithThreadSanitizer() -> Bool {
        (0..<_dyld_image_count()).contains { index in
            guard let path = _dyld_get_image_name(index) else { return false }
            return String(cString: path).contains("libclang_rt.tsan")
        }
    }

    @Suite(.disabled(if: runsWithThreadSanitizer(), "Run exit tests in unsanitized Debug and Release"))
    struct RegistryPreconditionTests {
        // Ensure a subprocess launch failure cannot satisfy a precondition test.
        private static let marker = "Reached registry precondition\n"

        @Test
        func unregisteredRequiredPropertyTraps() async throws {
            let result = try await #require(processExitsWith: .failure, observing: [\.standardErrorContent]) {
                await MainActor.run {
                    InjectorRegistry.reset()
                    let property = Injected<Int>()
                    FileHandle.standardError.write(Data(Self.marker.utf8))
                    _ = property.wrappedValue
                }
            }
            #expect(String(decoding: result.standardErrorContent, as: UTF8.self).contains(Self.marker))
        }

        @Test
        func unboundDirectPropertyCannotReadFromTheRegistry() async throws {
            let result = try await #require(processExitsWith: .failure, observing: [\.standardErrorContent]) {
                InjectorRegistry.inject(123)
                let property = Injected<Int>(DependencyKey<Int>())
                FileHandle.standardError.write(Data(Self.marker.utf8))
                _ = property.wrappedValue
            }
            #expect(String(decoding: result.standardErrorContent, as: UTF8.self).contains(Self.marker))
        }

        @Test
        func aFrozenSnapshotRejectsAnEagerWriteBeforeInvokingClientCode() async throws {
            let result = try await #require(processExitsWith: .failure, observing: [\.standardErrorContent]) {
                let registry = RegistryBuilder().build()
                FileHandle.standardError.write(Data(Self.marker.utf8))
                registry.inject { _ in
                    FileHandle.standardError.write(Data("Factory ran".utf8))
                    return 1
                }
            }
            let output = String(decoding: result.standardErrorContent, as: UTF8.self)
            #expect(output.contains(Self.marker))
            #expect(!output.contains("Factory ran"))
        }

        @Test
        func anAliasOfAPublishedSnapshotCannotEjectServices() async throws {
            let result = try await #require(processExitsWith: .failure, observing: [\.standardErrorContent]) {
                try InjectorRegistry.configure { try $0.register(42) }
                guard let alias = InjectorRegistry.resolve() else { return }
                FileHandle.standardError.write(Data(Self.marker.utf8))
                alias.eject(type: Int.self)
            }
            #expect(String(decoding: result.standardErrorContent, as: UTF8.self).contains(Self.marker))
        }

        @Test
        func legacyShorthandCannotMutateThePublishedSnapshot() async throws {
            let result = try await #require(processExitsWith: .failure, observing: [\.standardErrorContent]) {
                try InjectorRegistry.configure { try $0.register(42) }
                FileHandle.standardError.write(Data(Self.marker.utf8))
                InjectorRegistry.inject(43)
            }
            #expect(String(decoding: result.standardErrorContent, as: UTF8.self).contains(Self.marker))
        }

        @Test
        func nilSingletonTrapsAtRegistration() async throws {
            let result = try await #require(processExitsWith: .failure, observing: [\.standardErrorContent]) {
                await MainActor.run {
                    FileHandle.standardError.write(Data(Self.marker.utf8))
                    DependencyInjector().inject { _ -> Int? in nil }
                }
            }
            #expect(String(decoding: result.standardErrorContent, as: UTF8.self).contains(Self.marker))
        }
    }
#endif
