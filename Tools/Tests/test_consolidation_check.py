#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Successor gate detects owner leakage and rejects missing admission guards."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from consolidation_check import operator_errors


class ConsolidationBoundaryTests(unittest.TestCase):
    def setUp(self):
        self.source = (
            Path(__file__).resolve().parents[2]
            / "Sources/VoxeliaImaging/ScalarVolumeAreaReduction.swift"
        ).read_text()

    def test_operator_remains_domain_neutral(self):
        self.assertEqual(operator_errors(self.source), [])
        for module in ("DICOMAdapter", "VoxeliaMedical", "OneRender", "OneRenderV2", "AppKit"):
            with self.subTest(module=module):
                self.assertTrue(operator_errors(self.source + "\nimport " + module + "\n"))

    def test_missing_admission_control_refuses(self):
        for token in ("Task.checkCancellation()", "multipliedReportingOverflow"):
            with self.subTest(token=token):
                self.assertTrue(operator_errors(self.source.replace(token, "removed")))


if __name__ == "__main__":
    unittest.main()
