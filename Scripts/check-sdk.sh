#!/bin/bash
# Build two independent SDKs against a single dynamic copy of each Injector module.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --update-api ) ]]; then
    echo "Usage: bash Scripts/check-sdk.sh [--update-api]" >&2
    exit 1
fi
compiler="${SWIFTC:-$(xcrun --sdk macosx -f swiftc)}"
sdk="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/build" "$work/lib" "$work/public"
"$compiler" --version
flags=(-swift-version 6 -warnings-as-errors -parse-as-library -sdk "$sdk"
       -target "$(uname -m)-apple-macosx13.0" -L "$work/lib")

build_library() {
    local name="$1"
    shift
    "$compiler" "${flags[@]}" -enable-library-evolution -module-name "$name" \
        -module-cache-path "$work/cache" -emit-module -emit-library \
        -emit-module-path "$work/build/$name.swiftmodule" \
        -emit-module-interface-path "$work/build/$name.swiftinterface" \
        -Xlinker -install_name -Xlinker "@rpath/lib$name.dylib" \
        -o "$work/lib/lib$name.dylib" "$@"
    # Distribute only the public text interface. Keep all compiled, package and
    # private modules outside the SDKs' and application's import search paths.
    cp "$work/build/$name.swiftinterface" "$work/public/"
    echo "Verified $name.swiftinterface"
}

for module in Injector InjectorUI; do
    package=(-package-name Injector -I "$work/build"
             -emit-package-module-interface-path "$work/build/$module.package.swiftinterface")
    if [[ "$module" == InjectorUI ]]; then package+=(-lInjector); fi
    build_library "$module" "${package[@]}" Sources/"$module"/*.swift
done

consumer=(-I "$work/public" -lInjector -lInjectorUI)
for module in StoreSDK ProfileSDK; do
    build_library "$module" "${consumer[@]}" "Scripts/Fixtures/SDK/$module.swift"
done

# Use a fresh cache so a previously compiled binary module cannot mask a broken import.
"$compiler" "${flags[@]}" "${consumer[@]}" -module-cache-path "$work/client-cache" \
    -lStoreSDK -lProfileSDK -Xlinker -rpath -Xlinker "$work/lib" \
    -o "$work/Client" Scripts/Fixtures/SDK/Client.swift
"$work/Client"
if [[ -n "${REPORT:-}" ]]; then
    mkdir -p "$REPORT/interfaces"
    cp "$work/public/"*.swiftinterface "$REPORT/interfaces/"
fi
if [[ "${1:-}" == --update-api ]]; then
    python3 -B Scripts/check_api.py "$work/public" --update
else
    python3 -B Scripts/check_api.py "$work/public"
fi
