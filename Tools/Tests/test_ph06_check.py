#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Negative self-tests for the Core PH-06 conformance rules."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path


TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

import ph06_check  # noqa: E402


class PH06ConformanceSelfTests(unittest.TestCase):
    def valid_policy_source(self) -> str:
        names = "\n".join(f"public struct {name} {{}}" for name in sorted(
            ph06_check.POLICY_PUBLIC_TYPES
        ))
        return (
            "// SPDX-License-Identifier: MIT\n"
            "#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))\n#endif\n"
            "#if !arch(arm64)\n#endif\nimport VoxeliaCore\n"
            f"{names}\nmultipliedFullWidth promotionEvidenceCount frozenBudget "
            "recordInteractive recordSettled policyCommitmentMismatch"
        )

    def test_policy_terms_reject_product_specific_ownership(self) -> None:
        self.assertIsNotNone(ph06_check.PROHIBITED_POLICY_TERM.search("gesture cadence"))
        self.assertIsNotNone(ph06_check.PROHIBITED_POLICY_TERM.search("Medical backend"))

    def test_policy_operations_reject_traps_and_wrapping(self) -> None:
        self.assertIsNotNone(ph06_check.PROHIBITED_POLICY_OPERATION.search("try! value"))
        self.assertIsNotNone(ph06_check.PROHIBITED_POLICY_OPERATION.search("a &+ b"))

    def test_policy_source_requires_full_width_arithmetic(self) -> None:
        text = self.valid_policy_source().replace("multipliedFullWidth", "ordinaryProduct")
        self.assertTrue(any("multipliedFullWidth" in error
                            for error in ph06_check.policy_source_errors(text)))

    def test_policy_source_rejects_public_type_drift(self) -> None:
        text = self.valid_policy_source() + "\npublic struct Surprise {}\n"
        self.assertTrue(any("public type set" in error
                            for error in ph06_check.policy_source_errors(text)))

    def test_identifier_contract_rejects_duplicates(self) -> None:
        errors = ph06_check.exact_identifier_errors(
            ["PH06-T001", "PH06-T001"], {"PH06-T001", "PH06-T002"}, "test"
        )
        self.assertTrue(any("duplicated" in error for error in errors))

    def test_refusal_allocation_is_fresh_and_contiguous(self) -> None:
        self.assertEqual(
            ph06_check.EXPECTED_REFUSALS,
            {f"VOX-REN-{number:03d}" for number in range(23, 32)},
        )


if __name__ == "__main__":
    unittest.main()
