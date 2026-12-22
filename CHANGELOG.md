# Changelog

This page describes changes for package consumers.

## 1.3.0 (unreleased)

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
