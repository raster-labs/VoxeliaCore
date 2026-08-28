# SPDX-License-Identifier: MIT

import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import post_ph12_direct_presentation_check as check


class PostPH12DirectPresentationCheckTests(unittest.TestCase):
    def test_current_requirement_traceability_is_exact(self) -> None:
        self.assertEqual(check.requirements_errors(), [])

    def test_missing_verification_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            governance = root / "Governance"
            governance.mkdir()
            for name in [
                "POST_PH12_DIRECT_PRESENTATION_REQUIREMENTS.json",
                "POST_PH12_DIRECT_PRESENTATION_TRACEABILITY.json",
            ]:
                source = check.ROOT / "Governance" / name
                (governance / name).write_bytes(source.read_bytes())
            path = governance / "POST_PH12_DIRECT_PRESENTATION_REQUIREMENTS.json"
            payload = json.loads(path.read_text(encoding="utf-8"))
            payload["requirements"][0]["verification"] = []
            path.write_text(json.dumps(payload), encoding="utf-8")
            self.assertIn(
                "REQ-CORE-POST-PH12-DP-001: declared and traced verification differ",
                check.requirements_errors(root),
            )


if __name__ == "__main__":
    unittest.main()
