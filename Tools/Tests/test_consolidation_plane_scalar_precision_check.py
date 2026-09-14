#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_plane_scalar_precision_check as gate

class PlaneScalarPrecisionGateTests(unittest.TestCase):
    def sources(self):
        return {Path(p).name: (gate.ROOT / p).read_text() for p in gate.PRODUCTION if p.endswith(('.swift', '.metal'))}

    def test_live(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_boundaries(self):
        for path in ['Package.swift', 'Sources/VoxeliaImaging/ScalarVolumeSampler.swift',
                     'Sources/VoxeliaMetal/MetalPlaneMasking.swift',
                     'Tools/consolidation_output_mapping_check.py']:
            self.assertTrue(gate.inventory_errors([path]))

    def test_numerical_and_admission_invariants(self):
        sources = self.sources()
        mutations = {
            'VoxeliaVolume.metal': ['bool relativeValues = false',
                'if (width > 0x1p126f)', 'const float scale = 0x1p-64f',
                '(input * scale - centre * scale) / (width * scale)',
                'planeWindowRatio(input, centre - offset, span)',
                '4.0f * planeWindowRatio(input, centre, width)',
                'if (relativeValues) relativeSum += weight * (sample - firstIncludedValue)',
                'relativeValues && !constantIncludedValue && isfinite(relativeSum)',
                'encounteredExcludedCorner ? relativeSum / includedWeight : relativeSum',
                'if (isfinite(centered))',
                'return trilinearCell(samples, dimensions, base, fraction, true)',
                'const float difference = value - reduced',
                'const float centered = reduced + difference * (sample.coverage / weight)',
                'isfinite(difference) && isfinite(centered) ? centered',
                'reduced * (coverageSum / weight) + value * (sample.coverage / weight)']}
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
            sources = self.sources();sources['VoxeliaVolume.metal'] += '\n' + token
            self.assertTrue(gate.source_errors(sources))

if __name__ == '__main__': unittest.main()
