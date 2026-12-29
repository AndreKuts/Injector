"""Check package metadata, documentation and the Swift 6 client isolation contract."""

import argparse
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
TOOL = ["xcrun"] if sys.platform == "darwin" else []


def manifest(directory):
    output = subprocess.check_output([*TOOL, "swift", "package", "--package-path", directory, "dump-package"])
    return json.loads(output)


def check_manifests(scratch):
    main = manifest(ROOT)
    (scratch / "Package.swift").write_bytes((ROOT / "Package@swift-5.9.swift").read_bytes())
    fallback = manifest(scratch)
    for package, tools in ((main, "6.2.0"), (fallback, "5.9.0")):
        if package["toolsVersion"]["_version"] != tools:
            raise SystemExit(f"Expected Swift tools {tools}")
    if main["swiftLanguageVersions"] != ["6"] or fallback.get("swiftLanguageVersions") not in (None, ["5"]):
        raise SystemExit("Unexpected Swift language mode")
    for field in ("name", "platforms", "products", "dependencies", "targets"):
        if main[field] != fallback[field]:
            raise SystemExit(f"Manifest mismatch in {field}")


def check_link(page, link):
    if "://" in link:
        return
    path, _, anchor = link.partition("#")
    target = page.parent / path if path else page
    if not target.is_file():
        raise SystemExit(f"Broken relative link in {page.name} to {link}")
    if anchor:
        headings = re.findall(r"^#+ (.+)$", target.read_text(encoding="utf-8"), re.MULTILINE)
        slugs = {re.sub(r"[^\w -]", "", title.lower()).replace(" ", "-") for title in headings}
        if anchor not in slugs:
            raise SystemExit(f"Unknown heading in {page.name} at {link}")


def client_compiler(scratch, scratch_path):
    # SwiftPM places modules in different directories depending on the build system.
    command = [*TOOL, "swift", "build", "--show-bin-path"]
    if scratch_path:
        command.extend(["--scratch-path", scratch_path.resolve()])
    output = subprocess.check_output(command, cwd=ROOT, text=True)
    products = Path(output.strip())
    # Some actor isolation diagnostics run after type checking. Emit a real object file.
    compiler = [
        *TOOL, "swiftc", "-c", "-o", scratch / "client.o",
        "-swift-version", "6", "-strict-concurrency=complete", "-warnings-as-errors",
    ]
    if sys.platform == "darwin":
        sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True)
        compiler.extend(["-sdk", sdk.strip()])
    for directory in (products, products / "Modules"):
        if directory.is_dir():
            compiler.extend(["-I", directory])
    return compiler


def compile_client(compiler, source):
    for isolation in ("nonisolated", "MainActor"):
        subprocess.run([*compiler, "-default-isolation", isolation, source], check=True)
        print(f"Compiled {source.name} with {isolation} isolation")


def check_docs(scratch, compiler):
    for page in sorted(ROOT.glob("*.md")):
        content = page.read_text(encoding="utf-8")
        for link in re.findall(r"\]\(([^)]+)\)", content):
            check_link(page, link)
        blocks = re.findall(r"^```swift\n(.*?)^```", content, re.MULTILINE | re.DOTALL)
        if not blocks:
            continue
        snippet = scratch / page.with_suffix(".swift").name
        snippet.write_text("\n".join(blocks), encoding="utf-8")
        compile_client(compiler, snippet)


def check_fixture(compiler, name, expectations):
    fixture = ROOT / "Scripts/Fixtures" / name
    compile_client(compiler, fixture)
    for flag, fragments in expectations.items():
        result = subprocess.run([*compiler, "-D", flag, fixture], capture_output=True, text=True)
        if result.returncode == 0:
            raise SystemExit(f"Unexpectedly accepted {flag}")
        errors = [line for line in result.stderr.splitlines() if ": error: " in line]
        if not any(all(part in line for part in fragments) for line in errors):
            raise SystemExit(f"Unexpected diagnostic for {flag}\n{result.stderr}")
        print(f"Rejected {flag} as expected")


def check_isolation(compiler, scratch):
    # Build the domain module without Injector on the module search path. It must be
    # usable with another assembly. Compile the consumer with both isolation defaults.
    feature = ROOT / "Examples/Sources/ProfileFeature/Profile.swift"
    module = scratch / "ProfileFeature.swiftmodule"
    flags = [*TOOL, "swiftc", "-swift-version", "6", "-strict-concurrency=complete", "-warnings-as-errors"]
    if "-sdk" in compiler:
        flags.extend(["-sdk", compiler[compiler.index("-sdk") + 1]])
    subprocess.run([*flags, "-emit-module", "-module-name", "ProfileFeature",
                    "-emit-module-path", module, feature], check=True)
    compile_client([*compiler, "-I", scratch], ROOT / "Examples/Sources/Client/main.swift")

    check_fixture(compiler, "PropertyInjection.swift", {
        "NONSENDABLE_PROPERTY": ("Mutable", "Sendable"),
        "NONSENDABLE_KEY": ("Mutable", "Sendable"),
        "MUTABLE_ACTOR_KEY": ("Mutable", "Sendable"),
        "MUTABLE_ACTOR_INFERRED": ("Mutable", "Sendable"),
        "MISMATCHED_KEY": ("initializer",),
        "MUTABLE_REGISTRATION": ("Mutable", "Sendable"),
        "WRONG_REGISTRY_TYPE": ("Int", "String"),
        "MUTABLE_LOOKUP": ("Mutable", "Sendable"),
        "MUTABLE_FACTORY_RESULT": ("Mutable", "Sendable"),
        "MUTABLE_FACTORY_CAPTURE": ("capture of 'state'", "Sendable"),
        "MUTABLE_BUILDER_INSTANCE": ("Mutable", "Sendable"),
        "MUTABLE_BUILDER_RESULT": ("Mutable", "Sendable"),
        "MUTABLE_BUILDER_CAPTURE": ("capture of 'state'", "Sendable"),
        "WRONG_BUILDER_TYPE": ("Int", "String"),
        "INJECT_ASYNC": ("async", "synchronous"),
        "WRONG_PROPERTY_TYPE": ("String", "Int"),
    })
    check_fixture(compiler, "Isolation.swift", {
        "SHARE_BUILDER": ("ContainerBuilder", "Sendable"),
        "SHARE_RESOLVER": ("Resolver", "Sendable"),
        "MUTABLE_RESULT": ("Mutable", "Sendable"),
        "CAPTURE_MUTABLE": ("capture of 'state'", "Sendable"),
        "SHARED_CAPTURE_MUTABLE": ("capture of 'state'", "Sendable"),
        "MUTABLE_CONTEXT": ("Mutable", "Sendable"),
        "SESSION_CAPTURE_MUTABLE": ("capture of 'state'", "Sendable"),
    })
    check_fixture(compiler, "TypedKeys.swift", {
        "RETAG_KEY": ("DependencyKey", "Service", "Sendable"),
        "STRENGTHEN_RESULT": ("Service", "Sendable"),
        "MUTABLE_INSTANCE": ("MutableCounter", "Sendable"),
        "MUTABLE_FACTORY": ("MutableCounter", "Sendable"),
        "MUTABLE_SINGLETON": ("MutableCounter", "Sendable"),
        "MUTABLE_SCOPED": ("MutableCounter", "Sendable"),
        "WRONG_INPUT": ("MutableCounter", "Sendable"),
        "WRONG_CACHE": ("NSCache", "NSNumber", "NSString"),
        "RAW_LOOKUP": ("Service", "DependencyKey"),
        "RAW_REGISTRATION": ("Service", "DependencyKey"),
        "RAW_INPUT": ("Service", "DependencyKey"),
    })


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--scratch-path", type=Path, help="Same SwiftPM scratch directory as swift test")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory:
        scratch = Path(directory)
        check_manifests(scratch)
        compiler = client_compiler(scratch, args.scratch_path)
        check_docs(scratch, compiler)
        check_isolation(compiler, scratch)
