#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Negative self-tests for the Core PH-00 conformance rules."""

from __future__ import annotations

import copy
import sys
import unittest
from pathlib import Path


TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

import ph00_check  # noqa: E402


class PH00ConformanceSelfTests(unittest.TestCase):
    def test_ph00_t001_rejects_injected_core_edge(self) -> None:
        graph = {name: list(dependencies) for name, dependencies in ph00_check.EXPECTED_GRAPH.items()}
        graph["VoxeliaSpatial"] = ["VoxeliaCore"]
        errors = ph00_check.graph_policy_errors(graph)
        self.assertTrue(any("PH00-T001" in error for error in errors))

    def test_ph00_t002_rejects_public_declaration(self) -> None:
        source = "// SPDX-License-Identifier: MIT\npublic struct LeakedContract {}\n"
        errors = ph00_check.source_policy_errors(source, "Injected.swift")
        self.assertTrue(any("PH00-T002" in error for error in errors))

    def test_ph00_t002_rejects_prohibited_import(self) -> None:
        source = "// SPDX-License-Identifier: MIT\nimport SwiftUI\n"
        errors = ph00_check.source_policy_errors(source, "Injected.swift")
        self.assertTrue(any("prohibited imports" in error for error in errors))

    def test_ph00_t005_rejects_divergent_agent_instructions(self) -> None:
        errors = ph00_check.agent_instruction_errors(["AGENTS.md", "Sources/AGENTS.md"])
        self.assertTrue(any("PH00-T005" in error for error in errors))

    def test_ph00_t015_rejects_patient_identifier_fixture(self) -> None:
        errors = ph00_check.sensitive_fixture_errors(
            {"Tests/Fixtures/injected.json": '{"PatientName":"Example^Person"}'}
        )
        self.assertTrue(any("PH00-T015" in error for error in errors))

    def test_ph00_t015_rejects_imaging_data_path(self) -> None:
        errors = ph00_check.sensitive_fixture_errors({"Tests/Fixtures/injected.dcm": ""})
        self.assertTrue(any("PH00-T015" in error for error in errors))

    def test_ph00_t017_rejects_validation_dependency(self) -> None:
        graph = {name: list(dependencies) for name, dependencies in ph00_check.EXPECTED_GRAPH.items()}
        graph["VoxeliaCore"].append("VoxeliaValidation")
        errors = ph00_check.graph_policy_errors(graph)
        self.assertTrue(any("PH00-T017" in error for error in errors))

    def test_ph00_t019_rejects_x86_or_missing_platform(self) -> None:
        platforms = dict(ph00_check.EXPECTED_PLATFORMS)
        platforms.pop("visionos")
        errors = ph00_check.platform_policy_errors(platforms, arm64_required=False)
        self.assertGreaterEqual(sum("PH00-T019" in error for error in errors), 2)

    def test_ph00_t020_rejects_conflicting_authority(self) -> None:
        cards = copy.deepcopy(self._valid_cards())
        cards.append(copy.deepcopy(cards[0]))
        errors = ph00_check.ownership_card_errors(cards)
        self.assertTrue(any("PH00-T020" in error for error in errors))

    def test_ph00_t024_rejects_runtime_shader_compilation(self) -> None:
        cards = self._valid_cards()
        shader = next(card for card in cards if card["authorityId"] == "RENDER-AUTH-SHADERS")
        shader["runtimeSourceCompilationPermittedInAcceptedRelease"] = True
        shader["authoritativeArtifactIdentityCount"] = 2
        errors = ph00_check.ownership_card_errors(cards)
        self.assertGreaterEqual(sum("PH00-T024" in error for error in errors), 2)

    @staticmethod
    def _valid_cards() -> list[dict[str, object]]:
        cards: list[dict[str, object]] = []
        for authority_id in sorted(ph00_check.REQUIRED_AUTHORITY_IDS):
            card: dict[str, object] = {
                "authorityId": authority_id,
                "contractOwner": "VoxeliaCore",
            }
            if authority_id == "RENDER-AUTH-SHADERS":
                card["runtimeSourceCompilationPermittedInAcceptedRelease"] = False
                card["authoritativeArtifactIdentityCount"] = 1
            cards.append(card)
        return cards


if __name__ == "__main__":
    unittest.main()
