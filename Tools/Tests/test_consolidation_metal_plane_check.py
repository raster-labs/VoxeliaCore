#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'Tools'))
import consolidation_metal_plane_check as gate


class MetalPlaneBoundaryTests(unittest.TestCase):
    def test_compute_cannot_add_an_owner_or_drop_work_resource_and_source_controls(self):
        source = (ROOT / gate.EXECUTOR).read_text()
        self.assertEqual(gate.source_errors(source), [])
        for token in ['makeCommandQueue(', 'MTLCreateSystemDefaultDevice', 'BoundedResourceLedger(',
                      'ReferenceScalarPlaneRenderer', 'presentationCompleted', 'import DICOMAdapter']:
            self.assertTrue(gate.source_errors(source + '\n' + token))
        for token in ['work <= maximumSampleCount', 'length <= device.maxBufferLength',
                      'actual <= permit.footprint.accountedBytes', 'Self.finite(Double(scalar) - Double(previous))',
                      'try await ledger.release(permit)', 'try? await ledger.release(permit)',
                      'pipeline.apply(toStoredValue: stored)', 'volume.storedValueExclusion.excludes(stored)',
                      'MetalWideScalarConversion.requireExact(value, converted: converted)']:
            self.assertTrue(gate.source_errors(source.replace(token, 'removed')), token)

    def test_volume_preservation_and_shared_sampling(self):
        path = 'Shaders/VoxeliaVolume.metal'
        before = subprocess.check_output(['git', 'show', gate.ENTRY + ':' + path], cwd=ROOT, text=True)
        current = (ROOT / path).read_text()
        self.assertEqual(gate.shader_errors(before, current), [])
        for token in ['voxeliaExcludedSampleBitPattern = 0x7FC005EDu',
                      'trilinear(samples, dimensions, position)', 'planeDisplayStage(mapped,',
                      'value * (sample.coverage / weight)', 'planeLinearRGB(color)']:
            self.assertTrue(gate.shader_errors(before, current.replace(token, 'removed')), token)
        path = 'Sources/VoxeliaMetal/MetalVolumeExecutor.swift'
        before = subprocess.check_output(['git', 'show', gate.ENTRY + ':' + path], cwd=ROOT, text=True)
        current = (ROOT / path).read_text()
        self.assertEqual(gate.executor_errors(before, current), [])
        self.assertTrue(gate.executor_errors(before, current.replace('device.makeCommandQueue()', 'device.makeCommandQueue(maxCommandBufferCount: 2)')))

    def test_every_platform_artifact_binds_source_target_and_all_entry_points(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in ['Shaders/VoxeliaVolume.metal', 'Sources/VoxeliaMetal/MetalShaderArtifact.swift']:
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(ROOT / name, path)
            resources = 'Sources/VoxeliaMetal/Resources/Metal'
            shutil.copytree(ROOT / resources, root / resources)
            self.assertEqual(gate.artifact_errors(root), [])
            for platform in ['macos', 'ios', 'ios-simulator', 'tvos', 'visionos']:
                path = root / resources / ('VoxeliaVolume-' + platform + '.manifest.json')
                original = path.read_text()
                for field, value in [('sourceSha256', '0' * 64), ('metallibSha256', '0' * 64),
                                     ('entryPoints', ['voxeliaScalarPlane']), ('target', 'wrong')]:
                    manifest = json.loads(original)
                    manifest[field] = value
                    path.write_text(json.dumps(manifest))
                    self.assertTrue(gate.artifact_errors(root), (platform, field))
                    path.write_text(original)


if __name__ == '__main__': unittest.main()
