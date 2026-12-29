# Release and adoption checks

Injector is distributed as Swift source. The API baseline for 2.1.0 is `2.0.0`. A local test run or a temporary tag used by a fixture does not constitute a published release.

## Verify the candidate locally

Run these checks on the reviewed commit in a clean, full clone with the 1.3.0 and 2.0.0 tags. Use the intended version consistently in both commands.

```sh
python3 -B Scripts/check_release.py --candidate 2.1.0
bash Scripts/check-client.sh 2.1.0
bash Scripts/check-migration.sh
bash Scripts/check-upgrade.sh
bash Scripts/check-sdk.sh
```

The first check rejects a dirty tree and a candidate tag pointing elsewhere. Record the commit and tree it prints. The second builds both products from a temporary exact version and checks the resolved revision. It also verifies that session input is released on the owner's executor. The migration check uses a separate synthetic stable 2.0.0 tag to exercise incompatible major ranges, upgrade and rollback. The 2.x upgrade check uses the original 2.0.0 client throughout, verifies each revision and restores its saved lockfile with strict resolution. Both scripts use local fixture tags and leave the source repository's tags unchanged.

## Multiple frameworks

Prefer assembly in one application target. Pass services across module boundaries as protocols or ordinary values. When independent SDKs must share registered values or keyed assembly, link both to the same loaded copy of each module. A single copy in a final executable works for statically linked features. Embedding a private copy in each dynamic framework is unsupported. SwiftPM products keep their automatic linkage.

Run [the two-SDK check](Scripts/check-sdk.sh) on macOS. The app imports four public text interfaces, registers a storefront through one SDK, reads it from another and checks a missing binding, two sessions and re-entry. This fixture uses dynamic libraries and synthetic accounts. Test the final application separately.

For an unstripped build set the three variables below to the executable paths inside your app and framework bundles. Inspect both linked libraries and definitions in the binaries.

```sh
xcrun otool -L "$APP_BINARY" "$FEATURE_A_BINARY" "$FEATURE_B_BINARY"
xcrun nm -AgU "$APP_BINARY" "$FEATURE_A_BINARY" "$FEATURE_B_BINARY" | \
  xcrun swift-demangle | grep -E 'type metadata accessor for Injector(UI\.InjectorRegistry|\.Resolver)'
```

Check for the same dynamic library paths and for repeated definitions of the same type in different binaries. If symbols were stripped, inspect the Xcode link maps and loaded images. A missing symbol alone cannot establish uniqueness. Verify cross-framework lookup and failure propagation in an integration test.

## Candidate API and evidence

The [core](API/Injector.api) and [wrapper](API/InjectorUI.api) snapshots cover the macOS Swift 6 public declarations. The 2.1 changes add `RegistryBuilder`, `RegistryError`, `DependencyInjector.isFrozen` and `InjectorRegistry.configure`. The [migration guide](MIGRATION.md) covers earlier versions. The SDK check compares a fresh build against the snapshots. The released 2.0.0 client must also run unchanged against the candidate. Swift 5 clients use the compatibility manifest and a separate versioned build.

Before publication collect the run's verification archive and match `revision.txt` to the intended commit and tree. Preserve the archive with the draft release before publishing it. The CI retention window is 90 days. Keep the tagged API snapshots, release notes and revision available after that window. Include toolchains, raw interfaces, test results, benchmarks and the workflow URL in the archived evidence.

## Review a candidate

| Owner              | Evidence to collect                                                                                                                                         |
| ------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Maintainer         | Reviewed commit and source tree, version, release notes, supported branches, primary and backup responders                                                  |
| Mobile platform    | CI URL for that commit, minimum supported compiler and SDK builds, representative devices and versioned external client                                     |
| Feature team       | Test the production and preview entry points, simultaneous sessions, both orders of access, logout during loading and a delayed write after signing back in |
| Operations         | Private reporting route, permitted diagnostic fields, recovery drill and approved startup, memory and latency budgets                                       |
| Open source review | Inventory of packages and plugins, notices, attribution and distribution policy                                                                             |

The [library manifest](Package.swift) declares no external packages, plugins, binary dependencies or resource processing. The library uses Swift concurrency and Foundation for synchronous assembly context, depth accounting and registry synchronization. It does not send data or access files, persistent storage or the network. Review the assembled application's own factories, SDKs, logging and privacy declarations separately.

Preserve the repository [MIT notice](LICENSE) and SPDX source headers. The existing license identifies Andrew and the source headers identify Andrew Kuts. Confirm the attribution for redistribution with the owner before publication. Do not silently change the legal notice.

## Before tagging

1. Verify each public contract in [the guide](README.md) and each breaking change in [migration](MIGRATION.md). Confirm a supported toolchain matrix and private reporting route. Record actual contacts and support dates with the release. Do not assume a support period from an available Git tag.
2. Review all new and deleted files, including tests and CI. Run [the local checks](CONTRIBUTING.md#automated-checks). Push a candidate branch and run the full [workflow](.github/workflows/ci.yml) on the intended commit. Check the [master rules](https://github.com/AndreKuts/Injector/rules/30615077) and [release tag rules](https://github.com/AndreKuts/Injector/rules/30615079) before merging. Keep the five required check names aligned with the workflow.
3. Test the real application with a versioned Git dependency. Verify its resolved commit, including transitive requirements. Exercise the rollback to the previous assembly. Test retained old handles, stale screen updates and persisted writes. Check peak and retained memory after repeated logins.
4. For a stable 2.x tag compare against the most recent lower stable 2.x release. For a branch compare against stable tags in its history. The [baseline script](Scripts/check_release.py) excludes prereleases and avoids comparing a tag to itself. The first 2.0 release intentionally has no stable 2.x baseline. Review behavior even if the signature check passes.
5. Publish an approved version from the exact successful commit. Confirm release immutability and private vulnerability reporting are enabled. Create the release as a draft and attach reviewed evidence before publication. Never move a published tag. Verify that the published tag resolves to the approved SHA and repeat the versioned consumer build. If a release has a defect, publish a new version and document affected revisions.

## Integration boundaries

For a production pilot record the device, OS, toolchain, app revision, package pin and comparison build. Exercise two independently built features on a physical device. Switch A → B → A during an active request, cancel the first request and deliver its stale UI and persisted writes after the second login. Verify the replacement session stays unchanged. Repeat login and logout with Instruments, compare retained allocations and cold startup with the previous build, then restore that build and its original package pin. Record the measured limits, pass criteria, results and owner approval before stable adoption.

Keep package imports in assembly targets and UI models that opt into `InjectorUI`. The [sample feature](Examples/Sources/ProfileFeature/Profile.swift) compiles without the package on its module search path. Keep the application able to switch back to direct construction. Run the integration on a second feature before adopting a common policy. Establish performance limits against that application's existing measurements on target hardware.

Do not automatically collect labels, source locations or original errors. Confirm the [security process](SECURITY.md) with a private test notification by an authorized maintainer. Assign an on-call owner and backup in the adopting organization. Repository files cannot prove branch protection, receipt of messages or the availability of external maintainers.
