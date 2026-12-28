// Copyright (c) 2026 Andrew Kuts
// SPDX-License-Identifier: MIT

import Injector
import InjectorUI

/// Public SDK declarations exercise both module qualification and wrapper serialization.
public struct Profile: Sendable {
    /// Session input registered by the host application.
    public static let accountKey = Injector.DependencyKey<String>()

    /// Shared registration supplied by the store SDK.
    @Injected
    public var store: String

    /// Direct access to the bound account.
    @Injected(Profile.accountKey)
    public var account: String

    /// Inferred throwing access to the same binding.
    @Injected(Profile.accountKey)
    public var checkedAccount

    /// Called inside the store SDK's assembly context.
    public init() {}
}
