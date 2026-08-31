# SPDX-License-Identifier: MIT

import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import validate_isolated_swift_test_xunit as check


class IsolatedSwiftTestXUnitValidationTests(unittest.TestCase):
    qualified_name = "PostPH12PresentationTargetTests.physicalDirectPresentation"

    def report(self, body: str) -> Path:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        path = Path(directory.name) / "result.xml"
        path.write_text(body, encoding="utf-8")
        return path

    def valid_report(self) -> str:
        return """<?xml version="1.0" encoding="UTF-8"?>
<testsuites>
  <testsuite name="TestResults" errors="0" tests="1" failures="0" skipped="0" time="0.1">
    <testcase classname="VoxeliaCoreFoundationTests.PostPH12PresentationTargetTests" name="physicalDirectPresentation()" time="0.1" />
  </testsuite>
</testsuites>
"""

    def test_exact_single_witness_passes(self) -> None:
        self.assertEqual(
            check.validation_errors(self.report(self.valid_report()), self.qualified_name),
            [],
        )

    def test_zero_match_report_fails_closed(self) -> None:
        report = self.valid_report().replace('tests="1"', 'tests="0"').replace(
            "    <testcase", "    <!-- <testcase"
        ).replace(" time=\"0.1\" />", " time=\"0.1\" /> -->", 1)
        errors = check.validation_errors(self.report(report), self.qualified_name)
        self.assertTrue(any("totals differ" in error for error in errors))
        self.assertTrue(any("case count differs" in error for error in errors))

    def test_substituted_identity_fails_closed(self) -> None:
        report = self.valid_report().replace(
            "physicalDirectPresentation()", "substituted()"
        )
        self.assertTrue(
            any(
                "identity differs" in error
                for error in check.validation_errors(
                    self.report(report), self.qualified_name
                )
            )
        )

    def test_failure_total_and_element_fail_closed(self) -> None:
        report = self.valid_report().replace('failures="0"', 'failures="1"').replace(
            " />\n  </testsuite>", "><failure>failed</failure></testcase>\n  </testsuite>"
        )
        errors = check.validation_errors(self.report(report), self.qualified_name)
        self.assertTrue(any("totals differ" in error for error in errors))
        self.assertTrue(any("failure or error element" in error for error in errors))

    def test_malformed_report_fails_closed(self) -> None:
        errors = check.validation_errors(self.report("<testsuites>"), self.qualified_name)
        self.assertTrue(any("malformed" in error for error in errors))


if __name__ == "__main__":
    unittest.main()
