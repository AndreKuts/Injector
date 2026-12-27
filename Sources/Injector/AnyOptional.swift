// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

// Validate only declared Optional layers. An Optional hidden by Any or a protocol is a payload.
private protocol AnyOptional {
    var containsNil: Bool { get }
}

extension Optional: AnyOptional {
    fileprivate var containsNil: Bool {
        guard let wrapped = self else { return true }
        return isDeclaredNil(wrapped)
    }
}

func isDeclaredNil<Value>(_ value: Value) -> Bool {
    guard Value.self is AnyOptional.Type else { return false }
    return (value as? any AnyOptional)?.containsNil ?? false
}
