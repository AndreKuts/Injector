#!/bin/bash
# Exercise the entire version graph in a disposable local repository with no Git network access.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
cd "$work"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_ALLOW_PROTOCOL=file
swift_tool=(swift)
if [[ "$(uname -s)" = Darwin ]]; then swift_tool=(xcrun swift); fi

# Fetch the exact 1.3.0 revision. Commit the candidate only to this local fixture,
# so local checks also see uncommitted changes and files added since the previous release.
old="$(git -C "$root" rev-parse --verify 'refs/tags/1.3.0^{commit}')"
git init --quiet --bare Injector.git
git -C Injector.git fetch --quiet --no-tags "$root" refs/tags/1.3.0:refs/tags/1.3.0
mkdir Injector
cp -R "$root"/{Package.swift,Package@swift-5.9.swift,Sources,Tests} Injector/
git init --quiet Injector
git -C Injector add .
git -C Injector -c user.name=Fixture -c user.email=fixture@example.invalid commit --quiet -m "Candidate"
candidate="$(git -C Injector rev-parse HEAD)"
git -C Injector.git fetch --quiet ../Injector HEAD:refs/tags/2.0.0
url="$(python3 -c 'from pathlib import Path; print(Path("Injector.git").resolve().as_uri())')"

mkdir -p Feature/Sources/Feature App/Sources/App
cp "$root/Scripts/Fixtures/RegistryCopy.swift" App/Sources/App/
cat > Feature/Sources/Feature/Feature.swift <<'SWIFT'
import Injector
public func makeBuilder() -> ContainerBuilder { ContainerBuilder() }
SWIFT
cat > App/Sources/App/main.swift <<'SWIFT'
import Feature
import Injector
let builder = makeBuilder()
let key = Int.self
try builder.register(key, instance: 42)
let answer = try builder.build().resolve(key)
precondition(answer == 42)
checkRegistryCopies()
SWIFT

configure_dependencies() {
    local ui=''
    if [[ "$2" == 2.* ]]; then ui=', .product(name: "InjectorUI", package: "Injector")'; fi
    cat > Feature/Package.swift <<EOF
// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "Feature", platforms: [.macOS(.v13)],
    products: [.library(name: "Feature", targets: ["Feature"])],
    dependencies: [.package(url: "$url", from: "$1")],
    targets: [.target(name: "Feature", dependencies: ["Injector"])])
EOF
    cat > App/Package.swift <<EOF
// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "App", platforms: [.macOS(.v13)],
    dependencies: [.package(path: "../Feature"), .package(url: "$url", from: "$2")],
    targets: [.executableTarget(name: "App", dependencies: ["Feature", "Injector"$ui])])
EOF
}

check_pin() {
    python3 - "$1" "$2" <<'PY'
import json
import sys
from pathlib import Path
pins = json.loads(Path("App/Package.resolved").read_text())["pins"]
states = [pin["state"] for pin in pins if pin["identity"] == "injector"]
if len(states) != 1 or states[0]["version"] != sys.argv[1] or states[0]["revision"] != sys.argv[2]:
    sys.exit(f"Unexpected Injector lockfile entry {states}")
print(f"Verified Injector {sys.argv[1]} at {sys.argv[2]}")
PY
}

configure_dependencies 1.3.0 2.0.0
if "${swift_tool[@]}" package --package-path App --disable-dependency-cache resolve > conflict.log 2>&1; then
    echo "The solver accepted disjoint major versions" >&2
    exit 1
fi
cat conflict.log
grep -Fq '1.3.0' conflict.log
grep -Fq '2.0.0' conflict.log

configure_dependencies 1.3.0 1.3.0
"${swift_tool[@]}" run --package-path App --disable-dependency-cache -c release App
check_pin 1.3.0 "$old"
mkdir -p baseline/App baseline/Feature
cp -R App/{Package.swift,Package.resolved,Sources} baseline/App/
cp -R Feature/{Package.swift,Sources} baseline/Feature/

echo "Testing the current sources under a temporary local 2.0.0 tag"
configure_dependencies 2.0.0 2.0.0
sed 's/let key = Int.self/let key = DependencyKey<Int>()/' App/Sources/App/main.swift > upgraded.swift
mv upgraded.swift App/Sources/App/main.swift
"${swift_tool[@]}" run --package-path App --disable-dependency-cache -c release -Xswiftc -warnings-as-errors App
check_pin 2.0.0 "$candidate"

# Restore both manifests and the saved application lockfile with fresh build products.
cp -R baseline/App/. App/
cp -R baseline/Feature/. Feature/
"${swift_tool[@]}" run --package-path App --scratch-path "$work/rollback" --disable-dependency-cache \
    --force-resolved-versions -c release App
cmp baseline/App/Package.resolved App/Package.resolved
check_pin 1.3.0 "$old"
