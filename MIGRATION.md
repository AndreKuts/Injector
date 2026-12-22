# Migrating from Injector 1.2.0

The upcoming 1.3.0 API supports incremental migration. The original protocols, mutable containers, global registry and property wrapper remain available. No new protocol requirements were added. Existing code can continue to register a protocol by casting the builder result.

```swift
import Injector

protocol APIService: Sendable {}
struct DefaultService: APIService {}

let injector: any Injector = DependencyInjector()
injector.inject(for: .factory) { _ in DefaultService() as any APIService }
let api: any APIService = injector.extract()

let asyncInjector: any AsyncInjector = AsyncDependencyInjector()
await asyncInjector.inject(for: .both) { _ in DefaultService() as any APIService }
let asyncAPI: any APIService = await asyncInjector.extract()
```

## Build the same service in a graph

```swift
let builder = ContainerBuilder()
try builder.register((any APIService).self) { _ in DefaultService() }
let graph = builder.build()
let service = try graph.resolve((any APIService).self)
```

A graph factory can throw. Handle `ResolutionError.kind` at the application entry point. Its description omits client-provided names, file locations and underlying errors. Retrieve those fields only when appropriate for the destination.

## Migrate at the application entry point

1. Register existing instances in a local `ContainerBuilder`. Group feature registrations in plain functions. Build once and pass services through initializers.
2. Move each service to a lifetime deliberately. Legacy singleton registration creates the object immediately. Use an instance for the same timing, or choose a lazy singleton. For a legacy `.both` registration, give the second factory a distinct name and request it explicitly.
3. Create a scope for each signed-in session. Replace dependencies on the builder before building the test or preview graph. A replacement does not change existing snapshots.
4. Register actors as instances. Use `AsyncProvider` for asynchronous work. The original `AsyncInjector` keeps its synchronous builders and unrestricted generic types for compatibility. The Swift 6 conformance uses `@preconcurrency` to preserve existing protocol signatures. The caller remains responsible for isolating non-Sendable results. New code should pass Sendable values across isolation boundaries.

Use `AsyncProvider.shared` for a resource that multiple callers can initialize together. Cancelling a caller stops its wait. The operation continues, caches a success and releases the factory. A later call retries after failure. Keep a session-specific provider in a scoped registration so a new session starts with a fresh resource.

| Original API                   | New graph API                                                                               |
| ------------------------------ | ------------------------------------------------------------------------------------------- |
| `inject(for: .singleton)`      | `register(T.self, instance: value)` for eager creation                                      |
| `inject(for: .factory)`        | `register(T.self) { resolver in ... }`                                                      |
| `extractThrows(from: .both)`   | `try graph.resolve(T.self)`                                                                 |
| `extractOptional(from: .both)` | `try graph.resolveIfPresent(T.self)`                                                        |
| Global test override           | Register with `replacing: true` and build a new snapshot                                    |
| `eject`                        | Keep the mutable API if live removal is essential, otherwise release the old scope or graph |

## Behavior fixes in the original API

- `T`, `T?` and nested optionals use the same key. A missing singleton no longer hides an available factory. Required throwing lookups report a missing registration even when their result type is optional.
- A missing optional property or optional nonthrowing lookup returns `nil`. A property retries on later reads after an absent registration. A registered factory can explicitly produce `nil` for an optional result. In particular, a factory returning `nil` as `Any?` cannot satisfy a required `Any` lookup. Missing required nonthrowing values and `nil` singletons still fail a precondition.
- The mutable synchronous container snapshots a registration under a lock. A factory can finish after the registration has been replaced or removed. Factory execution and final release of removed entries occur outside the lock. Synchronize mutable services and factory captures yourself. `LockedValueBox` protects the stored reference only.
- A recursive synchronous factory lookup via `extractThrows` can throw `ResolutionError` with kind `.circularDependency`. Handle the error at the nested lookup. Legacy factory closures cannot throw through the graph. Use the new resolver to propagate errors automatically.
- `@Injected` still caches the first successful result per property, including a factory result. Existing properties using the global registry choose the current container on first access. The legacy getter mutates its cache, so prefer initializer injection for immutable views.

## Local property bindings

Use `_service = Injected(using: injector)` in the owner's initializer to pin a property to a specific container. A class-based injector is held weakly to avoid a reference cycle when it stores the owner as a singleton. Keep the container alive at the application or session entry point. A value-type injector is stored by value.

If the container is released before the first successful lookup, an optional property returns `nil` and a required property fails its precondition. An explicit binding never switches to the global registry. A successfully cached value remains available.

## Registration identity and type erasure

- Cycle detection in the mutable container tracks the active factory registration. A replacement factory for the same key can run immediately.
- Use the declared type at registration. For example, pass `Base.self` with a factory returning `Base`. A narrower runtime key is rejected with `invalidMetatype` and leaves the previous registration intact.
- Only declared Optional layers are normalized. An Optional inside `Any` or a protocol remains a value of its original type, even when requested through `Any?`, nested optionals or `@Injected`. Clients that depended on implicit unwrapping of erased values should explicitly unwrap them before registration.

See the [quick start](README.md#quick-start) and [client example](Examples/Sources/Client/main.swift) for complete registration and lookup examples.
