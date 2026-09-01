# SPDX-License-Identifier: MIT

import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import post_ph12_wlvoi_padding_check as check


class PostPH12WLVOIPaddingCheckTests(unittest.TestCase):
    def sources(self) -> dict[str, str]:
        return {
            relative: (check.ROOT / relative).read_text(encoding="utf-8")
            for relative in check.PRODUCTION_FILES
        }

    def test_current_static_contract_is_exact(self) -> None:
        self.assertEqual(check.governance_errors(), [])
        self.assertEqual(check.base_and_predecessor_errors(), [])
        self.assertEqual(check.source_errors(), [])
        self.assertEqual(check.artifact_errors(), [])
        self.assertEqual(check.witness_errors(), [])
        self.assertEqual(check.inventory_errors(), [])
        self.assertEqual(check.script_errors(), [])

    def test_governance_mutation_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for relative in check.GOVERNANCE_FILES:
                destination = root / relative
                destination.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(check.ROOT / relative, destination)
            path = root / "Governance/POST_PH12_WLVOI_PADDING_REQUIREMENTS.json"
            payload = json.loads(path.read_text(encoding="utf-8"))
            payload["requirements"][0]["statement"] = "weakened"
            path.write_text(json.dumps(payload), encoding="utf-8")
            self.assertTrue(
                any("governance record differs" in error for error in check.governance_errors(root))
            )

    def test_sentinel_and_positive_weight_mutations_fail_closed(self) -> None:
        sources = self.sources()
        encoding = "Sources/VoxeliaMetal/MetalScalarSampleEncoding.swift"
        sources[encoding] = sources[encoding].replace("0x7FC0_05ED", "0x7FC0_0000", 1)
        shader = "Shaders/VoxeliaVolume.metal"
        sources[shader] = sources[shader].replace("if (weight <= 0.0f)", "if (weight < 0.0f)", 1)
        errors = check.source_contract_errors(sources)
        self.assertTrue(any("source token is missing" in error for error in errors))

    def test_opacity_and_normalization_mutations_fail_closed(self) -> None:
        sources = self.sources()
        reference = "Sources/VoxeliaCPU/ReferenceVolumeRenderer.swift"
        sources[reference] = sources[reference].replace(
            "opacity: classified.opacity * sample.coverage",
            "opacity: classified.opacity",
            1,
        )
        sampler = "Sources/VoxeliaCPU/TrilinearVolumeSampler.swift"
        sources[sampler] = sources[sampler].replace(
            "value: sum / includedWeight",
            "value: sum",
            1,
        )
        errors = check.source_contract_errors(sources)
        self.assertGreaterEqual(sum("source token is missing" in error for error in errors), 2)

    def test_second_resident_allocation_mutation_fails_closed(self) -> None:
        sources = self.sources()
        residency = "Sources/VoxeliaMetal/MetalVolumeResidency.swift"
        marker = "let trackedBuffer = MetalResidentBufferBox("
        sources[residency] = sources[residency].replace(
            marker,
            "_ = device.makeBuffer(length: byteCount)\n    " + marker,
            1,
        )
        self.assertTrue(
            any(
                "resident allocation topology differs" in error
                for error in check.source_contract_errors(sources)
            )
        )

    def test_inventory_substitution_fails_closed(self) -> None:
        substituted = set(check.EXPECTED_INVENTORY)
        substituted.remove(("M", "Shaders/VoxeliaVolume.metal"))
        substituted.add(("A", "Sources/VoxeliaMetal/UnauthorizedMask.swift"))
        with patch.object(check, "effective_inventory", return_value=(substituted, [])):
            errors = check.inventory_errors()
        self.assertTrue(any("inventory missing" in error for error in errors))
        self.assertTrue(any("inventory unexpected" in error for error in errors))

    def test_predecessor_replay_is_exact_and_disposable(self) -> None:
        checker = Path(check.__file__).read_text(encoding="utf-8")
        for token in (
            'TemporaryDirectory(prefix="voxelia-wlvoi-padding-predecessor-")',
            '"--no-local", "--no-checkout"',
            '"checkout", "--quiet", "--detach", BASE_COMMIT',
            '"Tools/post_ph12_wlvoi_core_check.py", "conformance"',
        ):
            self.assertIn(token, checker)


if __name__ == "__main__":
    unittest.main()
