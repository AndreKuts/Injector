// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

struct ServiceKey: Hashable, Sendable {
    let type: Any.Type
    let name: String?

    init(_ type: Any.Type, _ name: String?) {
        self.type = baseType(type)
        self.name = name
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.type == rhs.type && lhs.name == rhs.name
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(type))
        hasher.combine(name)
    }
}

struct Registration {
    let lifetime: Lifetime
    let file: String
    let line: UInt
    let make: (Resolver) throws -> Any?
}
