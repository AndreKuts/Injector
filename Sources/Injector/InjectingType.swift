// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

/// Registration and lookup selection for the mutable container API.
@frozen
public enum InjectingType {
    /// Builds eagerly at registration and returns the stored value.
    case singleton

    /// Invokes the factory on every lookup.
    case factory

    /// Registers or removes both entries. Lookup prefers the singleton.
    case both
}
