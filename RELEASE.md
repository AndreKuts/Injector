# Release and adoption checks

Injector is distributed as Swift source. The candidate version is `2.0.0-rc.1`. A local test run or a temporary tag used by a fixture does not constitute a published release.

## Verify the candidate locally

Run these checks on the reviewed commit in a clean, full clone with the 1.3.0 tag. Use the intended version consistently in both commands.

```sh
python3 -B Scripts/check_release.py --candidate 2.0.0-rc.1
bash Scripts/check-client.sh 2.0.0-rc.1
bash Scripts/check-migration.sh
```

The first check rejects a dirty tree and a candidate tag pointing elsewhere. Record the commit and tree it prints. The second builds both products from a temporary exact version and checks the resolved revision. It also verifies that session input is released on the owner's executor. The migration check uses a separate synthetic stable 2.0.0 tag to exercise incompatible major ranges, upgrade and rollback. These scripts leave the source repository's tags unchanged.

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
2. Review all new and deleted files, including tests and CI. Run [the local checks](CONTRIBUTING.md#automated-checks). Run the full [workflow](.github/workflows/ci.yml) on a clean commit. Retain the commit SHA, tree, exact toolchains, test summaries, coverage, API baseline, benchmark series and release notes. Workflow artifacts expire after 14 days. Archive longer-lived evidence with the release.
3. Test the real application with a versioned Git dependency. Verify its resolved commit, including transitive requirements. Exercise the rollback to the previous assembly. Test retained old handles, stale screen updates and persisted writes. Check peak and retained memory after repeated logins.
4. For a stable 2.x tag compare against the most recent lower stable 2.x release. For a branch compare against stable tags in its history. The [baseline script](Scripts/check_release.py) excludes prereleases and avoids comparing a tag to itself. The first 2.0 release intentionally has no stable 2.x baseline. Review behavior even if the signature check passes.
5. Publish an approved version from the exact successful commit. Use protected tags and immutable releases where supported. Never move a published tag. Verify that the published tag resolves to the approved SHA and repeat the versioned consumer build. If a release has a defect, publish a new version and document affected revisions.

## Integration boundaries

Keep package imports in assembly targets and UI models that opt into `InjectorUI`. The [sample feature](Examples/Sources/ProfileFeature/Profile.swift) compiles without the package on its module search path. Keep the application able to switch back to direct construction. Run the integration on a second feature before adopting a common policy. Establish performance limits against that application's existing measurements on target hardware.

Do not automatically collect labels, source locations or original errors. Confirm the [security process](SECURITY.md) with a private test notification by an authorized maintainer. Assign an on-call owner and backup in the adopting organization. Repository files cannot prove branch protection, receipt of messages or the availability of external maintainers.
