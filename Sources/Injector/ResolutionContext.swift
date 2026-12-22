// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

/// Synchronous lookups for one graph. No frame retains a resolver or a service.
struct ResolutionContext {
    private struct Frame {
        let key: ServiceKey
        let lifetime: Lifetime
        let scopeID: UInt64
        let newestScopeAtEntry: UInt64
    }

    private var frames: [Frame] = []
    private var lastScopeID: UInt64 = 0

    mutating func newScopeID() -> UInt64 {
        lastScopeID += 1
        return lastScopeID
    }

    func validateLifetime(_ registration: Registration, for key: ServiceKey) throws {
        if registration.lifetime == .scoped,
            frames.contains(where: { $0.lifetime == .singleton })
        {
            throw ResolutionError(.scopeViolation, path: [key], registration: registration)
        }
    }

    mutating func enter(_ key: ServiceKey, registration: Registration, scopeID: UInt64) throws {
        for frame in frames where frame.key == key {
            // Distinct existing scopes can refer to one another. A factory creating
            // a fresh scope to reenter itself would otherwise recurse indefinitely.
            if frame.lifetime != .scoped || frame.scopeID == scopeID || scopeID > frame.newestScopeAtEntry {
                throw ResolutionError(.circularDependency, path: [key], registration: registration)
            }
        }
        frames.append(
            Frame(
                key: key,
                lifetime: registration.lifetime,
                scopeID: scopeID,
                newestScopeAtEntry: lastScopeID
            )
        )
    }

    mutating func leave() {
        frames.removeLast()
    }
}
