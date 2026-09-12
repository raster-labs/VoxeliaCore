#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_station_count_check as gate


class StationCountGateTests(unittest.TestCase):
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
            sources['Polyline3D.swift'] += '\nimport ' + module + '\n'
            with self.subTest(module=module):
                self.assertTrue(gate.source_errors(sources))

    def test_station_and_frame_kernels_cannot_diverge(self):
        originals = {Path(p).name: (gate.ROOT / p).read_text() for p in gate.PRODUCTION}
        before = {Path(p).name: gate.command(gate.ROOT, 'git', 'show', gate.BASE + ':' + p).stdout
                  for p in gate.PRODUCTION}
        self.assertEqual(gate.relocation_errors(before, originals), [])
        mutations = [
            ('Polyline3D.swift', 'count <= maximumStationCount', 'true'),
            ('Polyline3D.swift', 'count - 1', 'count'),
            ('Polyline3D.swift', 'Double(index) * nominalSpacing', 'Double(index + 1) * nominalSpacing'),
            ('Polyline3D.swift', 'nominalSpacing >= length.ulp', 'true'),
            ('Polyline3D.swift', 'try Task.checkCancellation()', '// no cancellation'),
            ('PolylineFrameField3D.swift', 'count: stationCount', 'count: maximumStationCount'),
            ('PolylineFrameField3D.swift', 'from: previous.zAxis, to: tangent', 'from: tangent, to: previous.zAxis'),
        ]
        for name, token, replacement in mutations:
            with self.subTest(token=token):
                changed = dict(originals)
                self.assertIn(token, changed[name])
                changed[name] = changed[name].replace(token, replacement)
                self.assertTrue(gate.relocation_errors(before, changed))

    def test_source_platform_and_safety_guards(self):
        originals = {Path(p).name: (gate.ROOT / p).read_text() for p in gate.PRODUCTION}
        for transform in [lambda s: s.replace('#if !arch(arm64)', '#if false'),
                          lambda s: s.replace('// SPDX-License-Identifier: MIT', '// no license'),
                          lambda s: s + '\nlet failure = try! operation()\n']:
            sources = {name: transform(value) for name, value in originals.items()}
            self.assertTrue(gate.source_errors(sources))


if __name__ == '__main__':
    unittest.main()
