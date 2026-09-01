# SPDX-License-Identifier: MIT

import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import post_ph12_wlvoi_core_check as check


class PostPH12WLVOICoreCheckTests(unittest.TestCase):
    def test_current_static_contract_is_exact(self) -> None:
        self.assertEqual(check.governance_errors(), [])
        self.assertEqual(check.base_and_history_errors(), [])
        self.assertEqual(check.source_errors(), [])
        self.assertEqual(check.witness_errors(), [])
        self.assertEqual(check.inventory_errors(), [])
        self.assertEqual(check.script_errors(), [])

    def test_requirement_mutation_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for relative in check.GOVERNANCE_FILES:
                destination = root / relative
                destination.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(check.ROOT / relative, destination)
            shutil.copy2(check.ROOT / "AGENTS.md", root / "AGENTS.md")
            path = root / "Governance/POST_PH12_WLVOI_CORE_REQUIREMENTS.json"
            payload = json.loads(path.read_text(encoding="utf-8"))
            payload["requirements"][0]["statement"] = "weakened"
            path.write_text(json.dumps(payload), encoding="utf-8")
            self.assertTrue(
                any("governance record differs" in error for error in check.governance_errors(root))
            )

    def test_formula_mutation_fails_closed(self) -> None:
        sources = {
            relative: (check.ROOT / relative).read_text(encoding="utf-8")
            for relative in check.SOURCE_FILES
        }
        display_path = "Sources/VoxeliaRendering/ScalarDisplayMapping.swift"
        sources[display_path] = sources[display_path].replace(
            "centre - 0.5 - (width - 1) / 2",
            "centre - (width - 1) / 2",
            1,
        )
        self.assertTrue(
            any("display mapping token is missing" in error for error in check.source_contract_errors(sources))
        )

    def test_material_conflation_and_actor_mutations_fail_closed(self) -> None:
        sources = {
            relative: (check.ROOT / relative).read_text(encoding="utf-8")
            for relative in check.SOURCE_FILES
        }
        composite_path = "Sources/VoxeliaRendering/ScalarPresentationMapping.swift"
        sources[composite_path] = sources[composite_path].replace(
            "public let materialMapping: RenderMaterialMapping?",
            "public let materialMapping: ScalarDisplayMapping?",
            1,
        )
        authority_path = "Sources/VoxeliaRendering/ScalarPresentationAuthority.swift"
        sources[authority_path] = sources[authority_path].replace(
            "generation: current.generation.advanced()",
            "generation: current.generation",
            1,
        )
        errors = check.source_contract_errors(sources)
        self.assertTrue(any("composite mapping token is missing" in error for error in errors))
        self.assertTrue(any("presentation authority token is missing" in error for error in errors))

    def test_domain_specific_source_vocabulary_fails_closed(self) -> None:
        sources = {
            relative: (check.ROOT / relative).read_text(encoding="utf-8")
            for relative in check.SOURCE_FILES
        }
        path = "Sources/VoxeliaRendering/ScalarPresentationMapping.swift"
        sources[path] += "// DICOM Bone preset\n"
        self.assertTrue(
            any("domain-specific source token" in error for error in check.source_contract_errors(sources))
        )

    def test_inventory_substitution_fails_closed(self) -> None:
        substituted = set(check.EXPECTED_INVENTORY)
        substituted.remove(("A", "Sources/VoxeliaRendering/ScalarDisplayMapping.swift"))
        substituted.add(("A", "Sources/VoxeliaRendering/Unauthorized.swift"))
        with patch.object(check, "effective_inventory", return_value=(substituted, [])):
            errors = check.inventory_errors()
        self.assertTrue(any("inventory missing" in error for error in errors))
        self.assertTrue(any("inventory unexpected" in error for error in errors))

    def test_historical_replay_is_exact_and_disposable(self) -> None:
        checker = Path(check.__file__).read_text(encoding="utf-8")
        for token in (
            'TemporaryDirectory(prefix="voxelia-wlvoi-d87-replay-")',
            '"--no-local"',
            '"--no-checkout"',
            '"checkout", "--quiet", "--detach", D87_COMMIT',
            '"./Scripts/conformance.sh"',
        ):
            self.assertIn(token, checker)


if __name__ == "__main__":
    unittest.main()
