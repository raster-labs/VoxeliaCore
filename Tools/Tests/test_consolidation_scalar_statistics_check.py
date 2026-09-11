#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_scalar_statistics_check as gate


class ScalarStatisticsGateTests(unittest.TestCase):
    def sources(self):
        return {Path(p).name: (gate.ROOT / p).read_text() for p in gate.PRODUCTION}

    def test_live(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_boundaries(self):
        for path in ['Package.swift', 'Shaders/VoxeliaVolume.metal',
                     'Sources/VoxeliaImaging/ScalarVolumeSampler.swift',
                     'Tools/consolidation_scalar_mask_generation_check.py']:
            self.assertTrue(gate.inventory_errors([path]))

    def test_numerical_and_admission_invariants(self):
        sources = self.sources()
        for name, token in [
            ('ScalarVolumeStatisticsContracts.swift', 'mask.geometry != field.volume.geometry'),
            ('ScalarVolumeStatisticsContracts.swift', 'encoder.append(field.fieldIdentity)'),
            ('ScalarVolumeStatisticsContracts.swift', 'encoder.append(pipeline.contentIdentity)'),
            ('ScalarVolumeStatisticsContracts.swift', 'encoder.append(mask.fieldIdentity)'),
            ('ScalarVolumeStatisticsContracts.swift', 'maximumVoxelCount >= 0'),
            ('ScalarVolumeStatistics.swift', 'count <= budget.maximumVoxelCount'),
            ('ScalarVolumeStatistics.swift', 'let footprint = try preflight(request, budget: budget)'),
            ('ScalarVolumeStatistics.swift', 'try Task.checkCancellation()'),
            ('ScalarVolumeStatistics.swift', 'try !mask.contains(x: x, y: y, z: z)'),
            ('ScalarVolumeStatistics.swift', 'sampler.sampleVoxel(x: x, y: y, z: z, values: request.values)'),
            ('ScalarVolumeStatistics.swift', 'footprint.maximumSampleReadCount - accumulator.count'),
            ('ScalarVolumeStatistics.swift', 'guard count > 0 else { return nil }'),
            ('ScalarVolumeStatistics.swift', 'value / 2 - mean / 2, value / 2 - nextMean / 2, multiplier: 4'),
            ('ScalarVolumeStatistics.swift', 'momentSum *= ratio * ratio'),
            ('ScalarVolumeStatistics.swift', 'guard deviation.isFinite else'),
            ('ScalarVolumeStatistics.swift', 'guard first.sign == second.sign else')]:
            with self.subTest(token=token):
                self.assertIn(token, sources[name])
                changed = dict(sources)
                changed[name] = sources[name].replace(token, '/* ' + token + ' */')
                self.assertTrue(gate.source_errors(changed))

    def test_scope(self):
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        for key, value in record.items():
            if isinstance(value, bool):
                with self.subTest(key=key):
                    self.assertTrue(gate.record_errors(dict(record, **{key: not value})))

    def test_no_domain_staging_or_forced_try(self):
        for token in ['import VoxeliaMedical', 'import DICOMAdapter', 'import OneRender',
                      'let a = try! f()', 'let a = try!f()', '[Double](repeating: 0, count: n)',
                      'MTLCreateSystemDefaultDevice()', 'fatalError()']:
            changed = self.sources()
            changed['ScalarVolumeStatistics.swift'] += '\n' + token
            self.assertTrue(gate.source_errors(changed))

    def test_digest_inventory(self):
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        changed = dict(record, sourceSHA256=dict(record['sourceSHA256']))
        changed['sourceSHA256'].pop(next(iter(changed['sourceSHA256'])))
        self.assertTrue(gate.record_errors(changed))


if __name__ == '__main__': unittest.main()
