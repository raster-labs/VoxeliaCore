#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Negative self-tests for the Core PH-03 conformance rules."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path


TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

import ph03_check  # noqa: E402


class PH03ConformanceSelfTests(unittest.TestCase):
    def test_graph_rejects_cpu_core_edge_removal(self) -> None:
        graph = {name: list(edges) for name, edges in ph03_check.EXPECTED_GRAPH.items()}
        graph["VoxeliaCPU"].remove("VoxeliaCore")
        self.assertTrue(ph03_check.graph_policy_errors(graph))

    def test_identifier_contract_rejects_duplicate_and_omission(self) -> None:
        errors = ph03_check.exact_identifier_errors(
            ["PH03-T001", "PH03-T001"], {"PH03-T001", "PH03-T002"}, "test"
        )
        self.assertTrue(any("duplicated" in error for error in errors))
        self.assertTrue(any("differ" in error for error in errors))

    def test_refusal_allocations_are_fresh_and_complete(self) -> None:
        self.assertEqual(len(ph03_check.EXPECTED_REFUSALS), 20)
        self.assertTrue(all(code.startswith(("VOX-GEO-", "VOX-CPU-")) for code in ph03_check.EXPECTED_REFUSALS))


if __name__ == "__main__":
    unittest.main()
