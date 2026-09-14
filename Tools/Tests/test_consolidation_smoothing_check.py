#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_smoothing_check as gate


class SmoothingGateTests(unittest.TestCase):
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
            sources['PolylineSmoothing3D.swift'] += '\nimport ' + module + '\n'
            with self.subTest(module=module):
                self.assertTrue(gate.source_errors(sources))

    def test_count_geometry_and_cancellation_boundaries(self):
        source = (gate.ROOT / next(iter(gate.PRODUCTION))).read_text()
        self.assertEqual(gate.smoothing_errors(source), [])
        for token, replacement in [
            ('passes >= 0', 'true'),
            ('points.count <= maximumPointCount', 'true'),
            ('finalCount.multipliedReportingOverflow(by: 2)', 'finalCount.multipliedReportingOverflow(by: 1)'),
            ('!doubled.overflow', 'true'),
            ('doubled.partialValue <= maximumPointCount', 'true'),
            ('var result = self', 'var result = replacement'),
            ('var output = [points[0]]', 'var output: [FinitePoint3D] = []'),
            ('scaled(by: 0.25)', 'scaled(by: 0.5)'),
            ('right.adding(quarter.scaled(by: -1))', 'right.adding(quarter)'),
            ('first != left, second != right, first != second', 'true'),
            ('output.append(points[points.count - 1])', 'output.append(points[0])'),
            ('if index.isMultiple(of: 128) { try Task.checkCancellation() }', ''),
            ('try Task.checkCancellation()\n        return result', 'return result'),
            ('return try Polyline3D(points: output, maximumPointCount: maximumPointCount)', 'return self'),
        ]:
            with self.subTest(token=token):
                self.assertIn(token, source)
                self.assertTrue(gate.smoothing_errors(source.replace(token, replacement)))

    def test_source_platform_and_safety_guards(self):
        originals = {Path(p).name: (gate.ROOT / p).read_text() for p in gate.PRODUCTION}
        for transform in [lambda s: s.replace('#if !arch(arm64)', '#if false'),
                          lambda s: s.replace('// SPDX-License-Identifier: MIT', '// no license'),
                          lambda s: s + '\nlet failure = try! operation()\n']:
            sources = {name: transform(value) for name, value in originals.items()}
            self.assertTrue(gate.source_errors(sources))


if __name__ == '__main__':
    unittest.main()
