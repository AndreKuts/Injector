# Changelog

This page describes changes for package consumers.

## 2.0.0-rc.1

The first 2.0 release candidate combines typed account scopes with opt-in property injection. See the [client](Examples/Sources/Client/main.swift) for two simultaneous sessions and [migration](MIGRATION.md) before upgrading from 1.x.

### Breaking changes

- Use one `DependencyKey<Value>` constant for graph registration, input binding and resolution. Move the synchronous registry into the optional `InjectorUI` product and require Sendable services and factories. Remove the old injector protocol, asynchronous registry and public lock box. See [migration](MIGRATION.md).
- Reject declared nil instances and inputs before changing the graph. Optional keys preserve their exact declared type.
- Singleton factories receive a non-owning graph view and cannot create a session. A successful singleton releases its graph's factory.
- Scope creation throws on closed or restricted views. The maximum active depth is 32 synchronous lookup factories per thread across graphs and registries.
- All property wrappers require `Sendable` values. Keep non-Sendable dependencies in the graph and pass them explicitly within their isolation domain.
- Shared operations run without client task-local values. Pass inputs explicitly. A plain provider still runs in the calling task.
- Redact service names, labels, type metadata, source and original errors from the standard description and path. Use structured steps for private diagnostics.

### Added

- Use `@Injector(Keys.account) var account: Account` and read `account.id` after successful assembly. Inferred properties retain their throwing accessor. Graph factories now validate nested keyed properties before caching their owners.
- Combine app-wide and scoped properties in background services. Concurrent first reads of one registry property share one attempt. Keyed properties bind synchronously inside the resolver's isolation domain and can travel with Sendable services.
- Register a plain app-wide instance with `InjectorRegistry.inject(instance)` or configure `DependencyInjector` with the 1.3 lifetime choices. Keyless `@Injector` and `@Injected` cache the first successful read. Use `@Injector(key)` inside `try scope.inject { ... }` to bind a service from the graph and propagate resolution errors during construction.
- Bind immutable session inputs by typed identity. Close a scope explicitly to prevent new lookups, release cached values and invalidate scoped resources. Compare `ScopeID` before applying delayed results.
- Track active provider waits, including separately started attempts. Remove individual dependencies on cancellation. Run cancellation handlers outside the coordinator. Allow explicit work priority and retries.
- Add a feature target independent of Injector, two-account examples, negative Swift compiler checks, bounded depth tests, simulated logout and a versioned multi-package upgrade and rollback.
- Run the suite on iOS Simulator in CI, retain verification logs and compare API changes against the preceding stable 2.x version.

### Fixed since the preview

- Reject construction in a closed scope or expired borrowed view before invoking client code. Keep scope teardown on the caller's executor on pre-6.0 compilers.
- Prevent tasks that start immediately on the same thread from reading a parent task's keyed dependencies.
- Preserve protocol registrations with `InjectorRegistry.inject(api, as: (any API).self)` when Swift infers a concrete type from the argument.
- Verify the candidate revision, require complete iOS test results and build a separate version-pinned client using both products.

## 1.3.0

### Added

- Build isolated dependency graphs with `ContainerBuilder` and resolve them through a read-only `Resolver`.
- Register named services, existing instances, lazy singletons, scoped services and factories. Replace registrations explicitly for previews and tests.
- Diagnose missing registrations, duplicate keys, cycles, incompatible metatypes, scope violations and factory failures with `ResolutionError`. Paths span nested graphs and distinguish same-named types. Metatype errors include both expected and actual types.
- Use `AsyncProvider` for throwing async operations and shared, retryable initialization. Each caller can cancel its own wait. A successful shared provider releases its factory.
- Bind a property to a local injector with `Injected(using:)`. Class-based injectors are held weakly.
- Add a standalone client, Release benchmarks, regression tests and automated build checks.

### Fixed

- Use a lock with stable identity for mutable registry access. Run builders and release displaced registrations outside the lock.
- Look up the declared base key consistently across the mutable synchronous and actor APIs. Preserve optionals hidden by type erasure.
- Keep registration names, source locations and the underlying error out of the default diagnostic. Structured error fields remain available.
- Distinguish an absent registration from an explicit `nil` factory result. A required `Any` lookup rejects an absent `Any?` value. Optional properties retry after a missing registration.
- Track individual factory registrations during recursion checks so a replacement can resolve immediately.
- Reject incompatible runtime metatypes before changing a graph. A failed cached cast cannot trigger a second singleton construction.
- Allow a displaced instance or factory capture to register a dependency during deinitialization.
- Resolve the same scoped service in distinct existing scopes independently of cache order. Detect cycles returning to an active scope and prevent unbounded recursion through newly created scopes.

### Compatibility

The 1.2.0 mutable APIs, including `AsyncInjector`, remain available. The main manifest uses Swift tools 6.2 and Swift language mode 6. A compatibility manifest supports Swift 5.9–6.1 in Swift language mode 5. Minimum Apple deployment targets remain unchanged. See [Migration](MIGRATION.md) for behavior changes.
