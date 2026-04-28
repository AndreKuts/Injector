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
    private var cached: T?

    /// Initializes the wrapper with an optional injection strategy. Default is `.both`.
    public init(_ injectType: InjectingType = .both) {
        self.injectType = injectType
    }

    public var wrappedValue: T {

        mutating get {

            if let cached {
                return cached
            }

            guard let injector = InjectorRegistry.resolve() else {
                fatalError("Injector not registered dependency of type \(T.self) using \(injectType) in InjectorRegistry")
            }

            // Handling for optional types
            if T.self is AnyOptional.Type {

                let value: T? = injector.extractOptional(from: injectType)

                if let value {
                    cached = value
                    return value
                }

                // Dependency not registered — return nil as T without caching,
                // so a later registration is picked up on the next access.
                if let nilValue = (T.self as? AnyOptional.Type)?.nilValueAsAny() as? T {
                    return nilValue
                }
                preconditionFailure("Injector: unexpected failure constructing nil for \(T.self)")
            }

            // Default type handling
            else {

                let value: T = injector.extract(from: injectType)
                cached = value

                return value
            }
        }
    }
}
