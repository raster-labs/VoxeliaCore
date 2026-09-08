#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Tools"))
from consolidation_plane_check import ENTRY, EXECUTOR, REQUEST, manifest_errors, quantization_errors, source_errors, pipeline_errors, color_errors

from consolidation_plane_check import execution_source_errors


class PlaneBoundaryTests(unittest.TestCase):
    def setUp(self):
        self.request = (ROOT / REQUEST).read_text()
        self.executor = (ROOT / EXECUTOR).read_text()

    def test_only_two_acyclic_edges_are_admitted(self):
        before = subprocess.check_output(["git", "show", ENTRY + ":Package.swift"], cwd=ROOT, text=True)
        current = (ROOT / "Package.swift").read_text()
        self.assertEqual(manifest_errors(before, current), [])
        self.assertTrue(manifest_errors(before, before))
        self.assertTrue(manifest_errors(before, current + '\n.package(path: "../legacy")'))
        self.assertTrue(manifest_errors(before, current.replace('dependencies: [],', 'dependencies: [.package(path: "../medical")],')))

    def test_reference_cannot_acquire_display_or_duplicate_sampling(self):
        self.assertEqual(source_errors(self.request, self.executor), [])
        for token in ("Task.detached", "ScalarVolumeSampler", "storedInteger("):
            self.assertTrue(source_errors(self.request, self.executor + "\n" + token))
        for module in ("VoxeliaMetal", "VoxeliaMedical", "DICOMAdapter", "OneRender"):
            self.assertTrue(source_errors(self.request, self.executor + "\nimport " + module))

    def test_missing_byte_work_or_output_intent_control_refuses(self):
        for token in ("guard request.outputIntent == .offscreenReadback", "guard range == .normalized",
                      "guard pixels <= budget.maximumPixelCount", "guard samples <= budget.maximumSampleCount",
                      "guard working <= budget.maximumWorkingBytes", "sampleBytes.addingReportingOverflow(bytes)"):
            self.assertTrue(source_errors(self.request.replace(token, "removed"), self.executor))
        for token in ("ScalarGridSampling.execute(", "Task.checkCancellation()",
                      "request.mapping.apply(to: sample.value)"):
            self.assertTrue(source_errors(self.request, self.executor.replace(token, "removed")))

    def test_output_width_and_rounding_identity_cannot_be_dropped(self):
        files = ["Governance/CONSOLIDATION_PLANE_QUANTIZATION.json", REQUEST, EXECUTOR,
                 "Sources/VoxeliaRendering/RenderTransaction.swift", "Sources/VoxeliaCPU/ReferenceCompositing.swift"]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in files:
                destination = root / name
                destination.parent.mkdir(parents=True, exist_ok=True)
                destination.write_bytes((ROOT / name).read_bytes())
            self.assertEqual(quantization_errors(root), [])
            for path, token in [(REQUEST, "encoder.append(rounding.rawValue)"),
                                (EXECUTOR, "componentBytes == 1 ? 255.0 : 65535.0"),
                                (EXECUTOR, ".rounded(rule)"),
                                ("Sources/VoxeliaRendering/RenderTransaction.swift", "case .normalizedUInt16LittleEndian: 2")]:
                source = (root / path).read_text()
                (root / path).write_text(source.replace(token, "removed"))
                self.assertTrue(quantization_errors(root))
                (root / path).write_text(source)

    def test_pipeline_binding_and_order_cannot_be_dropped(self):
        pipeline = "Sources/VoxeliaRendering/ScalarDisplayPipeline.swift"
        files = [pipeline, REQUEST, "Governance/CONSOLIDATION_DISPLAY_PIPELINE.json"]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in files:
                destination = root / name
                destination.parent.mkdir(parents=True, exist_ok=True)
                destination.write_bytes((ROOT / name).read_bytes())
            self.assertEqual(pipeline_errors(root), [])
            for path, token in [(pipeline, "postLookup?.apply(to: mapped)"),
                                (pipeline, "encoder.append(postLookup.contentIdentity)"),
                                (REQUEST, "let range = mapping.outputRange"),
                                (REQUEST, "encoder.append(mapping.contentIdentity)")]:
                source = (root / path).read_text()
                (root / path).write_text(source.replace(token, "removed"))
                self.assertTrue(pipeline_errors(root))
                (root / path).write_text(source)

    def test_rgb_channels_and_shared_sampling_cannot_be_dropped(self):
        mapping = "Sources/VoxeliaRendering/ScalarPlaneColorMapping.swift"
        files = [mapping, EXECUTOR, "Governance/CONSOLIDATION_PLANE_COLOR.json"]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in files:
                destination = root / name
                destination.parent.mkdir(parents=True, exist_ok=True)
                destination.write_bytes((ROOT / name).read_bytes())
            self.assertEqual(color_errors(root), [])
            for path, token in [(mapping, "encoder.append(green.contentIdentity)"),
                                (mapping, "mapping.blue.apply(to: input)"),
                                (mapping, "blue.outputRange == .normalized"),
                                (EXECUTOR, "ScalarGridSampling.execute("),
                                (EXECUTOR, "color.green * alpha"),
                                (EXECUTOR, "opaqueDisplayRGB?.blue")]:
                source = (root / path).read_text()
                (root / path).write_text(source.replace(token, "removed"))
                self.assertTrue(color_errors(root))
                (root / path).write_text(source)


    def test_workload_binding_cannot_drop_proofs_or_create_another_authority(self):
        paths = ["Sources/VoxeliaRendering/RenderExecutionTransaction.swift",
                 "Sources/VoxeliaRendering/RenderExecutionResult.swift",
                 "Sources/VoxeliaRendering/ScalarPlaneExecutionResult.swift",
                 "Sources/VoxeliaRendering/RenderTransaction.swift", REQUEST]
        sources = [(ROOT / path).read_text() for path in paths]
        self.assertEqual(execution_source_errors(*sources), [])
        for index, token in [(0, "ticket.validate(workloadIdentity: request.contentIdentity)"),
                             (0, "permit.ticket.workloadIdentity == result.requestIdentity"),
                             (2, "RenderResult.validateOutput("),
                             (3, "readback.profile == profile"),
                             (4, "output: .offscreenReadback(readback)")]:
            altered = sources.copy()
            altered[index] = altered[index].replace(token, "removed")
            self.assertTrue(execution_source_errors(*altered))
        for token in ("LatestWinsExecutionGate(", "RenderPresentationAuthority(", "RenderScene("):
            altered = sources.copy()
            altered[0] += "\n" + token
            self.assertTrue(execution_source_errors(*altered))


if __name__ == "__main__":
    unittest.main()
