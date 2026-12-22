// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

/// Lookup failure in the mutable container API.
public enum InjectorError: Error {
    /// No compatible registration satisfied the request.
    case typeNotFound(message: String? = nil)
}
