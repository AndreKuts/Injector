// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import InjectorUI

/// Registers the application service in a different dynamic library from its consumer.
public func configureStore(_ name: String) {
    InjectorRegistry.inject(name)
}

/// Assembles a feature supplied by the host without importing its module.
public func assemble<Model>(in scope: Injector.Resolver, _ make: () -> Model) throws -> Model {
    try scope.inject(make)
}
