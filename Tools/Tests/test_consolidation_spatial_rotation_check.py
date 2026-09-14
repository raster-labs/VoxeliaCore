#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_spatial_rotation_check as gate


class SpatialRotationGateTests(unittest.TestCase):
    def test_live_candidate(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_existing_engines_and_historical_tests_are_protected(self):
        for path in ['Package.swift', 'Sources/VoxeliaImaging/ScalarVolumeSampler.swift',
                     'Sources/VoxeliaImaging/ScalarGridSampling.swift',
                     'Tests/VoxeliaCoreFoundationTests/ScalarWorldNearestBoundaryTests.swift',
                     'Tools/consolidation_ray_profile_check.py', 'Shaders/VolumeRayMarch.metal']:
            with self.subTest(path=path):
                self.assertTrue(gate.inventory_errors([path]))

    def test_scope_cannot_claim_downstream_qualification(self):
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        for key, value in record.items():
            if isinstance(value, bool):
                with self.subTest(key=key):
                    self.assertTrue(gate.record_errors(dict(record, **{key: not value})))

    def test_dependencies_remain_domain_neutral(self):
        originals = {Path(p).name: (gate.ROOT / p).read_text() for p in gate.PRODUCTION}
        for module in ['VoxeliaMedical', 'DICOMAdapter', 'OneRender', 'Metal', 'SwiftUI']:
            sources = dict(originals)
            sources['SpatialRotation.swift'] += '\nimport ' + module + '\n'
            with self.subTest(module=module):
                self.assertTrue(gate.source_errors(sources))

    def test_camera_change_is_only_kernel_delegation(self):
        path = 'Sources/VoxeliaRendering/ParallelCameraTransform.swift'
        before = gate.command(gate.ROOT, 'git', 'show', gate.BASE + ':' + path).stdout
        after = (gate.ROOT / path).read_text()
        self.assertEqual([], gate.camera_extraction_errors(before, after))
        for old, new in [('depth * 0.5', 'depth * 0.25'), ('axis: up', 'axis: pitchAxis'),
                         ('try vector.rotated', 'try other.rotated')]:
            with self.subTest(token=old):
                self.assertIn(old, after)
                self.assertTrue(gate.camera_extraction_errors(before, after.replace(old, new, 1)))


if __name__ == '__main__':
    unittest.main()
