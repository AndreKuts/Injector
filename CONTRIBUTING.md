# Contributing to Injector

Keep the library small, preserve source compatibility and reproduce behavior changes with public API tests. Read the [usage guide](README.md) and [migration guide](MIGRATION.md) before changing a contract.

## Change workflow

1. Inspect the working tree before editing and preserve existing changes. Keep the public API, both package manifests and deployment targets compatible.
2. Obtain maintainer approval before introducing breaking changes or new required dependencies, committing changes or publishing a release.
3. For a defect, write a failing test first and make the smallest change that fixes it.
4. Run the [automated checks](#automated-checks) and complete the [manual review](#manual-review). Report any checks you could not run.

## Terminology

| Term         | Meaning                                                                     |
| ------------ | --------------------------------------------------------------------------- |
| Key          | The declared base type and an optional name.                                |
| Registration | The factory or instance associated with a key.                              |
| Builder      | A mutable set of registrations used to build graphs.                        |
| Graph        | A snapshot of registrations with its own singleton cache.                   |
| Resolver     | A synchronous view of a graph in one scope.                                 |
| Scope        | A cache for scoped values, typically owned by a session.                    |
| Lifetime     | The reuse policy for successful factory results.                            |
| Lookup       | A request for a service by key. Resolution includes its dependencies.       |
| Provider     | A typed asynchronous operation. A shared provider caches its first success. |

Use **mutable container** for `DependencyInjector` or `AsyncDependencyInjector`. The global registry holds container bindings. A registration lives inside a builder or a container.

## Code and comments

- Use English for code, prose and comments. Preserve licenses, directives, localizations and intentional fixture text.
- Use the checked-in [.swift-format](.swift-format) and [.editorconfig](.editorconfig). Use four spaces, 110 columns, one blank line between sections, ordered imports, UpperCamelCase types and lowerCamelCase members.
- Put license notices and imports first. Group nested types, static members, stored and computed properties, initializers, public operations, then helpers. Preserve initialization order and public behavior. Prefer `let`, inferred types and implicit `self` where unambiguous.
- Start public `///` comments with the observable result. Describe errors, ownership, cancellation and isolation where relevant. Use backticks for identifiers and double backticks for DocC symbol links.
- Explain constraints in complete sentences. Reserve `// MARK: - Public Methods` and similar title case sections for long files. Remove obsolete comments.
- Keep one title per Markdown page, sentence case headings, aligned tables, labeled code fences and relative links. Use title case for DocC topic groups. Swift blocks on each page must compile together in order.

## Tests and examples

Use Swift Testing. Name suites after the contract and tests after the expected outcome. Verify values, identity, errors and resource release through public behavior. Prefer controlled events to delays. A timeout may bound a failing test.

Use independent graphs for concurrent scenarios. Keep global registry overrides in the serialized property wrapper suite and restore both bindings when changed. Use an isolated process for intentional traps. Keep examples runnable with public imports and synthetic data. Never print client payloads, registration names or arbitrary errors in default diagnostics.

## Automated checks

Use the Xcode toolchain selected for the project. Run these commands at the repository root on macOS.

```sh
xcrun swift-format format -i -r Sources Tests Examples/Sources Package*.swift Examples/Package.swift
xcrun swift-format lint --strict -r Sources Tests Examples/Sources Package*.swift Examples/Package.swift
git diff --check
swift test --enable-code-coverage
python3 Scripts/check-package.py
swift test -c release
swift test --sanitize=thread --skip LegacyPreconditionTests
swift run --package-path Examples Client
swift run --package-path Examples -c release Benchmarks
swift package diagnose-api-breaking-changes 1.2.0
```

The [package check](Scripts/check-package.py) compares the two manifests, checks local documentation links and type-checks the Swift snippets against the Debug module. The [workflow](.github/workflows/ci.yml) runs Swift 6.2 tests on Linux and macOS. On Swift 5.9, CI builds the library and runs the same public client in Release using a temporary example manifest. SwiftPM selects the library manifest without modification.

Both macOS builds run the exit tests. Exclude that suite only from Thread Sanitizer because the Swift Testing subprocess can load the sanitizer runtime too late. Verify the remaining tests have no race reports.

## Manual review

1. Inspect the complete working tree including new files. Verify lifetime, reentrancy, isolation, cancellation and error paths. A displaced value must be released outside locks and dictionary mutations.
2. Check public signatures against the starting tree and the last release. Keep both manifests aligned. Changes to client requirements, dependencies or behavior beyond a defect require approval.
3. Read every affected comment, example and diagnostic. Verify links and anchors. Confirm that the migration guide and changelog describe user-visible changes.
4. Compare before and after on the same machine and toolchain with separate scratch directories. Measure clean, repeated and incremental builds. Run the same Release benchmark at least three times on each version.
5. Each benchmark reports 41 measured batches after three warm-ups. Median, nearest-rank p95 and range are in nanoseconds per operation averaged over each batch. The four-reader result measures aggregate throughput. Verify checksums and report regressions as well as gains.
6. Before publication, verify CI on the intended revision and test an external client. Confirm the tag, installation instructions and release date with the maintainer.
