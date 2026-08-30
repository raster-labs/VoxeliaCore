# SPDX-License-Identifier: MIT

import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import post_ph12_pa04_core_residency_check as check


class PostPH12PA04CoreResidencyCheckTests(unittest.TestCase):
    def copy_governance(self, root: Path) -> None:
        governance = root / "Governance"
        governance.mkdir()
        for name in [
            "POST_PH12_PA04_CORE_RESIDENCY_REQUIREMENTS.json",
            "POST_PH12_PA04_CORE_RESIDENCY_TRACEABILITY.json",
            "POST_PH12_PA04_CORE_RESIDENCY_REFUSAL_REGISTRY.json",
            "POST_PH12_PA04_CORE_RESIDENCY_GOVERNANCE.json",
            "API_OWNERSHIP.json",
        ]:
            shutil.copy2(check.ROOT / "Governance" / name, governance / name)

    def test_current_governance_and_implementation_are_exact(self) -> None:
        self.assertEqual(check.governance_errors(), [])
        self.assertEqual(check.implementation_errors(), [])

    def test_missing_traceability_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.copy_governance(root)
            path = root / "Governance/POST_PH12_PA04_CORE_RESIDENCY_TRACEABILITY.json"
            payload = json.loads(path.read_text(encoding="utf-8"))
            payload["tests"][0]["requirements"] = []
            path.write_text(json.dumps(payload), encoding="utf-8")
            self.assertIn(
                "REQ-CORE-PA04-RS-001: declared and traced verification differ",
                check.requirements_errors(root),
            )

    def test_refusal_substitution_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.copy_governance(root)
            path = root / "Governance/POST_PH12_PA04_CORE_RESIDENCY_REFUSAL_REGISTRY.json"
            payload = json.loads(path.read_text(encoding="utf-8"))
            payload["entries"][0]["code"] = "VOX-MTL-999"
            path.write_text(json.dumps(payload), encoding="utf-8")
            self.assertIn(
                "PA04 governed refusal registry differs",
                check.governance_errors(root),
            )


if __name__ == "__main__":
    unittest.main()
