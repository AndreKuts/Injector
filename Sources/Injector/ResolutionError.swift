// Copyright (c) 2025 Andrew Kuts
// SPDX-License-Identifier: MIT

/// A registration or lookup failure. The standard description includes only local identifiers.
public struct ResolutionError: Error, CustomStringConvertible {
    /// The reason a registration or lookup failed.
    public enum Kind: String, Sendable {
        /// A registration already exists for this key.
        case duplicateRegistration
        /// No registration matched the requested key.
        case missingRegistration
        /// A factory or an asynchronous attempt would wait for itself.
        case circularDependency
        /// A singleton accessed session state or outlived its graph.
        case scopeViolation
        /// The requested scope has already begun closing.
        case scopeClosed
        /// The input was not declared or the scope was created without it.
        case missingScopeInput
        /// A supplied instance, input or factory result was invalid.
        case invalidValue
        /// The factory threw an error available in `underlyingError`.
        case factoryFailed
        /// Too many synchronous factories were entered without returning.
        case depthLimitExceeded
    }

    /// One dependency in the path. Numbers are local to this error, starting at one.
    public struct Step: Sendable, Equatable {
        /// The kind of dependency represented by a step.
        public enum Subject: Sendable {
            /// An identity key.
            case service
            /// A single attempt of a shared provider.
            case attempt
        }

        /// Whether the step identifies a service or a shared asynchronous attempt.
        public let subject: Subject
        /// Repeated occurrences of the same identity have the same number.
        public let id: Int
        /// Local identifier of the requesting scope, if the operation was scope-specific.
        public let scope: Int?
        /// Lifetime of the registration if one exists.
        public let lifetime: Lifetime?
        /// The optional client-supplied label. Keep this field out of production logs.
        public let label: String?

        fileprivate var summary: String {
            let prefix = subject == .attempt ? "attempt" : "service"
            let suffix = scope.map { "@scope#\($0)" } ?? ""
            return "\(prefix)#\(id)\(suffix)"
        }
    }

    private indirect enum Trace: Sendable {
        case end
        case service(ServiceKey, ScopeID?, Lifetime?, Trace)
        case attempts([Int])
    }

    /// A machine-readable category suitable for logging.
    public let kind: Kind
    /// The registration source, or the requesting factory for a missing key. Private context.
    public private(set) var file: String?
    /// The source line in the registration file.
    public private(set) var line: UInt?
    /// The original factory error, which may contain private data.
    public let underlyingError: (any Error)?
    private var trace: Trace

    /// The ordered dependency path with private diagnostic labels.
    public var steps: [Step] {
        var keys: [ServiceKey: Int] = [:]
        var scopes: [ObjectIdentifier: Int] = [:]
        var result: [Step] = []
        var cursor = trace
        while true {
            switch cursor {
            case .end: return result
            case .service(let key, let scope, let lifetime, let next):
                let number = keys[key] ?? (keys.count + 1)
                keys[key] = number
                let localScope = scope.map { scope in
                    let identity = ObjectIdentifier(scope)
                    let id = scopes[identity] ?? (scopes.count + 1)
                    scopes[identity] = id
                    return id
                }
                result.append(
                    Step(
                        subject: .service,
                        id: number,
                        scope: localScope,
                        lifetime: lifetime,
                        label: key.label
                    )
                )
                cursor = next
            case .attempts(let ids):
                for id in ids {
                    result.append(Step(subject: .attempt, id: id, scope: nil, lifetime: nil, label: nil))
                }
                return result
            }
        }
    }

    /// Redacted labels in request order, with no type names, addresses or client strings.
    public var path: [String] { steps.map(\.summary) }

    /// A diagnostic containing only the failure kind and local identifiers.
    public var description: String {
        let labels = path
        return labels.isEmpty ? kind.rawValue : "\(kind.rawValue): \(labels.joined(separator: " → "))"
    }

    init(
        _ kind: Kind,
        key: ServiceKey? = nil,
        scope: ScopeID? = nil,
        registration: Registration? = nil,
        file: String? = nil,
        line: UInt? = nil,
        cause: (any Error)? = nil
    ) {
        self.kind = kind
        self.file = registration?.file ?? file
        self.line = registration?.line ?? line
        underlyingError = cause
        trace = key.map { .service($0, scope, registration?.lifetime, .end) } ?? .end
    }

    // Convert transient identities while the attempts are alive. Never store their addresses.
    static func cycle(attempts: [ObjectIdentifier]) -> Self {
        var error = Self(.circularDependency)
        var numbers: [ObjectIdentifier: Int] = [:]
        error.trace = .attempts(
            attempts.map { attempt in
                let number = numbers[attempt] ?? (numbers.count + 1)
                numbers[attempt] = number
                return number
            }
        )
        return error
    }

    // Sharing the tail avoids copying the entire path for every unwinding factory.
    func requested(by key: ServiceKey, in scope: ScopeID?, at registration: Registration) -> Self {
        var error = self
        error.trace = .service(key, scope, registration.lifetime, trace)
        if error.file == nil {
            error.file = registration.file
            error.line = registration.line
        }
        return error
    }
}
