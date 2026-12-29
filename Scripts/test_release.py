"""Run with python3 Scripts/test_release.py. These checks require no project tags."""

import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from check_api import MODULES, compare, declarations
from check_release import baseline_tag, main, previous_stable, verify_checkout
from ios_simulator import select_device, verify_pair, verify_summary


class ReleaseTests(unittest.TestCase):
    tags = ["1.3.0", "2.0.0", "2.9.0", "2.10.0", "2.11.0-rc.1", "2.11.0", "3.0.0"]

    def test_next_release_in_development(self):
        self.assertEqual(previous_stable(self.tags), "2.11.0")

    def test_numeric_order_excludes_release_itself_and_future_releases(self):
        self.assertEqual(previous_stable(self.tags, "2.11.0"), "2.10.0")
        self.assertEqual(previous_stable(self.tags, "2.10.0-rc.2"), "2.9.0")
        self.assertEqual(previous_stable(self.tags, "2.10.1"), "2.10.0")

    def test_first_release_does_not_compare_across_major_versions(self):
        self.assertIsNone(previous_stable(self.tags, "2.0.0"))
        self.assertIsNone(previous_stable(["1.3.0", "2.0.0-beta.2", "2.3", "2.9.2-test", "3.0.0"]))

    def test_tag_matches_event_and_checked_out_revision(self):
        verify_checkout("a" * 40, "a" * 40, "a" * 40)
        with self.assertRaises(ValueError):
            verify_checkout("a" * 40, "b" * 40)
        with self.assertRaises(ValueError):
            verify_checkout("a" * 40, "a" * 40, "b" * 40)
        with self.assertRaises(ValueError):
            verify_checkout("a" * 40, "a" * 40, dirty=True)

    @patch("check_release.git")
    def test_branch_does_not_compare_with_its_own_tag(self, git):
        git.side_effect = ["2.9.0\n2.10.0", "2.10.0"]
        self.assertEqual(baseline_tag("HEAD", None), "2.9.0")

    @patch("check_release.git", return_value="2.9.0\n2.10.0")
    def test_local_edits_compare_with_the_release_at_head(self, git):
        verify_checkout("head", None, dirty=True)
        self.assertEqual(baseline_tag("HEAD", None, dirty=True), "2.10.0")

    def test_candidate_requires_a_valid_release_or_prerelease(self):
        for version in ("", "1.3.0", "2.x", "2.0.0-rc.01", "2.0.0-rc..1", "2.0.0*"):
            with self.subTest(version=version), self.assertRaisesRegex(ValueError, "version"):
                main(["--candidate", version])

    @patch.dict("os.environ", {}, clear=True)
    @patch("check_release.report")
    @patch("check_release.git")
    def test_clean_candidate_before_tagging(self, git, report):
        git.side_effect = ["false", "head", "", "", "tree", "1.3.0\n2.0.0"]
        main(["--candidate", "2.0.0-rc.1"])
        report.assert_any_call("Candidate `2.0.0-rc.1` on a clean checkout")
        git.assert_called_with("tag", "--list")

    @patch.dict("os.environ", {}, clear=True)
    @patch("check_release.git")
    def test_candidate_rejects_local_changes_and_a_tag_on_another_commit(self, git):
        git.side_effect = ["false", "head", "", "?? new-file"]
        with self.assertRaisesRegex(ValueError, "changes"):
            main(["--candidate", "2.0.0-rc.1"])
        git.side_effect = ["false", "head", "2.0.0", "another", ""]
        with self.assertRaisesRegex(ValueError, "Release tag"):
            main(["--candidate", "2.0.0"])

    @patch.dict("os.environ", {"GITHUB_REF_TYPE": "tag", "GITHUB_REF_NAME": "2.0.0"}, clear=True)
    @patch("check_release.git")
    def test_candidate_must_match_the_ci_event(self, git):
        git.side_effect = ["false", "head"]
        with self.assertRaisesRegex(ValueError, "triggering tag"):
            main(["--candidate", "2.0.0-rc.1"])

    @patch("check_release.git")
    def test_release_includes_stable_tags_from_other_branches(self, git):
        git.return_value = "2.0.0\nv2.1.0\n2.2.0\n2.3.0"
        self.assertEqual(baseline_tag("HEAD", "2.2.0-rc.2"), "v2.1.0")
        git.assert_called_once_with("tag", "--list")


class InterfaceTests(unittest.TestCase):
    def test_swift_62_feature_guards_preserve_the_wrapped_signatures(self):
        guard = "  #if compiler(>=5.3) && $NonescapableTypes\n"
        method = "  public func read() throws -> Swift.Int?\n"
        property_ = "  public var value: Swift.Int? {\n    get\n  }\n"
        guarded = guard + method + "  #endif\n" + guard + property_ + "  #endif\n"
        self.assertEqual(declarations(guarded), method + property_)
        self.assertNotEqual(declarations(guarded.replace("throws ", "")), method + property_)

    def test_other_conditions_and_alternate_branches_are_not_ignored(self):
        for conditional in (
            "#if compiler(>=6.3)\npublic func read()\n#endif\n",
            "#if compiler(>=5.3) && $NonescapableTypes\npublic func a()\n#else\npublic func b()\n#endif\n",
        ):
            self.assertEqual(declarations(conditional), conditional)

    def test_qualification_changes_preserve_the_same_nested_type(self):
        self.assertEqual(
            declarations("// toolchain\nimport Swift\npublic var a: Injector::Outer.Injector::Inner"),
            "public var a: Injector.Outer.Inner\n",
        )

    def test_signature_changes_in_either_module_require_review(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            baseline = directory / "API"
            for name in MODULES:
                (directory / f"{name}.swiftinterface").write_text("public func read() throws -> Swift.Int")
            compare(directory, baseline, update=True)
            self.assertEqual(compare(directory, baseline), "")
            for name in MODULES:
                with self.subTest(module=name):
                    path = directory / f"{name}.swiftinterface"
                    path.write_text("public func read() -> Swift.Int")
                    self.assertIn(f"API/{name}.api", compare(directory, baseline))
                    self.assertIn("throws", (baseline / f"{name}.api").read_text())
                    path.write_text("public func read() throws -> Swift.Int")

    def test_empty_interface_cannot_replace_the_baseline(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            (directory / "Injector.swiftinterface").write_text("// No declarations\n")
            with self.assertRaises(ValueError):
                compare(directory, directory / "API", update=True)
            self.assertFalse((directory / "API").exists())


class SimulatorTests(unittest.TestCase):
    phone = {
        "deviceId": "phone-1", "deviceName": "iPhone 17", "architecture": "arm64", "modelName": "iPhone 17",
        "platform": "iOS Simulator", "osBuildNumber": "23C54", "osVersion": "26.2",
    }
    plan = {"configurationId": "1", "configurationName": "Test Scheme Action"}
    summary = {
        "result": "Passed", "totalTestCount": 119, "passedTests": 119,
        "failedTests": 0, "skippedTests": 0, "expectedFailures": 0,
        "devicesAndConfigurations": [
            {"passedTests": 142, "failedTests": 0, "skippedTests": 0, "expectedFailures": 0,
             "device": phone, "testPlanConfiguration": plan}
        ],
    }

    def test_parameterized_runs_are_distinct_from_test_count(self):
        self.assertIn("119 tests across 142 runs", verify_summary(self.summary))

    def test_sanitized_suite_must_be_complete_and_warning_free(self):
        report = self.summary
        device = report["devicesAndConfigurations"][0]
        self.assertIn("Thread Sanitizer", verify_pair(report, report))
        for change in (
            {"runtimeWarnings": ["data race"]},
            {"totalTestCount": 118, "passedTests": 118},
            {"devicesAndConfigurations": [{**device, "passedTests": 141}]},
            {"result": "Failed"},
        ):
            with self.subTest(change=change), self.assertRaises(ValueError):
                verify_pair(report, {**report, **change})

    def test_device_runtime_and_plan_must_match_even_with_equal_counts(self):
        row = self.summary["devicesAndConfigurations"][0]
        for field in ("device", "testPlanConfiguration"):
            for key in row[field]:
                changed = {**row, field: {**row[field], key: "different"}}
                with self.subTest(key=key), self.assertRaises(ValueError):
                    verify_pair(self.summary, {**self.summary, "devicesAndConfigurations": [changed]})
            missing = {**self.summary, "devicesAndConfigurations": [{**row, field: {}}]}
            with self.subTest(missing=field), self.assertRaises(ValueError):
                verify_pair(missing, missing)

    def test_destination_order_is_irrelevant_but_run_counts_must_match_per_device(self):
        first = self.summary["devicesAndConfigurations"][0]
        second = {**first, "device": {**self.phone, "deviceId": "phone-2"}}
        report = {**self.summary, "devicesAndConfigurations": [first, second]}
        verify_pair(report, {**report, "devicesAndConfigurations": [second, first]})
        with self.assertRaises(ValueError):
            verify_pair(report, {**report, "devicesAndConfigurations": [
                {**first, "passedTests": 141}, {**second, "passedTests": 143}
            ]})

    def test_case_and_argument_identity_is_checked_independently_of_order_and_timing(self):
        row = {**self.summary["devicesAndConfigurations"][0], "passedTests": 3}
        report = {**self.summary, "passedTests": 2, "totalTestCount": 2, "devicesAndConfigurations": [row]}
        test = {"nodeType": "Test Case", "nodeIdentifierURL": "test://app/suite/first", "result": "Passed"}
        yes = {"nodeType": "Arguments", "nodeIdentifierURL": "test://app/suite/second?args=1", "result": "Passed"}
        no = {**yes, "nodeIdentifierURL": "test://app/suite/second?args=0"}
        parameterized = {**test, "nodeIdentifierURL": "test://app/suite/second", "children": [yes, no]}

        def details(*nodes):
            return {"devices": [self.phone], "testPlanConfigurations": [self.plan],
                    "testNodes": [{"nodeType": "Test Suite", "children": nodes}]}

        cases = details(test, parameterized)
        reordered = details({**parameterized, "children": [no, yes]}, {**test, "duration": "0.01s"})
        self.assertIn("matching test", verify_pair(report, report, cases, reordered))
        for invalid in (
            None, {}, details(test), details(test, test),
            details({**test, "nodeIdentifierURL": "test://app/suite/other"}, parameterized),
            details({**test, "result": "Skipped"}, parameterized),
            details(test, {**parameterized, "children": [yes]}),
            details(test, {**parameterized, "children": [yes, yes]}),
            details(test, {**parameterized, "children": [yes, {**no, "result": "Skipped"}]}),
            {**cases, "devices": [{**self.phone, "osVersion": "0.1"}]},
            {**cases, "testPlanConfigurations": []},
        ):
            with self.subTest(details=invalid), self.assertRaises(ValueError):
                verify_pair(report, report, cases, invalid)

    def test_empty_partial_or_unsuccessful_reports_fail(self):
        device = self.summary["devicesAndConfigurations"][0]
        for change in (
            {"result": "Failed"},
            {"totalTestCount": 0, "passedTests": 0},
            {"passedTests": 118},
            {"devicesAndConfigurations": []},
            {"devicesAndConfigurations": [{**device, "passedTests": 118}]},
            {"devicesAndConfigurations": [device, {**device, "passedTests": 0}]},
        ):
            with self.subTest(change=change), self.assertRaises(ValueError):
                verify_summary({**self.summary, **change})

    def test_failures_and_skips_are_rejected_at_both_levels(self):
        device = self.summary["devicesAndConfigurations"][0]
        for field in ("failedTests", "skippedTests", "expectedFailures"):
            with self.subTest(field=field), self.assertRaises(ValueError):
                verify_summary({**self.summary, field: 1})
            with self.subTest(device_field=field), self.assertRaises(ValueError):
                verify_summary({**self.summary, "devicesAndConfigurations": [{**device, field: 1}]})

    def test_newest_available_phone_supported_by_the_selected_sdk(self):
        devices = {
            "com.apple.CoreSimulator.SimRuntime.iOS-17-2": [
                {"name": "iPhone 15", "udid": "older", "isAvailable": True}
            ],
            "com.apple.CoreSimulator.SimRuntime.iOS-17-10": [
                {"name": "iPhone SE", "udid": "missing", "isAvailable": False},
                {"name": "iPhone 15", "udid": "expected", "isAvailable": True},
            ],
            "com.apple.CoreSimulator.SimRuntime.iOS-18-0": [
                {"name": "iPhone 16", "udid": "future", "isAvailable": True}
            ],
            "com.apple.CoreSimulator.SimRuntime.tvOS-17-11": [
                {"name": "Apple TV", "udid": "tv", "isAvailable": True}
            ],
        }
        self.assertEqual(select_device(devices, "17.11"), "expected")

    def test_missing_runtime_is_a_failure(self):
        with self.assertRaises(ValueError):
            select_device({}, "26.2")

    def test_immediate_task_tests_require_a_supported_runtime(self):
        phone = {"name": "iPhone", "isAvailable": True, "udid": "phone"}
        runtimes = {"com.apple.CoreSimulator.SimRuntime.iOS-18-6": [phone]}
        with self.assertRaises(ValueError):
            select_device(runtimes, "26.2", minimum_major=26)
        runtimes["com.apple.CoreSimulator.SimRuntime.iOS-26-0"] = [phone]
        self.assertEqual(select_device(runtimes, "26.2", minimum_major=26), "phone")


if __name__ == "__main__":
    unittest.main()
