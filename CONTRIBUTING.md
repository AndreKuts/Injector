# Contributing to Injector

Keep the library small, preserve source compatibility and reproduce behavior changes with public API tests. Read the [usage guide](README.md) and [migration guide](MIGRATION.md) before changing a contract.

## Change workflow

1. Inspect the working tree before editing and preserve existing changes. Preserve source compatibility within a major version and keep both manifests aligned.
2. Obtain maintainer approval before introducing breaking changes or new required dependencies, committing changes or publishing a release.
3. For a defect, write a failing test first and make the smallest change that fixes it.
4. Run the [automated checks](#automated-checks) and complete the [manual review](#manual-review). Report any checks you could not run.

## Terminology

| Term         | Meaning                                                                     |
| ------------ | --------------------------------------------------------------------------- |
| Key          | A typed identity shared between registration and lookup.                    |
| Registration | The factory, instance or scope input associated with a key.                 |
| Builder      | A mutable set of registrations used to build graphs.                        |
| Graph        | A snapshot of registrations with its own singleton cache.                   |
| Resolver     | A synchronous view of a graph in one scope.                                 |
| Scope        | A cache for scoped values, typically owned by a session.                    |
| Lifetime     | The reuse policy for successful factory results.                            |
| Lookup       | A request for a service by key. Resolution includes its dependencies.       |
| Provider     | A typed asynchronous operation. A shared provider caches its first success. |

A builder installs registrations and snapshots them into independent graphs. Keep registration code at the application boundary. Pass a single immutable input to each session.

## Code and comments

- Use English for code, prose and comments. Preserve licenses, directives, localizations and intentional fixture text.
- Use the checked-in [.swift-format](.swift-format) and [.editorconfig](.editorconfig). Use four spaces, 110 columns, one blank line between sections, ordered imports, UpperCamelCase types and lowerCamelCase members.
- Put license notices and imports first. Group nested types, static members, stored and computed properties, initializers, public operations, then helpers. Preserve initialization order and public behavior. Prefer `let`, inferred types and implicit `self` where unambiguous.
- Start public `///` comments with the observable result. Describe errors, ownership, cancellation and isolation where relevant. Use backticks for identifiers and double backticks for DocC symbol links.
- Explain constraints in complete sentences. Reserve `// MARK: - Public Methods` and similar title case sections for long files. Remove obsolete comments.
- Keep one title per Markdown page, sentence case headings, aligned tables, labeled code fences and relative links. Use title case for DocC topic groups. Swift blocks on each page must compile together in order.

## Tests and examples

Use Swift Testing. Name suites after the contract and tests after the expected outcome. Verify values, identity, errors and resource release through public behavior. Prefer controlled events to delays. A timeout may bound a failing test.

Use independent graphs for concurrent scenarios. Test both account access orders, missing inputs, session invalidation, cancellation and resource release. Include a failing or negative compile case for changes to actor boundaries. Keep examples runnable with public imports and synthetic data. Never print client payloads, registration names or arbitrary errors in default diagnostics.

## Automated checks

Use the Xcode toolchain selected for the project. Run these commands at the repository root on macOS.

```sh
xcrun swift-format format -i -r Sources Tests Examples/Sources Scripts/Fixtures Package*.swift Examples/Package.swift
xcrun swift-format lint --strict -r Sources Tests Examples/Sources Scripts/Fixtures Package*.swift Examples/Package.swift
git diff --check
xcrun swift test -Xswiftc -warnings-as-errors --enable-code-coverage
python3 Scripts/check-package.py
xcrun swift test -c release -Xswiftc -warnings-as-errors
xcrun swift test --sanitize=thread -Xswiftc -warnings-as-errors
python3 -B Scripts/test_release.py
python3 Scripts/check_release.py
bash Scripts/check-sdk.sh
bash Scripts/check-migration.sh
bash Scripts/check-upgrade.sh
xcrun swift run --package-path Examples Client
xcrun swift run --package-path Examples -c release Benchmarks
```

The [package check](Scripts/check-package.py) compares manifests, checks local links, compiles the Swift examples to object files and checks both accepted and rejected client isolation cases. If the Debug module was built with a custom scratch directory, add `--scratch-path PATH` to the Python command. Run the suite with Thread Sanitizer. The macOS precondition tests run in unsanitized Debug and Release. The exit-test helper loads the sanitizer too late to run those subprocesses. The release scripts expect a full Git clone with the 1.3.0 tag. The migration check creates disposable local Git repositories and never publishes a tag.

The [workflow](.github/workflows/ci.yml) runs Swift 6.2 tests on Linux, macOS and an iOS 26 or newer simulator to exercise `Task.immediate`. The macOS job requires at least 95% line coverage of the library. Swift 5.9, 6.0 and 6.1 each build a Release client against a temporary, locally tagged copy of the candidate revision. The [versioned client check](Scripts/check-client.sh) adapts the example manifest and adds an executor check. SwiftPM selects the library manifest. Run the [candidate checks](RELEASE.md#verify-the-candidate-locally) from a clean commit. When updating pinned images or checkout actions, verify the published digest or commit and run the full matrix.

The 2.x upgrade check requires a clean commit and the 2.0.0 tag. CI compares the iOS simulator destination, runtime, test configuration, test identifiers and parameter cases across regular and Thread Sanitizer runs. Keep identifiers deterministic across builds.

The [SDK check](Scripts/check-sdk.sh) imports public Swift interfaces into two independent SDKs and their client. To use a second toolchain, supply `SWIFTC` and its matching `SDKROOT`. Public signature changes fail the comparison with `API/`. For an intentional change, run `bash Scripts/check-sdk.sh --update-api`, inspect both snapshot diffs and update migration notes. Commit the reviewed snapshots with the source change.

Apple CI runs the full macOS Debug and Release suites, then runs the same iOS Simulator suite twice with Thread Sanitizer off and on. It verifies the sanitizer runtime is linked, rejects runtime warnings and compares both test and parameterized run counts. Also run the macOS Thread Sanitizer command above on Apple Silicon before tagging.

The Release benchmarks also exercise 1, 4, 16 and 32 tasks using separate warmed providers with a fixed total operation count. Compare elapsed time per batch divided by that count. These measurements describe aggregate throughput. Use application traces to assess individual request latency.

## Manual review

1. Inspect the complete working tree including new files. Verify lifetime, reentrancy, isolation, cancellation and error paths. Release replaced registrations and completed factory captures outside dictionary mutations.
2. Check public signatures against the starting tree and the last release in the same major line. Run [the baseline check](Scripts/check_release.py) with full Git history. See [release checks](RELEASE.md). Keep both manifests aligned. Changes to client requirements, dependencies or behavior beyond a defect require approval.
3. Read every affected comment, example and diagnostic. Verify links and anchors. Confirm that the migration guide and changelog describe user-visible changes.
4. Compare before and after on the same machine and toolchain with separate scratch directories. Measure clean, repeated and incremental builds. Run the same Release benchmark at least three times on each version.
5. Each benchmark reports 41 measured batches after three warm-ups. Median, nearest-rank p95 and range are in nanoseconds per operation averaged over each batch. Verify checksums and report regressions as well as gains.
6. Before publication, verify CI on the intended revision and test an external client. Confirm the version, installation instructions and release date with the maintainer. Create the release tag from the exact commit that passed CI, record its SHA and workflow link, and keep published tags immutable. Confirm the private reporting channel and release owner before publishing.
