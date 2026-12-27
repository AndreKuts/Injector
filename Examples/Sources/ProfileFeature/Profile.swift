// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

/// The feature has no dependency on a container, a session owner or a concrete transport.
public struct Profile: Sendable {
    private let load: @Sendable () async throws -> String

    /// Accepts a live operation or a test double from the assembly.
    public init(load: @escaping @Sendable () async throws -> String) {
        self.load = load
    }

    /// Loads the profile name for this screen's session.
    public func name() async throws -> String {
        try await load()
    }
}
