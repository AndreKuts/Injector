# Injector

Injector is a dependency injection library for Swift applications. Define registrations at the application entry point, create a scope for each session and pass services to features through initializers. The library has no external dependencies.

Use direct initialization when a feature has a few fixed dependencies. A graph helps when multiple features share services, sessions need separate caches or tests and previews replace implementations.

## Installation and requirements

The graph API requires **Injector 1.3.0** or later. Link the `Injector` product to the target that uses it.

- In Xcode, add `https://github.com/AndreKuts/Injector.git` and select a compatible release.
- In SwiftPM, add `.package(url: "https://github.com/AndreKuts/Injector.git", from: "1.3.0")` to the package dependencies and `.product(name: "Injector", package: "Injector")` to the target dependencies.
- To use a checkout before the tag is available, add the local package in Xcode or use `.package(path: "../Injector")` in SwiftPM. Adjust the path to your checkout.

The [1.2.0 release](https://github.com/AndreKuts/Injector/tree/1.2.0) provides the mutable containers. The [migration guide](MIGRATION.md) explains how to adopt the graph API one feature at a time.

| Client toolchain | Swift tools | Swift language mode | Manifest                                          |
| ---------------- | ----------: | ------------------: | ------------------------------------------------- |
| Swift 6.2+       |         6.2 |                   6 | [Package.swift](Package.swift)                    |
| Swift 5.9–6.1    |         5.9 |                   5 | [Compatibility manifest](Package@swift-5.9.swift) |

Both manifests declare iOS 13, Mac Catalyst 13, macOS 10.15, tvOS 13 and watchOS 6. A toolchain can impose a higher minimum. For example, Apple Swift 6.4.4 accepts a direct Mac Catalyst target of 13.1 and rejects 13.0. The manifest retains its original platform declarations. The examples use Swift tools 6.2. Development tests use Swift Testing.

## Quick start

Register a protocol under its existential metatype. A registration for the concrete type alone does not register its protocols.

```swift
import Injector

protocol Catalog {
    func title() -> String
}

struct LocalCatalog: Catalog {
    func title() -> String { "Reading list" }
}

struct LibraryModel {
    let catalog: any Catalog
}

let builder = ContainerBuilder()
try builder.register((any Catalog).self, instance: LocalCatalog())
try builder.register(LibraryModel.self) { resolver in
    LibraryModel(catalog: try resolver.resolve((any Catalog).self))
}

let application = builder.build()
let model = try application.resolve(LibraryModel.self)
precondition(model.catalog.title() == "Reading list")
```

A key combines the base type and an optional name. Specify the same `name:` when registering and resolving a named service. The supplied metatype must match the declared result type. Duplicates require `replacing: true`. A replacement affects subsequent builds only.

## Lifetimes and sessions

| Registration         | Creation                | Reuse                                          |
| -------------------- | ----------------------- | ---------------------------------------------- |
| `instance:`          | Before registration     | All snapshots that include this registration   |
| `.singleton`         | First successful lookup | The graph and all its scopes                   |
| `.scoped`            | First successful lookup | One scope, including the root scope            |
| `.factory` (default) | Every lookup            | Each request invokes the factory               |

Use `application.makeScope()` for each signed-in session. At logout, release the scope and its consumers. Existing references remain valid until their owners release them. A service that retains its resolver can create a retain cycle.

A singleton cannot resolve a scoped service through the same graph, including through intermediate factories. If a scoped service needs its counterpart in another scope, create both scopes before resolving it. Reentering its factory through a newly created scope raises `circularDependency`.

The [runnable client](Examples/Sources/Client/main.swift) checks two sessions with a shared API client, a separate preview graph and both mutable containers.

## Isolation and cancellation

Keep each builder and its graphs in one isolation domain, such as `MainActor`. Lookups are synchronous and can populate caches. Resolve inputs first and pass `Sendable` services to concurrent tasks. Build independent graphs for parallel tests.

- `AsyncProvider { ... }` runs the operation in the caller's task. Long operations should cooperate with task cancellation.
- `AsyncProvider.shared { ... }` shares one attempt across copies. Cancelling a caller ends its wait. Work continues even if everyone cancels. Success caches the result and releases the factory. After failure the next caller retries.
- Keep session-specific providers in scoped registrations. A shared factory must never await its own provider. The synchronous graph cannot detect dependencies introduced later by async work.

## Errors and privacy

`resolveIfPresent` returns `nil` only for a missing requested key. A failed dependency of a registered factory propagates its error. Optional depths share one base key. A graph factory returning a declared `nil` fails with `invalidValue`. A boxed optional inside `Any` or a protocol retains its dynamic type.

Catch `ResolutionError` and branch on `kind`. The default description includes service types and replaces names with `[named]`. A missing dependency can produce this diagnostic.

```text
missingRegistration: ProfileModel → Repository → APIClient
```

The explicit properties `path`, `file`, `line` and `underlyingError` retain the original context across graphs. Metatype errors also expose `expectedType` and `actualType`. Treat client-provided fields as private. Log only approved fields, such as `kind.rawValue`. Injector sends no telemetry.

## Performance and development

Each lookup involves a type key and a registration lookup. For frequently used services, resolve once at the feature boundary and reuse the result. The [benchmarks](Examples/Sources/Benchmarks/main.swift) compare direct construction, cached and uncached resolution, optional conversion, error paths and concurrent reads.

```sh
swift run --package-path Examples Client
swift run --package-path Examples -c release Benchmarks
```

See the [contributor guide](CONTRIBUTING.md) for checks and measurement details, the [changelog](CHANGELOG.md) for behavior changes and the [MIT license](LICENSE) for usage terms.
