#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Negative self-tests for PH-09 consolidated Core checks."""

from __future__ import annotations

import sys
import tempfile
import unittest
from pathlib import Path

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

import ph09_check  # noqa: E402


class PH09ConformanceSelfTests(unittest.TestCase):
    def test_public_freeze_is_exact(self) -> None:
        inventory = ph09_check.source_inventory()
        self.assertEqual(inventory["sourceFileCount"], 48)
        self.assertEqual(inventory["publicDeclarationCount"], 127)
        self.assertEqual(inventory["publicDeclarationsByTarget"], ph09_check.EXPECTED_PUBLIC_BY_TARGET)

    def test_source_drift_is_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = root / "Sources/VoxeliaCore/Changed.swift"
            source.parent.mkdir(parents=True)
            source.write_text("public struct Changed {}\n", encoding="utf-8")
            self.assertNotEqual(
                ph09_check.source_inventory(root)["sourceManifestSha256"],
                ph09_check.EXPECTED_SOURCE_MANIFEST_SHA256,
            )

    def test_phase_identifier_sets_are_closed(self) -> None:
        self.assertEqual(ph09_check.EXPECTED_REQUIREMENTS, {f"REQ-CORE-PH09-{n:03d}" for n in range(1, 9)})
        self.assertEqual(ph09_check.EXPECTED_TESTS, {f"PH09-T{n:03d}" for n in range(1, 14)})

    def test_consolidated_counts_are_pinned(self) -> None:
        self.assertEqual(ph09_check.EXPECTED_PRIOR_REQUIREMENT_COUNT, 86)
        self.assertEqual(ph09_check.EXPECTED_PRIOR_TEST_COUNT, 159)
        self.assertEqual(ph09_check.EXPECTED_REFUSAL_COUNT, 127)


if __name__ == "__main__":
    unittest.main()
