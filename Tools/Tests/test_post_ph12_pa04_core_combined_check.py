# SPDX-License-Identifier: MIT

import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import post_ph12_pa04_core_combined_check as check


class PostPH12PA04CoreCombinedCheckTests(unittest.TestCase):
    def copy_governance(self, root: Path) -> None:
        governance = root / "Governance"
        governance.mkdir()
        for relative in (
            check.GOVERNANCE_PATH,
            check.REQUIREMENTS_PATH,
            check.TRACEABILITY_PATH,
        ):
            name = Path(relative).name
            shutil.copy2(check.ROOT / relative, governance / name)

    def test_current_governance_and_composition_are_exact(self) -> None:
        self.assertEqual(check.conformance_errors(), [])

    def test_missing_traceability_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.copy_governance(root)
            path = root / check.TRACEABILITY_PATH
            payload = json.loads(path.read_text(encoding="utf-8"))
            payload["tests"][0]["requirements"] = []
            path.write_text(json.dumps(payload), encoding="utf-8")
            self.assertIn(
                "REQ-CORE-PA04-COM-001: declared and traced verification differ",
                check.requirements_errors(root),
            )

    def test_source_union_substitution_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.copy_governance(root)
            path = root / check.GOVERNANCE_PATH
            payload = json.loads(path.read_text(encoding="utf-8"))
            payload["sourceUnion"]["commit"] = check.INTERACTION_SEAL_COMMIT
            path.write_text(json.dumps(payload), encoding="utf-8")
            self.assertIn(
                "PA04 combined governance binding differs: sourceUnion",
                check.governance_errors(root),
            )

    def test_residency_projection_is_clone_independent(self) -> None:
        with patch.object(check, "RESIDENCY_COMMIT", "0" * 40):
            self.assertEqual(check.commit_errors(), [])
            self.assertEqual(check.preserved_projection_errors(), [])


if __name__ == "__main__":
    unittest.main()
