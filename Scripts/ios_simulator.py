"""Select a compatible iPhone or verify an xcresulttool test summary."""

import argparse
import json
import re
import subprocess
import sys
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


def verify_summary(summary):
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
    return f"iOS Simulator passed {total} tests across {runs} runs including parameterized cases"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--summary", type=Path, help="Verify the JSON summary of a completed run")
    parser.add_argument("--minimum-major", type=int, default=0, help="Oldest allowed simulator runtime")
    args = parser.parse_args()
    path = args.summary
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
