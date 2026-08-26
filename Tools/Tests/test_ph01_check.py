#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Negative self-tests for the Core PH-01 conformance rules."""

from __future__ import annotations

import sys
import tempfile
import unittest
from pathlib import Path


TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

import ph01_check  # noqa: E402


class PH01ConformanceSelfTests(unittest.TestCase):
    def test_identifier_contract_rejects_duplicates_and_omissions(self) -> None:
        actual = ["PH01-T001", "PH01-T001"]
        errors = ph01_check.exact_identifier_errors(actual, {"PH01-T001", "PH01-T002"}, "test")
        self.assertTrue(any("duplicated" in error for error in errors))
        self.assertTrue(any("differ" in error for error in errors))

    def test_source_policy_rejects_force_try(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for target in ph01_check.ph00_check.EXPECTED_GRAPH:
                target_dir = root / "Sources" / target
                target_dir.mkdir(parents=True)
                expected = ph01_check.ACTIVE_FILES.get(target, {"PH00Marker.swift"})
                for name in expected:
                    body = "public struct Injected {}\n" if target in ph01_check.ACTIVE_TARGETS else "enum Marker {}\n"
                    if target == "VoxeliaSpatial" and name == "FiniteSpatialValues.swift":
                        body += "let bad = try! operation()\n"
                    (target_dir / name).write_text(
                        "// SPDX-License-Identifier: MIT\n"
                        "#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))\n#endif\n"
                        "#if !arch(arm64)\n#endif\n" + body,
                        encoding="utf-8",
                    )
            errors = ph01_check.source_errors(root)
            self.assertTrue(any("force try" in error for error in errors))

    def test_refusal_allocation_is_fresh_and_complete(self) -> None:
        self.assertEqual(len(ph01_check.EXPECTED_REFUSALS), 16)
        self.assertTrue(all(code.startswith("VOX-") for code in ph01_check.EXPECTED_REFUSALS))
        self.assertTrue(all(not code.startswith("V2-") for code in ph01_check.EXPECTED_REFUSALS))


if __name__ == "__main__":
    unittest.main()
