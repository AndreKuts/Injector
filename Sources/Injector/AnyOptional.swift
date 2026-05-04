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
public protocol AnyOptional {

    /// Returns the type that is wrapped by the optional.
    ///
    /// For example, if the type is `Int?`, this will return `Int.self`.
    static func wrappedType() -> Any.Type

    /// Returns `Optional.none` of the conforming type boxed as `Any`.
    ///
    /// Used internally to produce a typed nil when the concrete Optional type is only known at runtime.
    static func nilValueAsAny() -> Any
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

    public static func wrappedType() -> Any.Type {
        Wrapped.self
    }

    public static func nilValueAsAny() -> Any {
        let value: Self = .none
        return value as Any
    }
}
