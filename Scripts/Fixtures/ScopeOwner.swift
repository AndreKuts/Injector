// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Dispatch
import Injector
import InjectorUI

// The compatibility jobs run this client with the actual legacy compiler.
private final class OwnedValue {
    deinit { dispatchPrecondition(condition: .onQueue(.main)) }
}

private struct SessionView: Sendable {
    static let accountKey = DependencyKey<String>()
    @Injected
    var store: String
    @Injected(SessionView.accountKey)
    var account: String
}

@MainActor
func checkScopeOwner() async throws {
    let input = DependencyKey<OwnedValue>()
    let builder = ContainerBuilder()
    try builder.registerScopeInput(input)
    let scope = try builder.build().makeScope(with: input, value: OwnedValue())
    weak var released: OwnedValue?
    released = try scope.resolve(input)
    precondition(released != nil)
    await scope.close()
    precondition(released == nil && scope.isClosed)

    try InjectorRegistry.configure { registry in
        try registry.register("Store")
        try registry.register(for: .factory) { _ in SessionView() }
    }
    defer { InjectorRegistry.reset() }
    guard let snapshot = InjectorRegistry.resolve(), snapshot.isFrozen else {
        preconditionFailure("Expected a frozen registry")
    }
    try builder.registerScopeInput(SessionView.accountKey)
    let session = try builder.build().makeScope(with: SessionView.accountKey, value: "A")
    do {
        _ = try session.inject { try snapshot.extractThrows() as SessionView }
        preconditionFailure("A registry factory returned an unbound session owner")
    } catch InjectionError.missingContext {}
    let view = try session.inject { SessionView() }
    precondition(view.store == "Store" && view.account == "A")
    await session.close()
}
