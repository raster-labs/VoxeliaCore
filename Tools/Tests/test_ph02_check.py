#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Negative self-tests for the Core PH-02 conformance rules."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path


TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

import ph02_check  # noqa: E402


class PH02ConformanceSelfTests(unittest.TestCase):
    def test_graph_rejects_missing_direct_imaging_edge(self) -> None:
        graph = {name: list(edges) for name, edges in ph02_check.EXPECTED_GRAPH.items()}
        graph["VoxeliaImaging"].remove("VoxeliaSpatial")
        errors = ph02_check.graph_policy_errors(graph)
        self.assertTrue(any("PH02-T014" in error for error in errors))

    def test_identifier_contract_rejects_duplicate_and_omission(self) -> None:
        errors = ph02_check.exact_identifier_errors(
            ["PH02-T001", "PH02-T001"], {"PH02-T001", "PH02-T002"}, "test"
        )
        self.assertTrue(any("duplicated" in error for error in errors))
        self.assertTrue(any("differ" in error for error in errors))

    def test_refusal_allocations_are_fresh_and_complete(self) -> None:
        self.assertEqual(len(ph02_check.EXPECTED_REFUSALS), 15)
        self.assertTrue(all(code.startswith(("VOX-STO-", "VOX-IMG-")) for code in ph02_check.EXPECTED_REFUSALS))
        self.assertTrue(all(not code.startswith("V2-") for code in ph02_check.EXPECTED_REFUSALS))


if __name__ == "__main__":
    unittest.main()
