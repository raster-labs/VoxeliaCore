# SPDX-License-Identifier: MIT

import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import post_ph12_d83_core_residency_optimization_check as check


class PostPH12D83CoreResidencyOptimizationCheckTests(unittest.TestCase):
    def copy_governance(self, root: Path) -> None:
        governance = root / "Governance"
        governance.mkdir()
        for relative in (
            check.GOVERNANCE_PATH,
            check.REQUIREMENTS_PATH,
            check.TRACEABILITY_PATH,
        ):
            shutil.copy2(check.ROOT / relative, governance / Path(relative).name)

    def test_current_governance_and_static_witnesses_are_exact(self) -> None:
        self.assertEqual(check.governance_errors(), [])
        self.assertEqual(check.implementation_errors(), [])

    def test_missing_traceability_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.copy_governance(root)
            path = root / check.TRACEABILITY_PATH
            payload = json.loads(path.read_text(encoding="utf-8"))
            payload["tests"][0]["requirements"] = []
            path.write_text(json.dumps(payload), encoding="utf-8")
            self.assertIn(
                "REQ-CORE-D83-RO-001: declared and traced verification differ",
                check.requirements_errors(root),
            )

    def test_implementation_binding_substitution_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.copy_governance(root)
            path = root / check.GOVERNANCE_PATH
            payload = json.loads(path.read_text(encoding="utf-8"))
            payload["implementation"]["commit"] = "0" * 40
            path.write_text(json.dumps(payload), encoding="utf-8")
            self.assertIn(
                "D83 residency optimization implementation binding differs",
                check.governance_errors(root),
            )

    def test_pending_implementation_binding_fails_closed(self) -> None:
        with (
            patch.object(check, "IMPLEMENTATION_COMMIT", "PENDING_IMPLEMENTATION_COMMIT"),
            patch.object(check, "IMPLEMENTATION_TREE", "PENDING_IMPLEMENTATION_TREE"),
        ):
            errors = check.implementation_binding_errors()
        self.assertIn(
            "D83 residency optimization implementation commit is not sealed", errors
        )
        self.assertIn(
            "D83 residency optimization implementation tree is not sealed", errors
        )

    def test_historical_projection_substitution_fails_closed(self) -> None:
        with patch.object(check, "projection_digest", return_value="0" * 64):
            errors = check.historical_errors()
        self.assertIn("D83 residency optimization PA04 base projection differs", errors)
        self.assertIn("D83 residency optimization PA04 HEAD projection differs", errors)

    def test_staging_array_substitution_fails_closed(self) -> None:
        source = (check.ROOT / check.SOURCE_PATH).read_text(encoding="utf-8")
        substituted = source.replace(
            "let byteCount = try checkedByteCount(",
            "var samples = [Float]()\n    samples.reserveCapacity(1)\n"
            "    samples.append(0)\n    let byteCount = try checkedByteCount(",
            1,
        )
        errors = check.residency_source_errors(substituted)
        self.assertTrue(any("staging token remains" in error for error in errors))

    def test_checked_accessor_substitution_fails_closed(self) -> None:
        source = (check.ROOT / check.SOURCE_PATH).read_text(encoding="utf-8")
        substituted = source.replace(
            "try unsafe volume.storage.withUnsafeBytes { source in",
            "_ = try volume.calibratedValue(x: 0, y: 0, z: 0)\n"
            "    try unsafe volume.storage.withUnsafeBytes { source in",
            1,
        )
        self.assertIn(
            "D83 residency optimization retains checked per-voxel accessor overhead",
            check.residency_source_errors(substituted),
        )

    def test_release_test_hook_substitution_fails_closed(self) -> None:
        source = (check.ROOT / check.SOURCE_PATH).read_text(encoding="utf-8")
        substituted = source.replace("#if DEBUG\n    private let", "private let", 1)
        self.assertIn(
            "D83 residency optimization test hook is retained in Release storage",
            check.residency_source_errors(substituted),
        )

    def test_windowed_physical_gate_substitution_fails_closed(self) -> None:
        script = (check.ROOT / "Scripts/test.sh").read_text(encoding="utf-8")
        substituted = script.replace(
            "PostPH12PresentationTargetTests.physicalDirectPresentation",
            "PostPH12PresentationTargetTests.omitted",
            1,
        )
        self.assertTrue(
            any(
                "isolated physical test inventory differs" in error
                for error in check.test_gate_errors(substituted)
            )
        )

    def test_physical_witness_extra_delta_fails_closed(self) -> None:
        relative = check.PHYSICAL_WITNESS_PATHS[0]
        base = check.command(
            check.ROOT, "git", "show", f"{check.BASE_COMMIT}:{relative}"
        ).stdout.decode("utf-8")
        current = (check.ROOT / relative).read_text(encoding="utf-8")
        self.assertEqual(
            check.physical_witness_projection_errors(base, current, relative), []
        )
        self.assertIn(
            f"D83 residency optimization {relative} physical witness projection differs",
            check.physical_witness_projection_errors(
                base, current + "// unauthorized\n", relative
            ),
        )

    def test_physical_witness_missing_ownership_fails_closed(self) -> None:
        relative = check.PHYSICAL_WITNESS_PATHS[1]
        base = check.command(
            check.ROOT, "git", "show", f"{check.BASE_COMMIT}:{relative}"
        ).stdout.decode("utf-8")
        current = (check.ROOT / relative).read_text(encoding="utf-8")
        substituted = current.replace(
            "        window.animationBehavior = .none\n", "", 1
        )
        errors = check.physical_witness_projection_errors(base, substituted, relative)
        self.assertTrue(any("physical witness projection differs" in error for error in errors))
        self.assertTrue(any("window ownership line differs" in error for error in errors))

    def test_zero_match_xunit_proof_omission_fails_closed(self) -> None:
        validator = (check.ROOT / check.XUNIT_VALIDATOR_PATH).read_text(encoding="utf-8")
        tests = (check.ROOT / check.XUNIT_VALIDATOR_TEST_PATH).read_text(encoding="utf-8")
        substituted = tests.replace(
            "test_zero_match_report_fails_closed",
            "zero_match_report_is_not_checked",
            1,
        )
        self.assertTrue(
            any(
                "xUnit validator self-test is absent" in error
                for error in check.xunit_validator_errors(validator, substituted)
            )
        )

    def test_exact_single_case_xunit_substitution_fails_closed(self) -> None:
        validator = (check.ROOT / check.XUNIT_VALIDATOR_PATH).read_text(encoding="utf-8")
        tests = (check.ROOT / check.XUNIT_VALIDATOR_TEST_PATH).read_text(encoding="utf-8")
        substituted = validator.replace(
            '"tests": 1, "errors": 0, "failures": 0, "skipped": 0',
            '"tests": 0, "errors": 0, "failures": 0, "skipped": 0',
            1,
        )
        self.assertTrue(
            any(
                "xUnit validator token is absent" in error
                for error in check.xunit_validator_errors(substituted, tests)
            )
        )

    def test_only_two_swift_witnesses_are_closure_authorized(self) -> None:
        self.assertEqual(
            {path for path in check.CLOSURE_PATHS if path.endswith(".swift")},
            set(check.PHYSICAL_WITNESS_PATHS),
        )
        self.assertIn("Scripts/conformance.sh", check.CLOSURE_PATHS)
        self.assertIn(check.XUNIT_VALIDATOR_PATH, check.CLOSURE_PATHS)
        self.assertIn(check.XUNIT_VALIDATOR_TEST_PATH, check.CLOSURE_PATHS)


if __name__ == "__main__":
    unittest.main()
