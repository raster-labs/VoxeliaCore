#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_plane_statistics_check as gate


class PlaneStatisticsGateTests(unittest.TestCase):
    def sources(self):
        return {Path(p).name: (gate.ROOT / p).read_text() for p in gate.PRODUCTION}

    def test_live(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_boundaries(self):
        for path in ['Package.swift', 'Shaders/VoxeliaVolume.metal',
                     'Sources/VoxeliaImaging/ScalarVolumeSampler.swift', 'Sources/VoxeliaImaging/ScalarVolumeStatistics.swift',
                     'Tools/consolidation_scalar_mask_generation_check.py']:
            self.assertTrue(gate.inventory_errors([path]))

    def test_numerical_and_admission_invariants(self):
        sources = self.sources()
        for name, token in [
            ('PlanarSampleRegion.swift', 'radiusColumn.isFinite, radiusRow.isFinite, radiusColumn > 0, radiusRow > 0'),
            ('PlanarSampleRegion.swift', 'guard area.isFinite, area > 0 else'),
            ('PlanarSampleRegion.swift', 'encoder.append(polygon.boundaryTolerance)'),
            ('PlanarSampleRegion.swift', 'polygon.contains(point)'),
            ('PlanarSampleRegion.swift', 'x * x + y * y <= 1'),
            ('ScalarPlaneStatisticsContracts.swift', 'encoder.append(field.fieldIdentity)'),
            ('ScalarPlaneStatisticsContracts.swift', 'encoder.append(grid.contentIdentity)'),
            ('ScalarPlaneStatisticsContracts.swift', 'encoder.append(region.contentIdentity)'),
            ('ScalarPlaneStatisticsContracts.swift', 'encoder.append(interpolation.rawValue)'),
            ('ScalarPlaneStatisticsContracts.swift', 'encoder.append(pipeline.contentIdentity)'),
            ('ScalarPlaneStatisticsContracts.swift', 'maximumSampleCount >= 0, maximumBoundaryTestCount >= 0'),
            ('ScalarPlaneStatistics.swift', 'count.multipliedReportingOverflow(by: request.region.boundaryTestCost)'),
            ('ScalarPlaneStatistics.swift', 'guard !overflow else'),
            ('ScalarPlaneStatistics.swift', 'count <= budget.maximumSampleCount, tests <= budget.maximumBoundaryTestCount'),
            ('ScalarPlaneStatistics.swift', 'let footprint = try preflight(request, budget: budget)'),
            ('ScalarPlaneStatistics.swift', 'try Task.checkCancellation()'),
            ('ScalarPlaneStatistics.swift', 'ScalarStatisticsAccumulator()'),
            ('ScalarPlaneStatistics.swift', 'request.grid.point(column: column, row: row)'),
            ('ScalarPlaneStatistics.swift', 'interpolation: request.interpolation, values: request.values'),
            ('ScalarPlaneStatistics.swift', 'unavailableSampleCount: selected - accumulator.count'),
            ('ScalarPlaneStatistics.swift', 'sample.coverage < 1'),
            ('ScalarPlaneStatistics.swift', 'coverage += sample.coverage'),
            ('ScalarPlaneStatistics.swift', 'statistics: accumulator.result()')]:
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
            changed['ScalarPlaneStatistics.swift'] += '\n' + token
            self.assertTrue(gate.source_errors(changed))

    def test_digest_inventory(self):
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        changed = dict(record, sourceSHA256=dict(record['sourceSHA256']))
        changed['sourceSHA256'].pop(next(iter(changed['sourceSHA256'])))
        self.assertTrue(gate.record_errors(changed))


if __name__ == '__main__': unittest.main()
