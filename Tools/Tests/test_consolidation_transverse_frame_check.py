#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_transverse_frame_check as gate


class TransverseFrameGateTests(unittest.TestCase):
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
            sources['TransverseFrame3D.swift'] += '\nimport ' + module + '\n'
            with self.subTest(module=module):
                self.assertTrue(gate.source_errors(sources))

    def test_source_platform_and_safety_guards(self):
        originals = {Path(p).name: (gate.ROOT / p).read_text() for p in gate.PRODUCTION}
        for transform in [lambda s: s.replace('#if !arch(arm64)', '#if false'),
                          lambda s: s.replace('// SPDX-License-Identifier: MIT', '// no license'),
                          lambda s: s + '\nlet failure = try! operation()\n']:
            sources = {name: transform(value) for name, value in originals.items()}
            self.assertTrue(gate.source_errors(sources))


if __name__ == '__main__':
    unittest.main()
