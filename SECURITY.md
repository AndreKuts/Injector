# Reporting security concerns

For a suspected disclosure of account data, isolation failure or other sensitive issue, use the repository's [private advisory form](https://github.com/AndreKuts/Injector/security/advisories/new) if enabled. If the form is unavailable, ask the [maintainer](https://github.com/AndreKuts) for a private channel. A public issue requesting contact should contain no sensitive details.

Include the package tag or commit, Swift version, platform, affected API and a minimal example using synthetic values. Describe expected behavior and observed impact. Remove real service names, account identifiers, access tokens and underlying errors from diagnostics.

## Versions and updates

The 2.x development line uses the graph API. The [1.3.0 tag](https://github.com/AndreKuts/Injector/tree/1.3.0) remains available for migration. State the exact revision in reports about either line. Check the [changelog](CHANGELOG.md) and [advisories](https://github.com/AndreKuts/Injector/security/advisories) for published fixes. No response time or 1.x backport commitment is specified.

## Integration boundaries

The optional registry in `InjectorUI` is synchronized process-wide state. It requires `Sendable` registrations and `@Sendable` factories. Runtime lookup cannot enforce distinctions erased by Swift, including marker compositions and Objective-C generic parameters. Keep identity-sensitive services, credentials and account data on typed graph keys. A required keyless read can terminate the process. Use the throwing projection or `extractThrows` for fallible lookups. A registry reset cannot revoke values already cached by consumers.

Keep each graph in one isolation domain. Preserve the static type of every key. Casting a key through `Any` can discard Swift marker constraints and Objective-C generic arguments. Never use dynamic casts as evidence of `Sendable` conformance.

All property wrappers require `Sendable` dependencies. Keep non-Sendable services local to one isolation domain using explicit graph resolution. The synchronous property context is limited to the current thread and task. Keep unrelated callbacks out of the assembly closure.

Read explicitly typed keyed properties after the enclosing assembly succeeds. Use the throwing projection inside initializers. A direct read of an unresolved property traps. Avoid publishing partially initialized objects. Treat already bound account values as retained data and discard their owners at logout.

Supply immutable inputs explicitly and call `await scope.close()` before dropping a session. Invalidate unmanaged providers separately. Verify the active scope identity before applying a delayed response to the UI or storage. Never use credentials as key labels. The standard diagnostic omits labels, reflected type names, source locations and nested errors. Treat structured steps and underlying errors as private. See [release checks](RELEASE.md) for the verification process.
