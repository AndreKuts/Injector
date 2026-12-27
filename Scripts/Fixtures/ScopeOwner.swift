// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Dispatch
import Injector

// The compatibility jobs run this client with the actual legacy compiler.
private final class OwnedValue {
    deinit { dispatchPrecondition(condition: .onQueue(.main)) }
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
}
