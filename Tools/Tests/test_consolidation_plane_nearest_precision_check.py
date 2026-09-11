#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_plane_nearest_precision_check as gate

class PlaneNearestPrecisionGateTests(unittest.TestCase):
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
        sources = {name: gate.compact(value) for name, value in sources.items()}
        mutations = {'VoxeliaVolume.metal': ['staticVoxeliaTrilinearSampleplanePreciseNearestSample(', '((position.high-cell)-0.5f)+position.low', 'distance>=0.0f', 'position.high==-0.5f)&(position.low<0.0f)', 'position.high==rim)&(position.low>0.0f)', 'isExcludedSample(value)?VoxeliaTrilinearSample{0.0f,0.0f,false}', 'counts[0].w==0u?planePreciseNearestSample(samples,dimensions,precise):planePreciseSample(samples,dimensions,precise)', 'vectors+6u+stages+5u', '!all(isfinite(precise.high))||!all(isfinite(precise.low))'], 'MetalScalarPlaneExecutor.swift': ['rows+=tryMetalPlaneCoordinatePrecision.rows(', 'Self.product(rows.count,16)']}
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
