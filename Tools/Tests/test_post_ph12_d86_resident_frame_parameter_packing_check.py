# SPDX-License-Identifier: MIT

import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import post_ph12_d86_resident_frame_parameter_packing_check as check


class PostPH12D86ResidentFrameParameterPackingCheckTests(unittest.TestCase):
    def copy_governance(self, root: Path) -> None:
        governance = root / "Governance"
        governance.mkdir()
        for relative in (
            check.GOVERNANCE_PATH,
            check.REQUIREMENTS_PATH,
            check.TRACEABILITY_PATH,
        ):
            shutil.copy2(check.ROOT / relative, governance / Path(relative).name)

    def test_current_governance_bindings_and_static_witnesses_are_exact(self) -> None:
        self.assertEqual(check.governance_errors(), [])
        self.assertEqual(check.implementation_binding_errors(), [])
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
                "REQ-CORE-D86-RFPP-001: declared and traced verification differ",
                check.requirements_errors(root),
            )

    def test_governance_payload_semantics_fail_closed(self) -> None:
        mutations = (
            (check.REQUIREMENTS_PATH, "schemaVersion", "0.0.0"),
            (check.REQUIREMENTS_PATH, "requirements", []),
            (check.TRACEABILITY_PATH, "recordType", "substituted"),
            (check.TRACEABILITY_PATH, "tests", []),
            (check.GOVERNANCE_PATH, "excluded", []),
            (check.GOVERNANCE_PATH, "repository", "substituted/repository"),
        )
        for relative, key, value in mutations:
            with self.subTest(path=relative, key=key):
                with tempfile.TemporaryDirectory() as directory:
                    root = Path(directory)
                    self.copy_governance(root)
                    path = root / relative
                    payload = json.loads(path.read_text(encoding="utf-8"))
                    payload[key] = value
                    path.write_text(json.dumps(payload), encoding="utf-8")
                    self.assertNotEqual(check.governance_errors(root), [])

    def test_requirement_and_trace_descriptions_are_exact(self) -> None:
        mutations = (
            (check.REQUIREMENTS_PATH, "requirements", "statement"),
            (check.TRACEABILITY_PATH, "tests", "test"),
        )
        for relative, collection, field in mutations:
            with self.subTest(path=relative, field=field):
                with tempfile.TemporaryDirectory() as directory:
                    root = Path(directory)
                    self.copy_governance(root)
                    path = root / relative
                    payload = json.loads(path.read_text(encoding="utf-8"))
                    payload[collection][0][field] = "weakened"
                    path.write_text(json.dumps(payload), encoding="utf-8")
                    self.assertNotEqual(check.governance_errors(root), [])

    def test_implementation_binding_substitution_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.copy_governance(root)
            path = root / check.GOVERNANCE_PATH
            payload = json.loads(path.read_text(encoding="utf-8"))
            payload["implementation"]["commit"] = "0" * 40
            path.write_text(json.dumps(payload), encoding="utf-8")
            self.assertIn(
                "D86 parameter packing implementation binding differs",
                check.governance_errors(root),
            )

    def test_closure_inventory_substitution_fails_closed(self) -> None:
        substituted = set(check.EXPECTED_CLOSURE_INVENTORY)
        substituted.remove(("M", "Scripts/test.sh"))
        substituted.add(("M", "Sources/VoxeliaMetal/Unauthorized.swift"))
        with patch.object(
            check,
            "effective_closure_inventory",
            return_value=(substituted, []),
        ):
            errors = check.closure_inventory_errors()
        self.assertTrue(any("closure inventory missing" in error for error in errors))
        self.assertTrue(any("closure inventory unexpected" in error for error in errors))

    def test_split_parameter_model_substitution_fails_closed(self) -> None:
        source = (check.ROOT / check.SOURCE_PATH).read_text(encoding="utf-8")
        substituted = source.replace(
            "(shape.parameterLayout.byteCount, .storageModeShared)",
            "(shape.controlRowCount, .storageModeShared)",
            1,
        )
        errors = check.source_errors(substituted)
        self.assertTrue(any("two-allocation preflight" in error for error in errors))
        self.assertTrue(any("independent parameter model remains" in error for error in errors))

    def test_allocation_count_substitution_fails_closed(self) -> None:
        source = (check.ROOT / check.SOURCE_PATH).read_text(encoding="utf-8")
        substituted = source.replace("allocationCount: 2", "allocationCount: 4", 1)
        errors = check.source_errors(substituted)
        self.assertTrue(any("two-MTLBuffer object factory" in error for error in errors))
        self.assertTrue(any("legacy four-object lifetime remains" in error for error in errors))

    def test_parameter_alignment_substitution_fails_closed(self) -> None:
        source = (check.ROOT / check.SOURCE_PATH).read_text(encoding="utf-8")
        substituted = source.replace("let alignment = 256", "let alignment = 16", 1)
        self.assertTrue(
            any("checked aligned layout" in error for error in check.source_errors(substituted))
        )

    def test_checked_copy_bound_substitution_fails_closed(self) -> None:
        source = (check.ROOT / check.SOURCE_PATH).read_text(encoding="utf-8")
        substituted = source.replace("endOffset <= buffer.length", "endOffset > 0", 1)
        self.assertTrue(
            any("checked parameter copy" in error for error in check.source_errors(substituted))
        )

    def test_physical_allocation_witness_substitution_fails_closed(self) -> None:
        tests = (check.ROOT / check.TEST_PATH).read_text(encoding="utf-8")
        substituted = tests.replace(
            "witness.liveAllocationCount == 2",
            "witness.liveAllocationCount == 4",
            1,
        )
        self.assertTrue(
            any("test witness is absent" in error for error in check.test_witness_errors(substituted))
        )

    def test_public_declaration_substitution_fails_closed(self) -> None:
        delta = "diff --git a/a b/a\n@@ -1,0 +2 @@\n+public func leakedD86API() {}\n"
        self.assertIn(
            "D86 parameter packing public declaration delta is present",
            check.public_api_delta_errors(delta),
        )

    def test_historical_checker_substitution_fails_closed(self) -> None:
        self.assertEqual(
            check.historical_file_projection_errors(b"sealed\n", b"sealed\n", "checker"),
            [],
        )
        self.assertIn(
            "D86 parameter packing historical checker file differs",
            check.historical_file_projection_errors(
                b"sealed\n", b"substituted\n", "checker"
            ),
        )

    def test_superseded_witness_projection_rejects_assertion_rewrite(self) -> None:
        base_bytes = check.revision_bytes(
            check.ROOT,
            check.IMPLEMENTATION_COMMIT,
            check.SUPERSEDED_WITNESS_PATH,
        )
        self.assertIsNotNone(base_bytes)
        assert base_bytes is not None
        current = (check.ROOT / check.SUPERSEDED_WITNESS_PATH).read_text(
            encoding="utf-8"
        )
        self.assertEqual(
            check.superseded_witness_projection_errors(
                base_bytes.decode("utf-8"), current
            ),
            [],
        )
        substituted = current.replace(
            "transientPhysicalAllocationCount == 4",
            "transientPhysicalAllocationCount == 2",
            1,
        )
        self.assertIn(
            "D86 parameter packing superseded witness projection differs",
            check.superseded_witness_projection_errors(
                base_bytes.decode("utf-8"), substituted
            ),
        )

    def test_active_gate_cannot_isolate_superseded_pa04_witness(self) -> None:
        script = (check.ROOT / "Scripts/test.sh").read_text(encoding="utf-8")
        substituted = script.replace(
            "D86MetalResidentFrameParameterPackingTests.physicalTwoBufferAllocation",
            check.SUPERSEDED_TEST,
            1,
        )
        errors = check.test_gate_errors(substituted)
        self.assertTrue(any("exact xUnit test inventory differs" in error for error in errors))

    def test_active_gate_rejects_exact_xunit_array_redefinition(self) -> None:
        script = (check.ROOT / "Scripts/test.sh").read_text(encoding="utf-8")
        substituted = script.replace(
            'for test_name in "${windowed_tests[@]}" "${exact_xunit_tests[@]}"; do',
            'exact_xunit_tests=()\nfor test_name in "${windowed_tests[@]}" "${exact_xunit_tests[@]}"; do',
            1,
        )
        errors = check.test_gate_errors(substituted)
        self.assertTrue(any("exact xUnit test inventory differs" in error for error in errors))

    def test_d83_replay_is_pinned_to_disposable_no_local_clone(self) -> None:
        checker = Path(check.__file__).read_text(encoding="utf-8")
        for token in (
            'TemporaryDirectory(prefix="voxelia-d86-d83-base-replay-")',
            '"--no-local"',
            '"--no-checkout"',
            '"checkout", "--quiet", "--detach", BASE_COMMIT',
            '"./Scripts/conformance.sh"',
        ):
            self.assertIn(token, checker)

    def test_old_historical_checker_projection_is_currently_exact(self) -> None:
        self.assertEqual(check.historical_errors(), [])


if __name__ == "__main__":
    unittest.main()
