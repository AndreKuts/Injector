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

/// A protocol used to identify and inspect `Optional` types at runtime.
protocol AnyOptional {

    /// Returns the base (non-optional) type obtained by stripping all optional layers.
    ///
    /// For example, `Int??` returns `Int.self`.
    static func wrappedType() -> Any.Type

    /// Returns the innermost non-nil value by recursively unwrapping optional layers.
    ///
    /// Returns `nil` if any layer in the chain is `nil`.
    var innermostValue: Any? { get }
}


extension AnyOptional {

    /// Recursively unwraps Optional layers to return the underlying concrete type.
    /// For `MyService???`, returns `MyService.self`.
    static func baseType() -> Any.Type {
        var type: Any.Type = wrappedType()
        while let optional = type as? AnyOptional.Type {
            type = optional.wrappedType()
        }
        return type
    }
}


extension Optional: AnyOptional {

    static func wrappedType() -> Any.Type {
        if let nested = Wrapped.self as? AnyOptional.Type {
            return nested.wrappedType()
        }
        return Wrapped.self
    }

    var innermostValue: Any? {
        guard let wrapped = self else { return nil }
        if let nested = wrapped as? any AnyOptional {
            return nested.innermostValue
        }
        return wrapped
    }
}
