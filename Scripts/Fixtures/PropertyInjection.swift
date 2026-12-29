// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import InjectorUI

// The wrapper must leave the core module name available when both products are imported.
private let title = Injector.DependencyKey<String>()
private let local = DependencyKey<Mutable>()

private final class Mutable {
    var count = 0
}

// Keep synchronous reads available to detached tasks under both isolation defaults.
// Swift 6.2 rejects an explicit nonisolated modifier on a type with wrapped properties.
private nonisolated enum Storefront {
    struct PublicProfile: Sendable {
        func name() -> String { "Store" }
    }

    struct Worker: Sendable {
        @Injected
        private var profile: PublicProfile

        @Injected(title)
        var text: String

        @Injected(title)
        var checked

        func name() -> String { profile.name() + text }
    }
}

#if NONSENDABLE_PROPERTY
    private struct Consumer {
        @Injected
        var value: Mutable
    }
#elseif NONSENDABLE_KEY
    private struct Consumer: Sendable {
        @Injected(local)
        var value: Mutable
    }
#elseif MUTABLE_ACTOR_KEY
    private actor Consumer {
        @Injected(local)
        var value: Mutable

        func increment() { value.count += 1 }
    }
#elseif MUTABLE_ACTOR_INFERRED
    private actor Consumer {
        @Injected(local)
        var value

        func increment() throws { try value().count += 1 }
    }
#elseif MISMATCHED_KEY
    private struct Consumer {
        @Injected(title)
        var value: Int
    }
#elseif INJECT_ASYNC
    private func makeWorker(in scope: Injector.Resolver) throws -> Storefront.Worker {
        try scope.inject {
            await Task.yield()
            return Storefront.Worker()
        }
    }
#else
    private func checkProperty(in scope: Injector.Resolver, state: Mutable) async throws {
        #if MUTABLE_REGISTRATION
            InjectorRegistry.inject(state)
        #elseif WRONG_REGISTRY_TYPE
            InjectorRegistry.inject(1, as: String.self)
        #elseif MUTABLE_LOOKUP
            let _: Mutable = try DependencyInjector().extractThrows()
        #elseif MUTABLE_FACTORY_RESULT
            DependencyInjector().inject(for: .factory) { _ in Mutable() }
        #elseif MUTABLE_FACTORY_CAPTURE
            DependencyInjector().inject(for: .factory) { _ in state.count }
        #elseif MUTABLE_BUILDER_INSTANCE
            var builder = RegistryBuilder()
            try builder.register(state)
        #elseif MUTABLE_BUILDER_RESULT
            var builder = RegistryBuilder()
            try builder.register(for: .factory) { _ in Mutable() }
        #elseif MUTABLE_BUILDER_CAPTURE
            var builder = RegistryBuilder()
            try builder.register(for: .factory) { _ in state.count }
        #elseif WRONG_BUILDER_TYPE
            var builder = RegistryBuilder()
            try builder.register(1, as: String.self)
        #elseif WRONG_PROPERTY_TYPE
            let worker = try scope.inject { Storefront.Worker() }
            let _: Int = worker.text
        #else
            try InjectorRegistry.configure { registry in
                try registry.register(Storefront.PublicProfile())
                try registry.register(for: .factory) { source in
                    let profile: Storefront.PublicProfile = try source.extractThrows()
                    return profile.name()
                }
            }
            let worker = try scope.inject { Storefront.Worker() }
            _ = try worker.checked()
            _ = await Task.detached { worker.name() }.value
        #endif
    }
#endif
