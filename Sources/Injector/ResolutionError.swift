// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

/// A registration or lookup failure, including recursive legacy factory calls.
public struct ResolutionError: Error, CustomStringConvertible {
    /// The reason registration or lookup failed.
    public enum Kind: String, Sendable {
        /// A registration already exists for this type and name.
        case duplicateRegistration

        /// No registration matched the requested key.
        case missingRegistration

        /// The active path revisited the same registration.
        case circularDependency

        /// A singleton attempted to capture a scoped service.
        case scopeViolation

        /// The runtime metatype and declared factory result type differ.
        case invalidMetatype

        /// A factory produced `nil` or an incompatible value.
        case invalidValue

        /// The factory threw an error available in `underlyingError`.
        case factoryFailed
    }

    /// The category of the failure.
    public let kind: Kind

    /// The factory's declared result type for an invalid metatype registration.
    public let expectedType: String?

    /// The runtime metatype supplied at the call site.
    public let actualType: String?

    /// Source of the offending registration, or the requesting factory for a missing key.
    public private(set) var file: String?

    /// The source line in the registration file.
    public private(set) var line: UInt?

    /// The original error thrown by the factory, if available.
    public let underlyingError: (any Error)?

    // Leaf-first storage lets each requesting factory append a frame during unwinding.
    private var trace: [ServiceKey]

    /// Service labels from the initial request to the failure, including registration names.
    /// Treat names as client data. Use `description` for diagnostics without client input.
    public var path: [String] { labels(includeNames: true) }

    /// A diagnostic containing the failure kind and service types.
    /// Registration names, source locations and factory errors remain available separately.
    public var description: String {
        var message = "\(kind.rawValue): \(labels(includeNames: false).joined(separator: " → "))"
        if let expectedType, let actualType {
            message += " (expected \(expectedType), got \(actualType))"
        }
        return message
    }

    init(
        _ kind: Kind,
        path: [ServiceKey],
        registration: Registration?,
        cause: (any Error)? = nil,
        expectedType: String? = nil,
        actualType: String? = nil
    ) {
        self.kind = kind
        trace = path.reversed()
        self.expectedType = expectedType
        self.actualType = actualType
        file = registration?.file
        line = registration?.line
        underlyingError = cause
    }

    // Each throwing factory contributes exactly one frame even across graph boundaries.
    func requested(by key: ServiceKey, at registration: Registration) -> Self {
        var error = self
        error.trace.append(key)
        if error.file == nil {
            error.file = registration.file
            error.line = registration.line
        }
        return error
    }

    private func labels(includeNames: Bool) -> [String] {
        // Derive each short type name once. Qualify only ambiguous labels.
        var seen: [String: ObjectIdentifier] = [:]
        var ambiguous: Set<String> = []
        var labels = trace.reversed().map { key in
            let label = String(describing: key.type)
            let type = ObjectIdentifier(key.type)
            if let previous = seen.updateValue(type, forKey: label), previous != type {
                ambiguous.insert(label)
            }
            return label
        }
        for (index, key) in trace.reversed().enumerated() {
            if ambiguous.contains(labels[index]) {
                labels[index] = String(reflecting: key.type)
            }
            if let name = key.name {
                labels[index] += includeNames ? "[\(name)]" : "[named]"
            }
        }
        return labels
    }
}
