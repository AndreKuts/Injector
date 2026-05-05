//  MIT License
//
//  Copyright (c) 2025 Andrew Kuts
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in all
//  copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
//  SOFTWARE.

/// Property wrapper for resolving and caching dependencies via an injector.
/// Injecting dependencies using ``InjectorRegistry``.
/// Supports both optional and non-optional types.
@propertyWrapper
public struct Injected<T> {

    private let injectType: InjectingType
    // Computed once at init; T is fixed for the lifetime of the wrapper.
    private let isOptional: Bool
    private var cached: T?

    /// Initializes the wrapper with an optional injection strategy. Default is `.both`.
    public init(_ injectType: InjectingType = .both) {
        self.injectType = injectType
        self.isOptional = T.self is AnyOptional.Type
    }

    public var wrappedValue: T {

        mutating get {

            if let cached {
                return cached
            }

            guard let injector = InjectorRegistry.resolve() else {
                preconditionFailure("Injector not registered dependency of type \(T.self) using \(injectType) in InjectorRegistry")
            }

            if isOptional {
                guard let value: T = injector.extractOptional(from: injectType) else {
                    preconditionFailure("Failed to resolve optional dependency of type \(T.self) using \(injectType)")
                }
                cached = value
                return value

            } else {

                let value: T = injector.extract(from: injectType)
                cached = value
                return value
            }
        }
    }
}
