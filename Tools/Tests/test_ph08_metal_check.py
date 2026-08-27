#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Negative self-tests for the Core PH-08 Metal conformance rules."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

import ph08_metal_check  # noqa: E402


class PH08MetalConformanceSelfTests(unittest.TestCase):
    def test_artifact_matrix_is_exactly_four_destinations(self) -> None:
        self.assertEqual(set(ph08_metal_check.ARTIFACTS), {"macos", "ios", "tvos", "visionos"})

    def test_refusal_registry_is_contiguous(self) -> None:
        self.assertEqual(
            ph08_metal_check.EXPECTED_REFUSALS,
            {f"VOX-MTL-{number:03d}" for number in range(1, 16)},
        )

    def test_public_contract_is_bounded(self) -> None:
        self.assertEqual(
            ph08_metal_check.PUBLIC_TYPES,
            {
                "MetalContractError", "MetalRefusalRegistry", "MetalShaderArtifactManifest",
                "MetalShaderAuthority", "MetalExecutionObservation", "MetalVolumeExecutor",
            },
        )


if __name__ == "__main__":
    unittest.main()
