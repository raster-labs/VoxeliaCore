#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Negative self-tests for the Core PH-07 conformance rules."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

import ph07_check  # noqa: E402


class PH07ConformanceSelfTests(unittest.TestCase):
    def valid_source(self) -> str:
        names = "\n".join(
            f"public struct {name} {{}}" for name in sorted(ph07_check.PRESENTATION_PUBLIC_TYPES)
        )
        return (
            "// SPDX-License-Identifier: MIT\n"
            "#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))\n#endif\n"
            "#if !arch(arm64)\n#endif\nimport VoxeliaCore\nimport VoxeliaExecution\n"
            f"{names}\ncase belowFloor\ncase superseded\nrecordPresented "
            "minimumPresentedFrameCount = 17 presentedInstant refreshMultipleHistogram"
        )

    def test_backend_imports_are_prohibited(self) -> None:
        self.assertIn("Metal", ph07_check.PROHIBITED_IMPORTS)
        self.assertIn("QuartzCore", ph07_check.PROHIBITED_IMPORTS)

    def test_public_verdict_is_prohibited(self) -> None:
        self.assertIsNotNone(ph07_check.PROHIBITED_PUBLIC_VERDICT.search("public enum CadenceVerdict"))

    def test_traps_and_wrapping_are_prohibited(self) -> None:
        self.assertIsNotNone(ph07_check.PROHIBITED_OPERATION.search("try! value"))
        self.assertIsNotNone(ph07_check.PROHIBITED_OPERATION.search("a &+ b"))

    def test_required_actual_callback_contract_is_enforced(self) -> None:
        errors = ph07_check.presentation_source_errors(
            self.valid_source().replace("recordPresented", "recordScheduled")
        )
        self.assertTrue(any("recordPresented" in error for error in errors))

    def test_public_type_drift_is_rejected(self) -> None:
        errors = ph07_check.presentation_source_errors(
            self.valid_source() + "\npublic struct Surprise {}\n"
        )
        self.assertTrue(any("public type set" in error for error in errors))

    def test_refusal_allocation_is_fresh_and_contiguous(self) -> None:
        self.assertEqual(
            ph07_check.EXPECTED_REFUSALS,
            {f"VOX-REN-{number:03d}" for number in range(32, 42)},
        )


if __name__ == "__main__":
    unittest.main()
