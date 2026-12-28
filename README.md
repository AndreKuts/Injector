# Injector

Injector is a Swift dependency graph for assembling features, sharing resources and separating signed-in sessions. The application declares typed keys, registers services and passes dependencies to feature initializers. Feature modules can stay independent of Injector.

**Injector 2.0.0** introduces typed keys, scoped resources and the optional `@Injected` property wrapper. See [migration from 1.x or RC.1](MIGRATION.md) for the typed graph and the optional 1.3-style registry in `InjectorUI`. There are no external package dependencies, build plugins, generated sources or binary targets.

## Installation

Open `Package.swift` in Xcode or use `.package(path: "../Injector")` in SwiftPM. Link `.product(name: "Injector", package: "Injector")` to targets that assemble services. Add `.product(name: "InjectorUI", package: "Injector")` to targets using [`@Injected`](#property-injection).

Add `.package(url: "https://github.com/AndreKuts/Injector.git", from: "2.0.0")` to accept compatible 2.x releases. Use `exact: "2.0.0"` to pin the [first stable 2.x release](https://github.com/AndreKuts/Injector/releases/tag/2.0.0). Test the versioned dependency with your other packages before deployment.

**Link one copy of each module per process** when sharing registry or assembly state. Embedding separate static copies in two dynamic frameworks gives each its own registry and property context. A missing binding may go unnoticed by the other framework's assembly. See [SDK integration and diagnostics](RELEASE.md#multiple-frameworks).

| Consumer compiler | Manifest                                           | Library language |
| ----------------- | -------------------------------------------------- | ---------------- |
| Swift 6.2+        | [Package.swift](Package.swift)                     | Swift 6          |
| Swift 5.9–6.1     | [Package@swift-5.9.swift](Package@swift-5.9.swift) | Swift 5          |

Both manifests declare iOS 13, Mac Catalyst 13, macOS 10.15, tvOS 13 and watchOS 6. A specific SDK may enforce a higher minimum. Development tests use Swift Testing and Swift 6.2 or newer. Strict concurrency diagnostics depend on the consuming target's language mode and settings.

## Build a graph

```swift
import Injector

protocol Catalog: Sendable {
    func title() -> String
}

struct LocalCatalog: Catalog {
    func title() -> String { "Reading list" }
}

struct Library: Sendable {
    let catalog: any Catalog
}

enum Keys {
    static let catalog = DependencyKey<any Catalog>("catalog")
    static let library = DependencyKey<Library>()
}

let builder = ContainerBuilder()
try builder.register(Keys.catalog, instance: LocalCatalog())
try builder.register(Keys.library) { resolver in
    Library(catalog: try resolver.resolve(Keys.catalog))
}
let app = builder.build()
let library = try app.resolve(Keys.library)
precondition(library.catalog.title() == "Reading list")
```

A key's identity determines the registration. Keep each key in a constant shared by the registration and lookup sites. Two keys with the same type and label are independent. Labels are optional private context. Never use credentials or customer identifiers as labels.

The key's type is checked at the call site. Require `Sendable` on protocols used across tasks. Preserve the key's static type throughout its life. Never cast a key through `Any` or dynamic metadata to another specialization. Swift can erase marker protocols and the parameters of Objective-C lightweight generics such as `NSCache`. This also affects generic wrappers around those types. The compiler cannot restore those distinctions after intentional erasure.

`build()` creates a snapshot without running factories. Duplicates throw unless you pass `replacing: true`. A successful replacement affects future snapshots. A failed replacement leaves the previous registration intact. Exercise your actual production and preview entry points in tests.

## Property injection

The optional `InjectorUI` product supports property injection in ordinary services, actors and UI models. Both forms run synchronously in the caller's isolation domain. Neither requires a UI framework or a hop to `MainActor`. All property injections require `Sendable` values. For a non-Sendable dependency, use `try scope.resolve(key)` and pass it explicitly to an initializer within its isolation domain.

### App-wide services

Register an app-wide service once at startup. Here `Profile` describes the public storefront, so a header can display it before login. The service needs no dependency on Injector.

```swift
import InjectorUI

struct Profile: Sendable {
    nonisolated func name() -> String { "North Books" }
}

final class StoreHeader {
    @Injected private var profile: Profile

    var title: String { profile.name() }

    func checkedTitle() throws -> String {
        try $profile.get().name()
    }
}

InjectorRegistry.inject(Profile())
let header = StoreHeader()
precondition(header.title == "North Books")
let checkedTitle = try header.checkedTitle()
precondition(checkedTitle == header.title)
InjectorRegistry.reset()
```

**Direct access to a missing required dependency or a failed factory traps.** Use `try $profile.get()` to handle an error. For a genuinely optional dependency, `@Injected var profile: Profile?` returns nil on failure and retries on the next read. A factory that explicitly returns nil has succeeded.

When the property declares a protocol, specify its type during registration. Swift can infer a concrete type even from a variable declared as an existential.

```swift
let publicCatalog: any Catalog = LocalCatalog()
InjectorRegistry.inject(publicCatalog, as: (any Catalog).self)
struct CatalogHeader {
    @Injected var catalog: any Catalog
}
precondition(CatalogHeader().catalog.title() == "Reading list")
InjectorRegistry.reset()
```

Keyless `@Injected` requires a `Sendable` value. It caches the first successful result per property. Concurrent reads of one property share a single attempt, including its error. A later read can retry a failure. Copies of a value containing the wrapper share that property's cache. Each loaded copy of `InjectorUI` has one synchronized registry. Replacement or `reset()` affects future lookups. Previously read properties keep their cached values. Register services before the first read and keep account data in a separate scope.

### The 1.3 registration style

For factories, protocol implementations and explicit lifetimes, configure a `DependencyInjector` and register it once.

```swift
let dependencies = DependencyInjector()
dependencies.inject(for: .singleton) { _ in LocalCatalog() as any Catalog }
dependencies.inject(for: .factory) { source in
    Library(catalog: source.extract())
}
InjectorRegistry.register(dependencies)

final class Reader {
    @Injected private var library: Library

    var title: String { library.catalog.title() }
}

precondition(Reader().title == "Reading list")
InjectorRegistry.reset()
```

An eager `.singleton` must be non-nil. A `.factory` runs on each direct extraction or the first successful read of each property. Registering `.both` supplies both forms. The default lookup prefers the singleton. Select a factory explicitly with `@Injected(.factory)`. Use `extractThrows()` for fallible dependencies inside a factory. For independent tests, `Injected(using: dependencies)` binds to a local injector weakly. Keep that injector alive until the first successful read.

Factories are `@Sendable` and run outside registry locks. Different properties or direct extractions can invoke a factory concurrently. An in-flight lookup can finish with the registration it observed before a replacement. Keep factories short. Synchronous readers wait for a pending construction. Injector detects cycles between its own waiting properties. External locks, dispatch calls and arbitrary waits are outside that check. Use an `AsyncProvider` for slow or asynchronous work.

The registry uses the declared result type at runtime. Specify protocol types explicitly and require `Sendable` in their declaration. Swift can erase marker protocols and Objective-C generic arguments. Use keys for distinctions between erased types. See [integration boundaries](SECURITY.md#integration-boundaries).

### Services supplied by a graph

Use a key for per-account data, multiple implementations of the same type or a service that needs graph overrides. The catalog configured above is one example.

```swift
@MainActor
final class LibraryViewModel {
    @Injected(Keys.catalog) private var catalog: any Catalog

    func title() -> String {
        catalog.title()
    }
}

let model = try app.inject { LibraryViewModel() }
let title = model.title()
precondition(title == "Reading list")
```

The explicit property type selects direct access. Each keyed property resolves once during construction. A missing key never falls back to the registry. A graph factory binds properties using its own resolver, including the restricted resolver supplied to singleton factories. A failed binding makes assembly throw before returning or caching the owner.

**Read a direct property only after successful assembly.** Construct the owner inside `try scope.inject { ... }` or a registered graph factory. An initializer that needs the value immediately can use `try $catalog.get()` in a throwing initializer. The projection reports `InjectionError.missingContext` outside assembly. Direct access to an unbound value traps because Swift's property wrapper getter cannot throw. To keep the throwing accessor, omit the type annotation and use `try catalog()`.

Keep `inject` limited to synchronous construction in the resolver's isolation domain. A closed scope rejects the call before the closure runs. The innermost call selects the scope for properties initialized during the closure. Nested calls restore the previous scope even on error. The scope does not propagate to other threads, other tasks (including `Task.immediate` and `Task.immediateDetached`) or app registry factories. Create the model before passing it to a deferred UI builder. For logout-sensitive work, inject a service backed by a scoped session provider.

### SwiftUI and Observation

Let the session owner construct and retain the model with `let model = try scope.inject { try AccountModel() }`. Pass the ready model to the screen. A `@StateObject` initializer can evaluate its autoclosure later, after the synchronous context has expired. For an existing `ObservableObject`, pass the assembled instance to a screen using `@ObservedObject`.

For an `@Observable` model, use `@ObservationIgnored` on each injected property to avoid duplicate synthesized storage. Observe changing service state separately. Initialize the other stored properties before reading `try $account.get()` in a throwing initializer.

The [SwiftUI example and tests](Tests/InjectorTests/SwiftUIIntegrationTests.swift) assemble the model, pass it to a screen, clear it at logout and compare `ScopeID` before applying delayed responses. Signing back in to the same account creates a new model.

### Combining both forms in a background service

The public storefront is shared. Each signed-in account supplies its own identifier. Construct each service in its scope, then pass the service to a task. Each property carries the resolved value. The resolver stays with the session owner.

The service below owns its state in an actor. The Swift 6.2 example uses `nonisolated` on the account and its keys so they are also available in targets with default MainActor isolation. Omit those modifiers in a target with nonisolated defaults.

```swift
nonisolated struct Account: Sendable { let id: String }

nonisolated enum AccountKeys {
    static let account = DependencyKey<Account>()
}

actor ReceiptService {
    @Injected private var store: Profile
    @Injected(AccountKeys.account) private var account: Account

    func heading() -> String {
        store.name() + " · " + account.id
    }
}

InjectorRegistry.inject(Profile())
let accounts = ContainerBuilder()
try accounts.registerScopeInput(AccountKeys.account)
let accountRoot = accounts.build()
let alice = try accountRoot.makeScope(with: AccountKeys.account, value: Account(id: "Alice"))
let bob = try accountRoot.makeScope(with: AccountKeys.account, value: Account(id: "Bob"))
let first = try alice.inject { ReceiptService() }
let second = try bob.inject { ReceiptService() }
let task = Task.detached { await first.heading() }
let firstTitle = await task.value
let secondTitle = await second.heading()
precondition(firstTitle == "North Books · Alice" && secondTitle == "North Books · Bob")
await alice.close()
await bob.close()
await accountRoot.close()
InjectorRegistry.reset()
```

The [client](Examples/Sources/Client/main.swift) runs three services on detached tasks. Two share one account's request. The second account makes its own request and stays active when the first signs out. The underlying [feature](Examples/Sources/ProfileFeature/Profile.swift) uses constructor injection and can be tested without either package product.

A retained service keeps the account it received. Closing a scope cannot erase a previously supplied identifier. Create a new service for every login and use the [session checks](#start-and-close-a-session) before publishing delayed results.

## Ownership and isolation

| Registration         | Creation and reuse                                    | On scope closure                                      |
| -------------------- | ----------------------------------------------------- | ----------------------------------------------------- |
| `instance:`          | Supplied by the caller and shared across snapshots    | Caller retains responsibility                         |
| `.singleton`         | First successful result per graph                     | Shared with independent live scopes                   |
| `.scoped`            | First successful result per scope, including the root | A result conforming to `ScopeResource` is invalidated |
| `.factory` (default) | Every request                                         | Recipient owns the result                             |
| `registerScopeInput` | Explicitly bound at scope creation                    | Reference released, caller owns the input             |

Keep the builder, graph and related resolvers in one isolation domain, for example `MainActor`. Only resolved `Sendable` values, actors and providers should cross tasks. Do not keep a resolver inside its own cached service. A singleton receives a restricted, non-owning view. Scoped reads and scope creation fail from this view, even through a nested factory or later callback. Calls to `close()` on the borrowed view do nothing. A separate resolver or mutable object captured by application code is outside this boundary.

## Start and close a session

Bind a single immutable input before the first lookup. Group related inputs in a value type. Reusing a mutable reference in two sessions will not copy it. A plain `try app.makeScope()` starts independently without an input. A declared but unbound input throws `missingScopeInput`.

```swift
enum SessionKeys {
    static let input = DependencyKey<Account>()
    static let title = DependencyKey<AsyncProvider<String>.Session>()
}

let sessions = ContainerBuilder()
try sessions.registerScopeInput(SessionKeys.input)
try sessions.register(SessionKeys.title, lifetime: .scoped) { resolver in
    let account = try resolver.resolve(SessionKeys.input)
    return AsyncProvider.session(context: account, priority: .userInitiated) { input in
        "Profile " + input.id
    }
}

let root = sessions.build()
let a = try root.makeScope(with: SessionKeys.input, value: Account(id: "A"))
let b = try root.makeScope(with: SessionKeys.input, value: Account(id: "B"))
let loadA = try a.resolve(SessionKeys.title).provider
let titleB = try await b.resolve(SessionKeys.title).provider()
precondition(titleB == "Profile B")
await a.close()
do {
    _ = try await loadA()
    preconditionFailure("Closed session returned a profile")
} catch is CancellationError {}
await b.close()
await root.close()
```

The session owner must explicitly call `await scope.close()` on logout. Closing rejects new lookups and scope creation immediately. If a callback starts logout during a synchronous factory or assembly, the interrupted `resolve`, `resolveIfPresent` or `inject` throws `scopeClosed`. The closed cache cannot accept a late result. Every call to `close()` waits for the same cleanup, including scoped resources returned by factories still on the stack. Other scopes and graph singletons remain independent.

Return a fresh `AsyncProvider<Value>.Session` directly from each scoped resource factory. Give clients only its `provider`. A custom resource can conform to `ScopeResource`. Its `invalidate()` should be idempotent and independent of other cleanup. Closure does not traverse fields of arbitrary objects or invalidate inputs, transients, singleton services or caller-owned instances. If a provider is wrapped in another value, register the owner separately or forward invalidation from the wrapper.

Give every resource a single owner. To expose the same service through a protocol, use a forwarding factory for the additional key. A scope invalidates the same class or actor instance once even if multiple scoped keys refer to it. Value resources are invalidated per scoped registration, so copies that share storage can receive concurrent calls. Never wait for the parent scope inside `invalidate()`.

```swift
protocol DocumentStore: Sendable {}
actor LocalStore: DocumentStore, ScopeResource {
    private var closed = false
    func invalidate() async { closed = true }
}
let stores = ContainerBuilder()
let localStore = DependencyKey<LocalStore>()
let storeAPI = DependencyKey<any DocumentStore>()
try stores.register(localStore, lifetime: .scoped) { _ in LocalStore() }
try stores.register(storeAPI, lifetime: .factory) { try $0.resolve(localStore) }
```

A response can already be queued when logout begins. Clear the active session before the first suspension. After each await, compare the captured `ScopeID` with the active scope's `id` using `===` and check `isClosed` immediately before publishing. Perform the check and update in the same isolation domain without suspending. This also protects a new login by the same account. The [runnable client](Examples/Sources/Client/main.swift) exercises two accounts, delayed delivery, repeated login and a preview. Its [feature module](Examples/Sources/ProfileFeature/Profile.swift) has no package imports.

## Asynchronous operations

- `AsyncProvider { ... }` runs every call in the caller's task.
- `AsyncProvider.shared(priority:)` shares an attempt and caches the first success. Failures can be retried. Cancelling one wait leaves the operation running for other clients, even if no waiters remain.
- `AsyncProvider.session(context:priority:)` creates an independently invalidatable owner. Outside a managed scope call `await owner.invalidate()` directly. Dropping a handle alone cannot revoke retained providers.

Shared and session attempts run without the initiating caller's task-local context. Pass immutable inputs explicitly. The default priority is the first caller's. Set a priority for work that may be started by a background prefetch and later used by the UI. Later callers do not promote it.

The library tracks active provider waits, including independently started attempts. A `Task { ... }` created in a shared or session factory inherits its attempt. Its waits count as dependencies even if the factory never awaits the task. This conservative rule detects cycles through awaited children. It can also report `circularDependency` when A starts a background request for B and B needs A. Cancelling a wait removes its dependency.

For **independent prefetch** let the session owner keep a detached task handle. Pass the provider explicitly. Never await this work from the originating factory or use it to complete that factory. Detached work and external synchronization are outside cycle tracking. Give each login a fresh owner, call `await prefetch.stop()` on logout and close its scope to invalidate the underlying shared operation.

```swift
actor Prefetch<Value: Sendable> {
    private var pending: Task<Value, Error>?
    private var stopped = false

    func start(_ provider: AsyncProvider<Value>) {
        guard !stopped else { return }
        pending?.cancel()
        pending = Task.detached(priority: .utility) { try await provider() }
    }

    func stop() {
        stopped = true
        pending?.cancel()
        pending = nil
    }
}
```

Invalidation rejects pending and future calls, clears cached state and requests cancellation. A non-cooperative operation may keep running. Its late result is discarded. Cancellation and release of cached values take place outside the coordination actor. A blocking SDK cancellation handler can delay its first invalidation call. Keep handlers short.

## Failures and diagnostics

`resolveIfPresent` returns nil only when the requested key is absent. A declared nil instance or input fails immediately. A factory returning a declared nil fails at lookup. An Optional deliberately boxed in `Any` or a protocol stays a payload. Prefer a domain-specific result for meaningful absence.

Synchronous lookups share one limit of `Resolver.maximumFactoryDepth` (32) simultaneous factory calls on a thread across graphs and registries. The next lookup fails with `depthLimitExceeded`. A graph factory wraps an `InjectionError` as `factoryFailed` and preserves the cause in `underlyingError`. This limit covers lookup calls. It cannot bound recursion in application code, including eager registration. Independent previously created scopes can refer to each other's scoped values. Reentry through a newly created scope is rejected.

Catch `ResolutionError` and branch on `kind`. The default description and `path` contain local service, scope and attempt numbers. For example, `missingRegistration: service#1@scope#1 → service#2@scope#1`. Treat `steps`, `file`, `line` and `underlyingError` as private context. Use approved fields such as `kind.rawValue` in telemetry. Injector sends no telemetry.

## Run the examples

```sh
swift run --package-path Examples Client
swift run --package-path Examples -c release Benchmarks
```

See [development checks](CONTRIBUTING.md), [release and adoption checks](RELEASE.md), [changelog](CHANGELOG.md), [security reporting](SECURITY.md) and [MIT license](LICENSE).
