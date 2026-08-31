# SPDX-License-Identifier: MIT

import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import post_ph12_d87_release_lifetime_correctness_check as check


class PostPH12D87ReleaseLifetimeCorrectnessCheckTests(unittest.TestCase):
    def test_current_static_contract_is_exact(self) -> None:
        self.assertEqual(check.governance_errors(), [])
        self.assertEqual(check.base_binding_errors(), [])
        self.assertEqual(check.source_file_errors(), [])
        self.assertEqual(check.witness_errors(), [])
        self.assertEqual(check.historical_d86_errors(), [])
        self.assertEqual(check.scope_errors(), [])
        self.assertEqual(check.script_errors(), [])

    def test_governance_record_mutation_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "Governance").mkdir()
            shutil.copy2(check.ROOT / "AGENTS.md", root / "AGENTS.md")
            for relative in (check.REQUIREMENTS_PATH, check.TRACEABILITY_PATH):
                shutil.copy2(check.ROOT / relative, root / relative)
            path = root / check.REQUIREMENTS_PATH
            payload = json.loads(path.read_text(encoding="utf-8"))
            payload["requirements"][0]["statement"] = "weakened"
            path.write_text(json.dumps(payload), encoding="utf-8")
            self.assertIn("D87 requirements record differs", check.governance_errors(root))

    def test_two_buffer_production_mutation_fails_closed(self) -> None:
        source = (check.ROOT / check.SOURCE_PATH).read_text(encoding="utf-8")
        d83 = check.revision_bytes(check.ROOT, check.D83_COMMIT, check.SOURCE_PATH)
        self.assertIsNotNone(d83)
        assert d83 is not None
        substituted = source.replace(
            "let controlBuffer = unsafe makeBuffer(prepared.controlRows)",
            "let parameterBuffer = unsafe makeBuffer(prepared.controlRows)",
            1,
        ).replace("trackedAllocationCount: 4", "trackedAllocationCount: 2", 1)
        errors = check.source_errors(substituted, d83.decode("utf-8"))
        self.assertTrue(any("live D83 block differs" in error for error in errors))
        self.assertTrue(any("stale packed/ownership token" in error for error in errors))

    def test_three_buffer_production_mutation_fails_closed(self) -> None:
        source = (check.ROOT / check.SOURCE_PATH).read_text(encoding="utf-8")
        d83 = check.revision_bytes(check.ROOT, check.D83_COMMIT, check.SOURCE_PATH)
        self.assertIsNotNone(d83)
        assert d83 is not None
        substituted = source.replace(
            "trackedAllocationCount: 4", "trackedAllocationCount: 3", 1
        )
        errors = check.source_errors(substituted, d83.decode("utf-8"))
        self.assertTrue(any("live D83 block differs" in error for error in errors))
        self.assertTrue(any("trackedAllocationCount: 3" in error for error in errors))

    def test_manual_arc_and_retained_error_mutations_fail_closed(self) -> None:
        source = (check.ROOT / check.SOURCE_PATH).read_text(encoding="utf-8")
        d83 = check.revision_bytes(check.ROOT, check.D83_COMMIT, check.SOURCE_PATH)
        self.assertIsNotNone(d83)
        assert d83 is not None
        method_sites = (
            (
                "  public func executeResidentPresentation(",
                "    } catch {\n      let lifetime = physicalLifetime.snapshot()",
            ),
            (
                "  private func performResidentPresentationWork(",
                "    } catch {\n      if let committedPermit",
            ),
        )
        injections = (
            "    } catch {\n      let owner = Unmanaged.passRetained(physicalLifetime)\n",
            "    } catch {\n      let failure = RetainedAsyncFailure(error)\n",
        )
        for method_marker, catch_site in method_sites:
            method = check.extract_block(source, method_marker)
            self.assertIsNotNone(method)
            assert method is not None
            for injected in injections:
                with self.subTest(catch_site=catch_site, injected=injected.strip()):
                    mutated_method = method.replace(
                        catch_site,
                        injected + catch_site.split("\n", 1)[1],
                        1,
                    )
                    substituted = source.replace(method, mutated_method, 1)
                    errors = check.source_errors(substituted, d83.decode("utf-8"))
                    self.assertTrue(any("live D83 block differs" in error for error in errors))
                    self.assertTrue(
                        any("stale packed/ownership token" in error for error in errors)
                    )

    def test_broad_d86_suite_disable_fails_closed(self) -> None:
        base = check.revision_bytes(check.ROOT, check.BASE_COMMIT, check.D86_TEST_PATH)
        self.assertIsNotNone(base)
        assert base is not None
        current = (check.ROOT / check.D86_TEST_PATH).read_text(encoding="utf-8")
        substituted = current.replace(
            '@Suite("D86 Metal resident-frame parameter packing", .serialized)',
            '@Suite("D86 Metal resident-frame parameter packing", .serialized, .disabled("all"))',
            1,
        )
        errors = check.d86_projection_errors(base.decode("utf-8"), substituted)
        self.assertTrue(any("broad" in error for error in errors))

    def test_d86_body_rewrite_fails_closed(self) -> None:
        base = check.revision_bytes(check.ROOT, check.BASE_COMMIT, check.D86_TEST_PATH)
        self.assertIsNotNone(base)
        assert base is not None
        current = (check.ROOT / check.D86_TEST_PATH).read_text(encoding="utf-8")
        substituted = current.replace("layout.byteCount == 544", "layout.byteCount == 768", 1)
        self.assertIn(
            "D87 D86 witness projection differs beyond narrow annotations",
            check.d86_projection_errors(base.decode("utf-8"), substituted),
        )

    def test_d86_copy_read_disable_cannot_expand_beyond_optimized_builds(self) -> None:
        base = check.revision_bytes(check.ROOT, check.BASE_COMMIT, check.D86_TEST_PATH)
        self.assertIsNotNone(base)
        assert base is not None
        current = (check.ROOT / check.D86_TEST_PATH).read_text(encoding="utf-8")
        substituted = current.replace(
            "#if !DEBUG",
            "#if true",
            1,
        )
        errors = check.d86_projection_errors(base.decode("utf-8"), substituted)
        self.assertTrue(any("optimized copy/read" in error for error in errors))
        self.assertTrue(any("projection differs" in error for error in errors))

    def test_disabled_pa04_and_weakened_release_witness_fail_closed(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for relative in (check.D86_TEST_PATH, check.D87_TEST_PATH, check.PA04_TEST_PATH):
                path = root / relative
                path.parent.mkdir(parents=True, exist_ok=True)
                if relative == check.PA04_TEST_PATH:
                    source = (check.ROOT / relative).read_text(encoding="utf-8")
                    source = source.replace(
                        '@Test("visible physical session records interactive and settled timing on one allocation")',
                        '@Test("visible physical session records interactive and settled timing on one allocation", .disabled("mutated"))',
                        1,
                    )
                    path.write_text(source, encoding="utf-8")
                elif relative == check.D87_TEST_PATH:
                    source = (check.ROOT / relative).read_text(encoding="utf-8")
                    path.write_text(
                        source.replace("error == .presentationTargetInactive", "true", 1),
                        encoding="utf-8",
                    )
                else:
                    shutil.copy2(check.ROOT / relative, path)
            errors = check.witness_errors(root)
            self.assertTrue(any("active PA04" in error for error in errors))
            self.assertTrue(any("Release witness token" in error for error in errors))

    def test_stale_test_gate_topology_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "Scripts").mkdir()
            for name in ("lint.sh", "conformance.sh", "test.sh"):
                shutil.copy2(check.ROOT / "Scripts" / name, root / "Scripts" / name)
            test_path = root / "Scripts/test.sh"
            test_path.write_text(
                test_path.read_text(encoding="utf-8").replace(
                    "D87MetalResidentReleaseLifetimeTests.inactiveErrorEscapesChildTask",
                    "D86MetalResidentFrameParameterPackingTests.physicalTwoBufferAllocation",
                    1,
                ),
                encoding="utf-8",
            )
            errors = check.script_errors(root)
            self.assertTrue(any("stale topology" in error for error in errors))
            self.assertTrue(any("script token is missing" in error for error in errors))

    def test_inventory_substitution_fails_closed(self) -> None:
        substituted = set(check.EXPECTED_INVENTORY)
        substituted.remove(("M", check.SOURCE_PATH))
        substituted.add(("A", "Sources/VoxeliaMetal/Unauthorized.swift"))
        with patch.object(check, "effective_inventory", return_value=(substituted, [])):
            errors = check.inventory_errors()
        self.assertTrue(any("inventory missing" in error for error in errors))
        self.assertTrue(any("inventory unexpected" in error for error in errors))

    def test_historical_replay_is_pinned_to_exact_disposable_checkout(self) -> None:
        checker = Path(check.__file__).read_text(encoding="utf-8")
        for token in (
            'TemporaryDirectory(prefix="voxelia-d87-d86-base-replay-")',
            '"--no-local"',
            '"--no-checkout"',
            '"checkout", "--quiet", "--detach", BASE_COMMIT',
            '"./Scripts/conformance.sh"',
        ):
            self.assertIn(token, checker)


if __name__ == "__main__":
    unittest.main()
