#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Negative self-tests for the Core PH-05 conformance rules."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path


TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

import ph05_check  # noqa: E402


class PH05ConformanceSelfTests(unittest.TestCase):
    def test_graph_rejects_execution_rendering_cycle(self) -> None:
        graph = {name: list(edges) for name, edges in ph05_check.EXPECTED_GRAPH.items()}
        graph["VoxeliaExecution"].append("VoxeliaRendering")
        self.assertTrue(ph05_check.graph_policy_errors(graph))

    def test_graph_requires_direct_rendering_execution_binding(self) -> None:
        graph = {name: list(edges) for name, edges in ph05_check.EXPECTED_GRAPH.items()}
        graph["VoxeliaRendering"].remove("VoxeliaExecution")
        self.assertTrue(ph05_check.graph_policy_errors(graph))

    def test_identifier_contract_rejects_duplicates(self) -> None:
        errors = ph05_check.exact_identifier_errors(
            ["PH05-T001", "PH05-T001"], {"PH05-T001", "PH05-T002"}, "test"
        )
        self.assertTrue(any("duplicated" in error for error in errors))

    def test_runtime_and_domain_terms_are_prohibited(self) -> None:
        self.assertIsNotNone(ph05_check.PROHIBITED_EXECUTION_TERM.search("Task timer"))
        self.assertIsNotNone(ph05_check.PROHIBITED_EXECUTION_TERM.search("medical backend"))

    def test_refusal_allocations_are_fresh_and_complete(self) -> None:
        self.assertEqual(len(ph05_check.EXPECTED_REFUSALS), 9)
        self.assertIn("VOX-EXE-001", ph05_check.EXPECTED_REFUSALS)


if __name__ == "__main__":
    unittest.main()
