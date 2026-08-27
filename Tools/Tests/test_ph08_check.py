#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Negative self-tests for the Core PH-08 conformance rules."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

import ph08_check  # noqa: E402


class PH08ConformanceSelfTests(unittest.TestCase):
    def valid_resource_source(self) -> str:
        names = "\n".join(
            f"public struct {name} {{}}" for name in sorted(ph08_check.RESOURCE_PUBLIC_TYPES)
            if name != "BoundedResourceLedger"
        )
        return (
            "// SPDX-License-Identifier: MIT\nimport VoxeliaCore\n"
            "#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))\n#endif\n"
            "#if !arch(arm64)\n#endif\n"
            f"{names}\npublic actor BoundedResourceLedger {{}}\n"
            "addingReportingOverflow multipliedReportingOverflow actor BoundedResourceLedger "
            "resourceBudgetExceeded active.removeValue"
        )

    def test_backend_imports_are_prohibited(self) -> None:
        self.assertIn("Metal", ph08_check.PROHIBITED_IMPORTS)
        self.assertIn("QuartzCore", ph08_check.PROHIBITED_IMPORTS)

    def test_public_verdict_and_device_provenance_are_prohibited(self) -> None:
        self.assertIsNotNone(ph08_check.PROHIBITED_PUBLIC_VERDICT.search("public enum PerformanceVerdict"))
        self.assertIsNotNone(ph08_check.PROHIBITED_PUBLIC_VERDICT.search("public struct DeviceProvenance"))

    def test_traps_and_wrapping_are_prohibited(self) -> None:
        self.assertIsNotNone(ph08_check.PROHIBITED_OPERATION.search("try! value"))
        self.assertIsNotNone(ph08_check.PROHIBITED_OPERATION.search("a &+ b"))

    def test_public_type_drift_is_rejected(self) -> None:
        errors = ph08_check.governed_source_errors(
            "ResourceLedger.swift", self.valid_resource_source() + "\npublic struct Surprise {}\n",
            {"VoxeliaCore"}, ph08_check.RESOURCE_PUBLIC_TYPES,
            ("addingReportingOverflow", "multipliedReportingOverflow", "actor BoundedResourceLedger",
             "resourceBudgetExceeded", "active.removeValue"),
        )
        self.assertTrue(any("public type set" in error for error in errors))

    def test_exact_accounting_contract_is_enforced(self) -> None:
        errors = ph08_check.governed_source_errors(
            "ResourceLedger.swift", self.valid_resource_source().replace("addingReportingOverflow", "adding"),
            {"VoxeliaCore"}, ph08_check.RESOURCE_PUBLIC_TYPES,
            ("addingReportingOverflow", "multipliedReportingOverflow", "actor BoundedResourceLedger",
             "resourceBudgetExceeded", "active.removeValue"),
        )
        self.assertTrue(any("addingReportingOverflow" in error for error in errors))

    def test_refusal_allocations_are_fresh_and_contiguous(self) -> None:
        self.assertEqual(ph08_check.EXPECTED_STORAGE_REFUSALS, {f"VOX-STO-{n:03d}" for n in range(4, 13)})
        self.assertEqual(ph08_check.EXPECTED_RENDERING_REFUSALS, {f"VOX-REN-{n:03d}" for n in range(42, 46)})


if __name__ == "__main__":
    unittest.main()
