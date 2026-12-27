#!/bin/bash
# Install both public products from one exact revision in a disposable local repository.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"
version="${1:?Supply the exact SwiftPM version to test}"
if [[ "${GITHUB_REF_TYPE:-}" == tag && "${GITHUB_REF_NAME:-}" =~ ^v?2\. ]]; then
    version="${GITHUB_REF_NAME#v}"
fi
if [[ ! "$version" =~ ^2\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.+-]+)?$ ]]; then
    echo "Expected a 2.x package version." >&2
    exit 1
fi
changes="$(git status --porcelain --untracked-files=all)"
if [[ -n "$changes" ]]; then
    echo "The versioned client requires a clean checkout." >&2
    exit 1
fi
revision="$(git rev-parse HEAD)"
if [[ "$revision" != "${GITHUB_SHA:-$revision}" ]]; then
    echo "The checkout differs from the triggering commit." >&2
    exit 1
fi
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
export GIT_ALLOW_PROTOCOL=file
repo="$work/Injector.git"
git clone --quiet --bare --no-tags --no-hardlinks . "$repo"
git -C "$repo" tag "$version" "$revision"
cp -R Examples/Sources "$work/"
cp Scripts/Fixtures/ScopeOwner.swift "$work/Sources/Client/"
echo 'try await checkScopeOwner()' >> "$work/Sources/Client/main.swift"

tools=6.2
if [[ "${2:-}" == --compatibility ]]; then tools=5.9; fi
sed -e "1s/6\.2/$tools/" \
    -e "s|name: \"Injector\", path: \"\.\.\"|url: \"file://$repo\", exact: \"$version\"|" \
    Examples/Package.swift > "$work/Package.swift"
swift_tool=(swift)
if [[ "$(uname -s)" = Darwin ]]; then swift_tool=(xcrun swift); fi
"${swift_tool[@]}" run --package-path "$work" -c release Client
grep -Fq "\"$revision\"" "$work/Package.resolved"
grep -Fq "\"$version\"" "$work/Package.resolved"
echo "Verified both products with Injector $version at $revision"
