// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector

#if canImport(InjectorUI)
    import InjectorUI
#endif

private final class Service: Sendable {}

private struct Consumer {
    @Injected(.factory)
    var service: Service
}

// The 1.3.0 getter mutates the wrapper on the first read.
private func read(_ consumer: inout Consumer) -> Service {
    consumer.service
}

func checkRegistryCopies() {
    let registry = DependencyInjector()
    let original = Service()
    let replacement = Service()
    registry.inject(for: .factory) { _ in original }
    InjectorRegistry.register(registry)
    var first = Consumer()
    var copy = first
    precondition(read(&first) === original)

    registry.inject(for: .factory) { _ in replacement }
    #if canImport(InjectorUI)
        precondition(read(&copy) === original)
        print("Verified the shared 2.x property cache across copies")
    #else
        precondition(read(&copy) === replacement)
        print("Verified independent pre-read copies on 1.3.0")
    #endif
    var fresh = Consumer()
    precondition(read(&fresh) === replacement)
}
