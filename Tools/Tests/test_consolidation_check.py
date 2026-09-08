#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Successor gate detects owner leakage and rejects missing admission guards."""
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from consolidation_check import grid_contract_errors, native32_contract_errors, operator_errors, sampling_contract_errors


class ConsolidationBoundaryTests(unittest.TestCase):
    def setUp(self):
        self.source = (
            Path(__file__).resolve().parents[2]
            / "Sources/VoxeliaImaging/ScalarVolumeAreaReduction.swift"
        ).read_text()

    def test_operator_remains_domain_neutral(self):
        self.assertEqual(operator_errors(self.source), [])
        for module in ("DICOMAdapter", "VoxeliaMedical", "OneRender", "OneRenderV2", "AppKit"):
            with self.subTest(module=module):
                self.assertTrue(operator_errors(self.source + "\nimport " + module + "\n"))

    def test_missing_admission_control_refuses(self):
        for token in ("Task.checkCancellation()", "multipliedReportingOverflow"):
            with self.subTest(token=token):
                self.assertTrue(operator_errors(self.source.replace(token, "removed")))

    def test_sampler_has_one_generic_owner_and_explicit_value_ordering(self):
        root = Path(__file__).resolve().parents[2]
        sampler = (root / "Sources/VoxeliaImaging/ScalarVolumeSampler.swift").read_text()
        adapter = (root / "Sources/VoxeliaCPU/TrilinearVolumeSampler.swift").read_text()
        self.assertEqual(sampling_contract_errors(sampler, adapter), [])
        for module in ("VoxeliaCPU", "VoxeliaMedical", "DICOMAdapter", "OneRender", "AppKit"):
            with self.subTest(module=module):
                self.assertTrue(sampling_contract_errors(sampler + "\nimport " + module, adapter))
        for token in ("pipeline.apply(toStoredValue: stored)", "guard weight > 0 else { continue }"):
            with self.subTest(token=token):
                self.assertTrue(sampling_contract_errors(sampler.replace(token, "removed"), adapter))
        self.assertTrue(sampling_contract_errors(sampler, adapter.replace("sampler.sample(", "other(")))
        self.assertTrue(sampling_contract_errors(sampler, adapter + "\nfunc duplicate() { for n in 0...7 {} }"))

    def test_grid_keeps_bounded_execution_and_shared_sampling(self):
        root = Path(__file__).resolve().parents[2]
        with tempfile.TemporaryDirectory() as scratch:
            copy = Path(scratch)
            for relative in ("Sources/VoxeliaImaging/ScalarSamplingGrid.swift",
                             "Sources/VoxeliaImaging/ScalarGridSampling.swift",
                             "Governance/CONSOLIDATION_GRID_CONTRACTS.json"):
                target = copy / relative
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes((root / relative).read_bytes())
            self.assertEqual(grid_contract_errors(copy), [])
            target = copy / "Sources/VoxeliaImaging/ScalarGridSampling.swift"
            source = target.read_text()
            for token in ("Task.checkCancellation()", "work <= budget.maximumSampleCount",
                          "outputBytes <= budget.maximumOutputBytes", "sampler.sample(atWorldPoint:"):
                with self.subTest(token=token):
                    target.write_text(source.replace(token, "removed"))
                    self.assertTrue(grid_contract_errors(copy))
            target.write_text(source + "\nimport VoxeliaMedical\n")
            self.assertTrue(grid_contract_errors(copy))


    def test_wide_sources_cannot_bypass_either_device_precision_guard(self):
        root = Path(__file__).resolve().parents[2]
        files = ("Governance/CONSOLIDATION_NATIVE32_CONTRACTS.json", "Sources/VoxeliaImaging/VolumeLayout.swift",
                 "Sources/VoxeliaImaging/NativeScalarVolume.swift", "Sources/VoxeliaMetal/MetalWideScalarConversion.swift",
                 "Sources/VoxeliaMetal/MetalVolumeResidency.swift", "Sources/VoxeliaMetal/MetalVolumeExecutor.swift",
                 "Sources/VoxeliaImaging/ScalarVolumeAreaReduction.swift", "Sources/VoxeliaImaging/ScalarVolumeBoxReduction.swift")
        with tempfile.TemporaryDirectory() as scratch:
            candidate = Path(scratch)
            for name in files:
                target = candidate / name
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes((root / name).read_bytes())
            self.assertEqual(native32_contract_errors(candidate), [])
            for name, token in [
                ("Sources/VoxeliaMetal/MetalWideScalarConversion.swift", "Double(converted) == original"),
                ("Sources/VoxeliaMetal/MetalVolumeResidency.swift", "MetalWideScalarConversion.requireExact(calibrated, converted: sample)"),
                ("Sources/VoxeliaMetal/MetalVolumeExecutor.swift", "MetalWideScalarConversion.requireExact(calibrated, converted: sample)"),
                ("Sources/VoxeliaImaging/ScalarVolumeAreaReduction.swift", "multipliedReportingOverflow(by: maximumMagnitude)"),
            ]:
                path = candidate / name
                original = path.read_text()
                path.write_text(original.replace(token, "removed"))
                self.assertTrue(native32_contract_errors(candidate), name)
                path.write_text(original)
            path = candidate / "Sources/VoxeliaImaging/VolumeLayout.swift"
            path.write_text(path.read_text() + "\nimport DICOMAdapter\n")
            self.assertTrue(native32_contract_errors(candidate))


if __name__ == "__main__":
    unittest.main()
