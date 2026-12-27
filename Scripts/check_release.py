"""Verify checkout provenance and compare the library with the preceding stable 2.x API."""

import argparse
import os
import re
import subprocess
import sys


STABLE = re.compile(r"v?(2)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)")
PRERELEASE_ID = r"(?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)"
CANDIDATE = re.compile(
    rf"{STABLE.pattern}(?:-{PRERELEASE_ID}(?:\.{PRERELEASE_ID})*)?"
    r"(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?"
)


def version_number(tag):
    match = STABLE.fullmatch(tag)
    return tuple(map(int, match.groups())) if match else None


def previous_stable(tags, candidate=None):
    """Release tags, including prereleases, must not compare against themselves or a later release."""
    ceiling = version_number(re.split("[-+]", candidate)[0]) if candidate else None
    choices = []
    for tag in tags:
        number = version_number(tag)
        if number and (ceiling is None or number < ceiling):
            choices.append((number, tag))
    return max(choices)[1] if choices else None


def verify_checkout(head, expected, tagged=None, dirty=False, candidate=None):
    if expected and head != expected:
        raise ValueError("Checkout differs from the triggering commit")
    if tagged and head != tagged:
        raise ValueError("Release tag differs from the checked out commit")
    if dirty and (candidate or expected or tagged):
        raise ValueError("The checkout contains changes outside the reviewed commit")


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def baseline_tag(head, candidate, dirty=False):
    # A published version may come from another branch. On ordinary development
    # branches restrict the baseline to earlier commits in this branch's history.
    if candidate and version_number(re.split("[-+]", candidate)[0]):
        return previous_stable(git("tag", "--list").splitlines(), candidate)
    tags = git("tag", "--merged", head).splitlines()
    # Local edits on top of a release should be compared with that release.
    at_head = set() if dirty else set(git("tag", "--points-at", head).splitlines())
    return previous_stable(name for name in tags if name not in at_head)


def report(line):
    print(line, flush=True)
    summary = os.getenv("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as output:
            print(line, file=output)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--candidate", help="Require a clean checkout for a 2.x version such as 2.0.0-rc.1")
    candidate = parser.parse_args(argv).candidate
    if candidate is not None and not CANDIDATE.fullmatch(candidate):
        raise ValueError("Expected a 2.x release or prerelease version such as 2.0.0-rc.1")
    if git("rev-parse", "--is-shallow-repository") != "false":
        sys.exit("Fetch full history and tags before checking the API baseline")
    head = git("rev-parse", "HEAD")
    tag = os.getenv("GITHUB_REF_NAME") if os.getenv("GITHUB_REF_TYPE") == "tag" else None
    if candidate and tag and candidate != tag:
        raise ValueError("Candidate version differs from the triggering tag")
    if candidate and not tag and git("tag", "--list", candidate):
        tag = candidate
    tagged = git("rev-parse", f"refs/tags/{tag}^{{commit}}") if tag else None
    dirty = bool(git("status", "--porcelain", "--untracked-files=all"))
    verify_checkout(head, os.getenv("GITHUB_SHA"), tagged, dirty, candidate)
    if candidate:
        report(f"Candidate `{candidate}` on a clean checkout")
    report(f"### Injector commit `{head}`")
    report(f"Source tree `{git('rev-parse', 'HEAD^{tree}')}`")
    if dirty:
        report("Local edits detected. These identifiers describe only the base revision.")
    if os.getenv("GITHUB_RUN_ID"):
        url = f"{os.environ['GITHUB_SERVER_URL']}/{os.environ['GITHUB_REPOSITORY']}/actions/runs"
        report(f"[Workflow run]({url}/{os.environ['GITHUB_RUN_ID']})")

    baseline = baseline_tag(head, candidate or tag, dirty)
    if not baseline:
        report("No earlier stable 2.x release in this history. No API comparison ran.")
        return
    revision = git("rev-parse", f"refs/tags/{baseline}^{{commit}}")
    report(f"API baseline `{baseline}` at `{revision}`")
    tool = ["xcrun"] if sys.platform == "darwin" else []
    result = subprocess.run([*tool, "swift", "package", "diagnose-api-breaking-changes", revision])
    sys.exit(result.returncode)


if __name__ == "__main__":
    try:
        main()
    except ValueError as error:
        sys.exit(str(error))
