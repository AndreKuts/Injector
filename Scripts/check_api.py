"""Compare the two public Swift interfaces with the source-controlled 2.x contract."""

import argparse
import difflib
import re
import sys
from pathlib import Path


MODULES = ("Injector", "InjectorUI")
BASELINE = Path(__file__).resolve().parents[1] / "API"


def declarations(interface):
    # Compiler and SDK versions belong in the build report. Keep public attributes,
    # generic constraints, conformances and default arguments in the reviewed files.
    lines = [line for line in interface.splitlines() if not line.startswith(("//", "import "))]
    text = "\n".join(lines) + "\n"
    # Swift 6.2 wraps some declarations in a feature check that later Swift 6
    # compilers omit. Keep every declaration and leave nested conditions and #else intact.
    text = re.sub(
        r"^( *)#if compiler\(>=5\.3\) && \$NonescapableTypes\n"
        r"((?: *[^ #\n].*\n)+)\1#endif\n",
        r"\2", text, flags=re.MULTILINE,
    )
    # Swift 6.4 prints A::Outer.A::Inner instead of A.Outer.Inner.
    return re.sub(r"\.(?:InjectorUI|Injector)::", ".", text).replace("::", ".")


def compare(directory, baseline=BASELINE, update=False):
    changes = []
    files = {}
    for name in MODULES:
        actual = declarations((directory / f"{name}.swiftinterface").read_text(encoding="utf-8"))
        if "public " not in actual:
            raise ValueError(f"Missing public declarations for {name}")
        files[baseline / f"{name}.api"] = actual
    if update:
        baseline.mkdir(exist_ok=True)
    for path, actual in files.items():
        if update:
            path.write_text(actual, encoding="utf-8")
        else:
            expected = path.read_text(encoding="utf-8")
            changes.extend(difflib.unified_diff(
                expected.splitlines(keepends=True), actual.splitlines(keepends=True),
                fromfile=f"API/{path.name}", tofile=f"compiled/{path.name}",
            ))
    return "".join(changes)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--update", action="store_true", help="Write new snapshots for manual review")
    args = parser.parse_args()
    diff = compare(args.directory, update=args.update)
    if diff:
        sys.exit(f"Public API changed. Review the following diff.\n{diff}")
    print("Updated API snapshots for review" if args.update else "Both public interfaces match API/")
