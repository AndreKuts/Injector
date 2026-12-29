# Migrating to Injector 2.x

The core product and module remain `Injector`. The optional `InjectorUI` product supplies synchronous 1.3-style registration alongside keyed property injection. The [current client](Examples/Sources/Client/main.swift) combines them in a background service.

## Adopt the checked registry in 2.1

The 2.0 mutable API remains available. Move one application bootstrap at a time to `try InjectorRegistry.configure { try $0.register(Profile()) }`. Keep `@Injected private var profile: Profile` and `@Injected(Keys.account) private var account: Account` unchanged.

1. Move all app-wide registrations into the same configuration closure. Each successful configuration replaces the whole table. Register eager dependencies in order and use `register(for: .factory)` for deferred construction. A failed configuration preserves the old snapshot.
2. Remove duplicate registrations or supply `replacing: true`. `RegistryError.duplicateRegistration` is separate from `InjectionError`, so existing switches over lookup errors still compile. Look up nested services through the factory's `source`.
3. Use a new builder for later changes. Calling the mutable `inject` and `eject` methods on a frozen injector, or using `InjectorRegistry.inject` while a snapshot is active, fails a precondition. Test replacements through `configure` or `register`.
4. Within checked factories keyless properties bind during construction, including explicit local bindings. Missing required values and unbound keys now fail before the owner can escape. Outside checked factories the existing lazy behavior is preserved. Use `try $profile.get()` if the initializer reads a property before assembly completes.
5. Keep session owners inside their graph. Existing objects, deferred fields and tasks created later are outside synchronous validation. See [checked factories](README.md#immutable-registries-and-checked-factories).

## Upgrade from 2.0.0-rc.1

Replace `@Injector` with `@Injected` and `@Injector(key)` with `@Injected(key)`. If you construct the wrapper directly, change `Injector<Service>` to `Injected<Service>` and `Injector(using:)` to `Injected(using:)`. Existing `@Injected` declarations already use the new spelling.

Keep `import Injector`, `import InjectorUI`, registrations and `scope.inject` calls unchanged. Removing the wrapper type named `Injector` lets clients refer to `Injector.DependencyKey` and `Injector.Resolver` with both modules imported.

Rebuild any SDK that exposes the RC.1 wrapper, even if its sources already use the alias. Check for [duplicate module copies](RELEASE.md#multiple-frameworks). The [core API](API/Injector.api) is unchanged from RC.1. The [optional API](API/InjectorUI.api) replaces the wrapper declaration and removes the alias. The nominal type has changed, so reusing existing binaries is unsupported.

Treat `scopeClosed` during construction as a cancelled login or logout. Discard partially built models and await the original scope's cleanup. In RC.1, a factory closing its own scope could still publish a working session provider. Keep logout outside synchronous factories when supporting that candidate. Ensure one owning registration per resource and move independent prefetch to a [session-owned detached task](README.md#asynchronous-operations).

## Keep synchronous property injection

Link and import `InjectorUI`. Keep `@Injected` on existing properties. For a prebuilt app-wide service, call `InjectorRegistry.inject(Profile())` at startup. The type can be a plain struct or class. If moving from the earlier 2.0 preview, remove the service's global conformance and static instance.

For existing registrations, use a concrete `DependencyInjector()`, keep `inject(for:)` and call `InjectorRegistry.register(dependencies)`. The class is final. Replace subclasses with setup functions. The former `any Injector` protocol and asynchronous registry are absent.

**Check copies of value types.** In 1.3.0, copies of a struct made before the first read could each obtain a different `@Injected(.factory)` service. In 2.x the copies share one property cache, even if you copy the struct before either copy reads the service. After the first successful read, replacing the factory leaves both copies bound to the same service. Construct a fresh owner when a preview, test or feature needs an independent lookup.

Registry values must be `Sendable` and factories must be `@Sendable`. Register a protocol explicitly with `InjectorRegistry.inject(api, as: (any API).self)` so Swift cannot select the concrete implementation's registration. An immutable final class can declare checked `Sendable` conformance. For mutable services, isolate state behind an actor or resolve the service explicitly in its isolation domain. See [the combined service example](README.md#combining-both-forms-in-a-background-service).

Check [app-wide service behavior](README.md#app-wide-services) before enabling this path. Direct required reads trap on failure. Use `try $profile.get()` or `extractThrows()` for recovery. For accounts and concurrent services, use the graph below.

## Replace @Injected with an initializer

An earlier screen might have declared `@Injected private var api: any API`. Replace it with a required constructor parameter. In this example the feature stores the service and the application creates one instance per screen. To defer an expensive operation, pass an operation or a provider instead of a resolver.

```swift
import Injector

protocol API: Sendable {
    func fetch() async throws -> String
}

actor LiveAPI: API {
    func fetch() -> String { "Live" }
}

struct Screen {
    let api: any API
}

enum Keys {
    static let api = DependencyKey<any API>()
    static let screen = DependencyKey<Screen>()
}

let builder = ContainerBuilder()
try builder.register(Keys.api) { _ in LiveAPI() }
try builder.register(Keys.screen) { resolver in
    Screen(api: try resolver.resolve(Keys.api))
}
let root = builder.build()
let screen = try root.resolve(Keys.screen)
let result = try await screen.api.fetch()
precondition(result == "Live")
```

Required services now fail with a thrown error at assembly time. The old wrapper cached its first successful lookup, including a factory result. Resolve a factory once while constructing the owner to preserve a value per owner. For a service that can appear later, supply an explicit operation or build a new graph. Use `resolveIfPresent` only when a missing registration is expected.

## Use @Injected with a scope

Link `InjectorUI` as well as `Injector` in the UI target. The key and resolver from the preceding example can also supply a view model without an explicit initializer.

```swift
import InjectorUI

@MainActor
final class ScreenModel {
    @Injected(Keys.api) private var api: any API

    func fetch() async throws -> String {
        try await api.fetch()
    }
}

let model = try root.inject { ScreenModel() }
let response = try await model.fetch()
precondition(response == "Live")
```

Use the signed-in scope in place of `root` for account-specific dependencies. Construct the model inside `inject` or a registered graph factory, even for a preview. Assembly validates bindings made in its synchronous context. A registry factory runs outside that context. Create owners of keyed properties directly in the graph and keep account-specific owners out of singletons, including their lazy fields. Directly reading a failed or unbound service traps.

Use the matching check in a throwing initializer before starting work.

| Declaration | Check the service in the initializer | Read after assembly |
| --- | --- | --- |
| `@Injected(Keys.api) var api: any API` | `try $api.get()` | `api` |
| `@Injected(Keys.api) var api` | `try api()` | `try api()` |

With the inferred type, `try $api.get()` returns an `InjectedValue` accessor. It can succeed outside assembly even when calling the accessor throws `missingContext`. Both forms require a `Sendable` service. If an earlier preview injected a non-Sendable value, pass `try scope.resolve(key)` to the owner's initializer within its isolation domain. Construct the owner before starting a task, including tasks that start immediately. See the [property injection guide](README.md#property-injection).

## Migrating to the typed graph

| Previous symbol or operation                        | Current approach                                                      |
| --------------------------------------------------- | --------------------------------------------------------------------- |
| `Injector`, `DependencyInjector` and subclasses     | Configure a `ContainerBuilder` using functions in the assembly module |
| `InjectorRegistry`, `@Injected`, `Injected(using:)` | Use an initializer or `@Injected(key)` inside `scope.inject` |
| `inject(for: .singleton)`                           | Register an eager `instance:` or a lazy `lifetime: .singleton`        |
| `inject(for: .factory)`                             | `try builder.register(key) { resolver in ... }`                       |
| `InjectingType.both`                                | Two independent constants for the shared and fresh services           |
| `register(T.self, name: ...)` and `resolve(T.self)` | Pass the same `DependencyKey<T>` constant to both calls               |
| `extract` and `extractThrows`                       | `try resolver.resolve(key)`                                           |
| `extractOptional`                                   | `try resolver.resolveIfPresent(key)`. Nested failures propagate       |
| `InjectorError`                                     | Handle `ResolutionError.kind` at the feature boundary                 |
| `eject`                                             | Close a session or rebuild the graph with the desired registrations   |
| `AsyncInjector` and `AsyncDependencyInjector`       | Resolve a typed actor, operation or `AsyncProvider` in the assembly   |
| `LockedValueBox`                                    | Keep mutable state with its actor or other isolated owner             |

## Migrate a 1.3 graph or an earlier 2.0 preview

- Replace type and name pairs with identity keys. Two identical labels create distinct keys. Preserve the exact static type of a key. A label is private diagnostic context. For inter-task services, make `Sendable` part of the service contract and use the same constant end to end. Never cast erased keys back to another specialization.
- Optional depths no longer select the same registration. A declared nil input, instance or factory result throws `invalidValue`. Model valid empty domain values explicitly. An Optional boxed in a protocol or `Any` remains a payload.
- Singleton factories receive a restricted non-owning resolver. It cannot access scoped data, create a scope or close the graph. A successful singleton releases its graph's factory. Other snapshots and the builder may keep their own copies alive.
- Plain `makeScope()` now throws on a closed or restricted resolver. Replace `makeScope(with: value, as: T.self)` with `try root.makeScope(with: key, value: value)` after `try builder.registerScopeInput(key)`. A scope without input does not inherit account data.
- Use `.scoped` factories for fresh `AsyncProvider.Session` owners. Clear the active session before `await scope.close()`. Compare the captured `ScopeID` with the current scope before writing delayed responses. See [session ownership](README.md#start-and-close-a-session).
- Shared providers start with no client task-local values. Specify `priority:` when the first caller may be a background prefetch. Cycles of active shared waits throw `circularDependency`. An external operation still needs its own deadline.
- Handle `scopeClosed`, `missingScopeInput` and `depthLimitExceeded`. The metatype validation case and reflected type strings have been removed. `path` is redacted. Read `steps` explicitly for private labels. The synchronous limit is 32 active lookup factories across graphs and registries on one thread.
- From 1.2, remember that `eject` through a `Base.Type` variable containing `Sub.self` removed the declared key in 1.2 and the runtime key in 1.3. Use explicit concrete metatypes during any intermediate 1.x rollout.

## Coordinate the package upgrade

1. Inventory imports, Xcode targets, package manifests, version ranges, mirrors and local overrides, including indirect dependencies. Save a buildable 1.x revision with the application's resolved file.
2. Identify the properties that remain app-wide and migrate them to `InjectorUI`. Move session-specific registrations to typed keys. Test all entry points with synthetic data.
3. Update the dependency constraints of the lowest-level packages first. A module requiring `from: "1.3.0"` excludes 2.x even when its Swift code compiles on both versions. A local path can mask this conflict. Allow multiple major versions only when both paths are tested.
4. Test the tagged release in a clean checkout without local overrides. Verify the selected version and commit in the application’s `Package.resolved`. A path-only dependency does not produce a version pin. Test preview overrides, both account orders, cancellation, logout, delayed writes and repeated sign-in.
5. For rollback restore the old assembly, every affected package constraint and the prior resolved file together. Rebuild with `--force-resolved-versions`, verify the pinned revision and repeat the session tests.

The [major-version check](Scripts/check-migration.sh) rejects conflicting requirements, runs a 1.3.0 client, migrates its constraints and code to the current 2.x sources, then restores the saved 1.3.0 files. It checks [property copies](Scripts/Fixtures/RegistryCopy.swift) at each stage.

For an update within 2.x, run `bash Scripts/check-upgrade.sh` from a clean checkout containing the 2.0.0 tag. The [upgrade check](Scripts/check-upgrade.sh) runs the original 2.0.0 client against that release, the current commit and the restored release in a fresh build directory. It checks both products, simultaneous sessions, logout and re-entry. The candidate receives a synthetic 2.1.0 tag only inside a disposable local Git repository.

See [release checks](RELEASE.md) before approving a deployment.
