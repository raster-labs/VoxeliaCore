#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Negative self-tests for the Core PH-04 conformance rules."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path


TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

import ph04_check  # noqa: E402


class PH04ConformanceSelfTests(unittest.TestCase):
    def test_graph_rejects_rendering_storage_edge_removal(self) -> None:
        graph = {name: list(edges) for name, edges in ph04_check.EXPECTED_GRAPH.items()}
        graph["VoxeliaRendering"].remove("VoxeliaStorage")
        self.assertTrue(ph04_check.graph_policy_errors(graph))

    def test_identifier_contract_rejects_duplicate_and_omission(self) -> None:
        errors = ph04_check.exact_identifier_errors(
            ["PH04-T001", "PH04-T001"], {"PH04-T001", "PH04-T002"}, "test"
        )
        self.assertTrue(any("duplicated" in error for error in errors))
        self.assertTrue(any("differ" in error for error in errors))

    def test_refusal_allocations_are_fresh_and_complete(self) -> None:
        self.assertEqual(len(ph04_check.EXPECTED_REFUSALS), 20)
        self.assertTrue(all(code.startswith("VOX-REN-") for code in ph04_check.EXPECTED_REFUSALS))

    def test_backend_and_medical_names_are_prohibited(self) -> None:
        self.assertIsNotNone(ph04_check.PROHIBITED_RENDERING_TERM.search("Metal backend"))
        self.assertIsNotNone(ph04_check.PROHIBITED_RENDERING_TERM.search("medical preset"))


if __name__ == "__main__":
    unittest.main()
