// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

/// The process-wide bindings for ``Injector`` and ``AsyncInjector``.
///
/// Each binding retains its container until replacement. Use a local graph for independent sessions.
public enum InjectorRegistry {
    static let syncRegistry = LockedValueBox<any Injector>()
    static let asyncRegistry = LockedValueBox<any AsyncInjector>()

    /// Replaces the synchronous container without changing cached property values.
    public static func register(_ injector: some Injector) {
        syncRegistry.register(injector)
    }

    /// Replaces the asynchronous container independently of the synchronous binding.
    public static func register(_ asyncInjector: some AsyncInjector) {
        asyncRegistry.register(asyncInjector)
    }

    /// Returns the current synchronous container, if any.
    public static func resolve() -> (any Injector)? {
        syncRegistry.resolve()
    }

    /// Returns the current asynchronous container, if any.
    public static func resolveAsync() -> (any AsyncInjector)? {
        asyncRegistry.resolve()
    }
}
