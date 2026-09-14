#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_plane_precision_check as gate

class PlanePrecisionGateTests(unittest.TestCase):
    def sources(self):
        return {Path(p).name: (gate.ROOT / p).read_text() for p in gate.PRODUCTION if p.endswith(('.swift', '.metal'))}

    def test_live(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_boundaries(self):
        for path in ['Package.swift', 'Sources/VoxeliaImaging/ScalarVolumeSampler.swift',
                     'Sources/VoxeliaMetal/MetalPlaneMasking.swift',
                     'Tools/consolidation_plane_statistics_check.py']:
            self.assertTrue(gate.inventory_errors([path]))

    def test_numerical_and_admission_invariants(self):
        sources = self.sources()
        mutations = {
            'MetalPlaneCoordinatePrecision.swift': ['guard converted.isFinite else',
                'finite(value - Double(finite(value)))', 'low(sampling.firstOffset), low(sampling.lastOffset), stepHigh, low(step)'],
            'MetalScalarPlaneExecutor.swift': ['sampling.interpolation == .linear',
                'Self.product(rows.count, 16)', 'rows += try MetalPlaneCoordinatePrecision.rows('],
            'VoxeliaVolume.metal': ['#pragma clang fp reassociate(off) contract(off)',
                'fma(a.high, b.high, -product)', 'error - (high - sum)', 'error - (high - product)',
                'planeCoordinateMultiply(depth, offset)', 'sample == sampleCount - 1u',
                '(position.high == rim) & (position.low > 0.0f)',
                '(position.high == -0.5f) & (position.low < 0.0f)',
                'counts[0].w == 0u ? 0u : 5u', 'if (counts[0].w == 0)']}
        for name, tokens in mutations.items():
            for token in tokens:
                with self.subTest(token=token):
                    self.assertIn(token, sources[name])
                    changed = dict(sources)
                    changed[name] = changed[name].replace(token, '/* ' + token + ' */')
                    self.assertTrue(gate.source_errors(changed))

    def test_scope(self):
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        for key, value in record.items():
            if isinstance(value, bool):
                self.assertTrue(gate.record_errors(dict(record, **{key: not value})))

    def test_domain_boundary(self):
        for token in ['import VoxeliaMedical', 'import DICOMAdapter', 'import OneRender', 'fatalError()']:
            sources = self.sources();sources['MetalPlaneCoordinatePrecision.swift'] += '\n' + token
            self.assertTrue(gate.source_errors(sources))

if __name__ == '__main__': unittest.main()
