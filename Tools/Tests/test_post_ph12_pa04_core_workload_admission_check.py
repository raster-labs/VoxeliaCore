# SPDX-License-Identifier: MIT

import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import post_ph12_pa04_core_workload_admission_check as check


class PostPH12PA04CoreWorkloadAdmissionCheckTests(unittest.TestCase):
    def copy_governance(self, root: Path) -> None:
        governance = root / "Governance"
        governance.mkdir()
        for relative in (
            check.GOVERNANCE_PATH,
            check.OWNERSHIP_PATH,
            check.REFUSAL_PATH,
            check.REQUIREMENTS_PATH,
            check.TRACEABILITY_PATH,
        ):
            shutil.copy2(check.ROOT / relative, governance / Path(relative).name)

    def test_current_governance_and_implementation_are_exact(self) -> None:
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
                "REQ-CORE-PA04-WA-001: declared and traced verification differ",
                check.requirements_errors(root),
            )

    def test_refusal_substitution_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.copy_governance(root)
            path = root / check.REFUSAL_PATH
            payload = json.loads(path.read_text(encoding="utf-8"))
            payload["newEntries"][0]["code"] = "VOX-MTL-999"
            path.write_text(json.dumps(payload), encoding="utf-8")
            self.assertIn(
                "PA04 workload-admission new refusal differs",
                check.governance_errors(root),
            )

    def test_historical_projection_substitution_fails_closed(self) -> None:
        with patch.object(check, "projection_digest", return_value="0" * 64):
            self.assertIn(
                "PA04 combined historical source projection differs",
                check.historical_errors(),
            )


if __name__ == "__main__":
    unittest.main()
