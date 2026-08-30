# SPDX-License-Identifier: MIT

import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import post_ph12_pa04_interaction_check as check


class PostPH12PA04InteractionCheckTests(unittest.TestCase):
    def test_current_governance_and_implementation_are_exact(self) -> None:
        self.assertEqual(check.conformance_errors(), [])

    def test_missing_verification_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for relative in (check.REQUIREMENTS_PATH, check.TRACEABILITY_PATH):
                target = root / relative
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes((check.ROOT / relative).read_bytes())
            requirement_path = root / check.REQUIREMENTS_PATH
            payload = json.loads(requirement_path.read_text(encoding="utf-8"))
            payload["requirements"][0]["verification"] = []
            requirement_path.write_text(json.dumps(payload), encoding="utf-8")
            self.assertIn(
                "REQ-CORE-PA04-INT-001: declared and traced verification differ",
                check.requirements_errors(root),
            )

    def test_refusal_registry_is_payload_free_and_exact(self) -> None:
        rows = check.load_json(check.REFUSAL_PATH)["entries"]
        self.assertEqual(
            [(row["code"], row["severity"], row["case"]) for row in rows],
            check.REFUSALS,
        )


if __name__ == "__main__":
    unittest.main()
