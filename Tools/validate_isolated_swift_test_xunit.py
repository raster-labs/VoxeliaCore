#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Validate one exact Swift Testing witness from SwiftPM xUnit output."""

from __future__ import annotations

import argparse
import json
import sys
import xml.etree.ElementTree as ET
from pathlib import Path


def validation_errors(report: Path, qualified_test_name: str) -> list[str]:
    errors: list[str] = []
    try:
        suite_name, test_name = qualified_test_name.rsplit(".", 1)
    except ValueError:
        return ["expected test identifier is not suite-qualified"]
    try:
        root = ET.parse(report).getroot()
    except (OSError, ET.ParseError) as error:
        return [f"isolated Swift test report is unavailable or malformed: {error}"]

    suites = root.findall(".//testsuite")
    cases = root.findall(".//testcase")
    totals = {key: 0 for key in ("tests", "errors", "failures", "skipped")}
    for suite in suites:
        for key in totals:
            try:
                totals[key] += int(suite.get(key, "0"))
            except ValueError:
                errors.append(f"isolated Swift test report has non-integer {key}")

    expected_class = f"VoxeliaCoreFoundationTests.{suite_name}"
    expected_method = f"{test_name}()"
    if totals != {"tests": 1, "errors": 0, "failures": 0, "skipped": 0}:
        errors.append(f"isolated Swift test totals differ: {totals}")
    if len(cases) != 1:
        errors.append(f"isolated Swift test case count differs: {len(cases)}")
    elif (
        cases[0].get("classname") != expected_class
        or cases[0].get("name") != expected_method
    ):
        errors.append(
            "isolated Swift test identity differs: "
            f"{cases[0].get('classname')}.{cases[0].get('name')}"
        )
    if root.findall(".//failure") or root.findall(".//error"):
        errors.append("isolated Swift test report contains a failure or error element")
    return errors


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("report", type=Path)
    parser.add_argument("qualified_test_name")
    arguments = parser.parse_args()
    errors = validation_errors(arguments.report, arguments.qualified_test_name)
    print(
        json.dumps(
            {
                "recordType": "isolated_swift_test_xunit_validation",
                "test": arguments.qualified_test_name,
                "result": "passed" if not errors else "failed",
                "errorCount": len(errors),
            },
            sort_keys=True,
        )
    )
    for error in errors:
        print(error, file=sys.stderr)
    return 0 if not errors else 1


if __name__ == "__main__":
    raise SystemExit(main())
