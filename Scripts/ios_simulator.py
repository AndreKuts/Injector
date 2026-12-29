"""Select a compatible iPhone or verify an xcresulttool test summary."""

import argparse
import json
import re
import subprocess
import sys
from collections import Counter
from pathlib import Path


def select_device(devices, sdk, minimum_major=0):
    newest = tuple(map(int, sdk.split(".")))
    phones = []
    for runtime, entries in devices.items():
        match = re.fullmatch(r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-([0-9-]+)", runtime)
        if not match:
            continue
        version = tuple(map(int, match.group(1).split("-")))
        if version > newest or version[0] < minimum_major:
            continue
        for device in entries:
            if device["isAvailable"] and device["name"].startswith("iPhone"):
                phones.append((version, device["udid"]))
    if not phones:
        raise ValueError(f"No available iPhone simulator for iOS {minimum_major} through SDK {sdk}")
    return max(phones)[1]


def test_counts(summary):
    # Xcode counts distinct tests at the top level and parameterized runs per device.
    total = summary["totalTestCount"]
    devices = summary["devicesAndConfigurations"]
    if summary["result"] != "Passed" or not devices or total <= 0 or summary["passedTests"] != total:
        raise ValueError("Expected a complete successful iOS Simulator test run")
    for counts in [summary, *devices]:
        if counts["failedTests"] or counts["skippedTests"] or counts["expectedFailures"]:
            raise ValueError("Unexpected failed or skipped iOS Simulator tests")
        if counts["passedTests"] <= 0:
            raise ValueError("Empty iOS Simulator configuration")
    runs = sum(device["passedTests"] for device in devices)
    if runs < total:
        raise ValueError("Missing iOS Simulator test runs")
    return total, runs


def verify_summary(summary):
    total, runs = test_counts(summary)
    return f"iOS Simulator passed {total} tests across {runs} runs including parameterized cases"


def device_key(device):
    fields = ("deviceId", "deviceName", "architecture", "modelName", "osVersion")
    key = tuple(device.get(field) for field in fields)
    if not all(key):
        raise ValueError("Missing simulator identity in test report")
    return (*key, device.get("platform"), device.get("osBuildNumber"))


def configuration_key(configuration):
    key = (configuration.get("configurationId"), configuration.get("configurationName"))
    if not all(key):
        raise ValueError("Missing test plan configuration in test report")
    return key


def destinations(summary):
    return Counter(
        (device_key(row.get("device", {})), configuration_key(row.get("testPlanConfiguration", {})),
         row["passedTests"])
        for row in summary["devicesAndConfigurations"]
    )


def case_manifest(report, summary):
    # This workflow runs once on a single simulator. Ignore timing and execution order.
    rows = summary["devicesAndConfigurations"]
    devices = [device_key(device) for device in report.get("devices", [])]
    plans = [configuration_key(plan) for plan in report.get("testPlanConfigurations", [])]
    if len(rows) != 1:
        raise ValueError("Test details require a single simulator and configuration")
    if devices != [device_key(rows[0]["device"])]:
        raise ValueError("Simulator in test details differs from the summary")
    if plans != [configuration_key(rows[0]["testPlanConfiguration"])]:
        raise ValueError("Test configuration in test details differs from the summary")
    tests = {}
    pending = list(report.get("testNodes", []))
    while pending:
        node = pending.pop()
        children = node.get("children", [])
        if node.get("nodeType") != "Test Case":
            pending.extend(children)
            continue
        identifier = node.get("nodeIdentifierURL") or node.get("nodeIdentifier")
        if not identifier or identifier in tests or node.get("result") != "Passed":
            raise ValueError("Missing, duplicate or unsuccessful simulator test")
        arguments = Counter()
        for child in children:
            if child.get("nodeType") == "Arguments":
                argument = child.get("nodeIdentifierURL") or child.get("name")
                if not argument or child.get("result") != "Passed":
                    raise ValueError(f"Missing or unsuccessful argument for {identifier}")
                arguments[argument] += 1
        tests[identifier] = arguments
    runs = sum(sum(arguments.values()) or 1 for arguments in tests.values())
    if (len(tests), runs) != test_counts(summary):
        raise ValueError("Simulator test details disagree with summary counts")
    return tests


def verify_pair(regular, sanitized, cases=None, sanitized_cases=None):
    expected = test_counts(regular)
    actual = test_counts(sanitized)
    if sanitized.get("runtimeWarnings"):
        raise ValueError("Runtime warnings in the Thread Sanitizer run")
    if expected != actual:
        raise ValueError("Thread Sanitizer must run the same number of tests and parameterized cases")
    if destinations(regular) != destinations(sanitized):
        raise ValueError("Thread Sanitizer must use the same devices, runtimes and test configurations")
    result = f"{verify_summary(sanitized)} in both regular and Thread Sanitizer builds"
    if cases is None and sanitized_cases is None:
        return result
    if cases is None or sanitized_cases is None:
        raise ValueError("Both simulator test detail reports are required")
    original = case_manifest(cases, regular)
    instrumented = case_manifest(sanitized_cases, sanitized)
    if original != instrumented:
        changed = sorted(
            key for key in original.keys() | instrumented.keys() if original.get(key) != instrumented.get(key)
        )
        raise ValueError(f"Thread Sanitizer test or parameter mismatch for {changed[0]}")
    return f"{result} with matching test and argument identifiers"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--summary", type=Path, help="Verify the JSON summary of a completed run")
    parser.add_argument("--sanitized", type=Path, help="Compare a Thread Sanitizer run with --summary")
    parser.add_argument("--cases", type=Path, help="Regular xcresulttool test-results tests JSON")
    parser.add_argument("--sanitized-cases", type=Path, help="Thread Sanitizer test-results tests JSON")
    parser.add_argument("--minimum-major", type=int, default=0, help="Oldest allowed simulator runtime")
    args = parser.parse_args()
    path = args.summary
    if (args.cases or args.sanitized_cases) and not (args.sanitized and args.cases and args.sanitized_cases):
        parser.error("--cases and --sanitized-cases require each other and --sanitized")
    if args.sanitized:
        if not path:
            parser.error("--sanitized requires --summary")
        reports = [path, args.sanitized]
        if args.cases:
            reports.extend([args.cases, args.sanitized_cases])
        print(verify_pair(*(json.loads(report.read_bytes()) for report in reports)))
        return
    if path:
        print(verify_summary(json.loads(path.read_text(encoding="utf-8"))))
        return
    sdk = subprocess.check_output(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-version"], text=True)
    listing = subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "--json"])
    print(select_device(json.loads(listing)["devices"], sdk.strip(), args.minimum_major))


if __name__ == "__main__":
    try:
        main()
    except ValueError as error:
        sys.exit(str(error))
