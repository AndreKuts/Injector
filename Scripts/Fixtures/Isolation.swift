// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector

final class Mutable {
    var value = 0
}

func requireSendable<T: Sendable>(_ value: T) {}

// Compile each rejected use separately so one diagnostic cannot hide another.
func checkIsolation(_ state: Mutable) {
    #if SHARE_BUILDER
        requireSendable(ContainerBuilder())
    #elseif SHARE_RESOLVER
        requireSendable(ContainerBuilder().build())
    #elseif MUTABLE_RESULT
        _ = AsyncProvider<Mutable> { Mutable() }
    #elseif CAPTURE_MUTABLE
        _ = AsyncProvider { state.value }
    #elseif SHARED_CAPTURE_MUTABLE
        _ = AsyncProvider.shared { state.value }
    #elseif MUTABLE_CONTEXT
        _ = AsyncProvider.session(context: state) { $0.value }
    #elseif SESSION_CAPTURE_MUTABLE
        _ = AsyncProvider.session(context: 1) { $0 + state.value }
    #else
        let snapshot = state.value
        let _: Injector.Resolver = ContainerBuilder().build()
        requireSendable(DependencyKey<Mutable>())
        requireSendable(AsyncProvider { snapshot })
        requireSendable(AsyncProvider.shared { snapshot })
        requireSendable(AsyncProvider.session(context: snapshot) { $0 })
    #endif
}
