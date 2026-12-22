"""Check package metadata, documentation links and executable Swift snippets."""

import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def manifest(directory):
    output = subprocess.check_output(["swift", "package", "--package-path", directory, "dump-package"])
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


def check_docs(scratch):
    # SwiftPM places modules in different directories depending on the build system.
    output = subprocess.check_output(["swift", "build", "--show-bin-path"], cwd=ROOT, text=True)
    products = Path(output.strip())
    compiler = ["swiftc", "-typecheck", "-swift-version", "6", "-warnings-as-errors"]
    if sys.platform == "darwin":
        sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True)
        compiler.extend(["-sdk", sdk.strip()])
    for directory in (products, products / "Modules"):
        if directory.is_dir():
            compiler.extend(["-I", directory])

    for page in sorted(ROOT.glob("*.md")):
        content = page.read_text(encoding="utf-8")
        for link in re.findall(r"\]\(([^)]+)\)", content):
            check_link(page, link)
        blocks = re.findall(r"^```swift\n(.*?)^```", content, re.MULTILINE | re.DOTALL)
        if not blocks:
            continue
        snippet = scratch / page.with_suffix(".swift").name
        snippet.write_text("\n".join(blocks), encoding="utf-8")
        subprocess.run([*compiler, snippet], check=True)
        print(f"Checked {page.name}")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        scratch = Path(directory)
        check_manifests(scratch)
        check_docs(scratch)
