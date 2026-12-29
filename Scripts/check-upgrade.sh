#!/bin/bash
# Replay the original 2.0.0 client against the candidate, then restore its lockfile.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"
stable="$(git rev-parse --verify 'refs/tags/2.0.0^{commit}')"
candidate="$(git rev-parse HEAD)"
if [[ "$candidate" != "${GITHUB_SHA:-$candidate}" || -n "$(git status --porcelain --untracked-files=all)" ]]; then
    echo "The upgrade check requires a clean checkout of the triggering commit." >&2
    exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_ALLOW_PROTOCOL=file
swift_tool=(swift)
if [[ "$(uname -s)" = Darwin ]]; then swift_tool=(xcrun swift); fi
cd "$work"
git init --quiet --bare Injector.git
git -C Injector.git fetch --quiet --no-tags "$root" refs/tags/2.0.0:refs/tags/2.0.0

# Keep the shipped consumer sources intact. Its local path becomes a normal 2.x range.
git -C "$root" archive "$stable" Examples | tar -xf -
python3 - <<'PY'
from pathlib import Path

manifest = Path("Examples/Package.swift")
original = manifest.read_text()
local = '.package(name: "Injector", path: "..")'
if original.count(local) != 1:
    raise SystemExit("Unexpected 2.0.0 example manifest")
url = Path("Injector.git").resolve().as_uri()
manifest.write_text(original.replace(local, f'.package(url: "{url}", from: "2.0.0")'))
PY

run_pinned_client() {
    local app="$1" version="$2" revision="$3"
    local lock="$app/Package.resolved"
    python3 - "$lock" "$version" "$revision" <<'PY'
import json
import sys
from pathlib import Path

lock, version, revision = sys.argv[1:]
pins = json.loads(Path(lock).read_bytes())["pins"]
states = [pin["state"] for pin in pins if pin["identity"] == "injector"]
if states != [{"version": version, "revision": revision}]:
    raise SystemExit(f"Unexpected Injector pin {states}, expected {version} at {revision}")
print(f"Verified Injector {version} at {revision}")
PY
    cp "$lock" expected.lock
    "${swift_tool[@]}" run --package-path "$app" --disable-dependency-cache --force-resolved-versions \
        -c release -Xswiftc -warnings-as-errors Client
    cmp expected.lock "$lock"
}

echo "Running the shipped client with its original dependency"
"${swift_tool[@]}" package --package-path Examples --disable-dependency-cache resolve
run_pinned_client Examples 2.0.0 "$stable"
mkdir baseline
cp -R Examples/{Package.swift,Package.resolved,Sources} baseline/

# Expose only one newer tag in the fixture. The synthetic version is never published.
echo "Upgrading to the candidate using a temporary local 2.1.0 tag"
git -C Injector.git fetch --quiet --no-tags "$root" HEAD:refs/tags/2.1.0
"${swift_tool[@]}" package --package-path Examples --disable-dependency-cache update injector
run_pinned_client Examples 2.1.0 "$candidate"
diff -r baseline/Sources Examples/Sources
cmp baseline/Package.swift Examples/Package.swift

# The newer tag still satisfies the range. Only the saved lockfile selects the old revision.
echo "Restoring the client and its original lockfile in a fresh build directory"
cp -R baseline rollback
run_pinned_client rollback 2.0.0 "$stable"
cmp baseline/Package.resolved rollback/Package.resolved
echo "Verified upgrade and locked rollback with the unmodified Injector 2.0.0 client"
