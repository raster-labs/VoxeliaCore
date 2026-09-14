#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_world_coordinate_precision_check as gate

class WorldCoordinatePrecisionGateTests(unittest.TestCase):
    def sources(self):
        return {Path(p).name: (gate.ROOT / p).read_text() for p in gate.PRODUCTION if p.endswith(('.swift', '.metal'))}

    def test_live(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_boundaries(self):
        for path in ['Package.swift', 'Sources/VoxeliaImaging/ScalarGridSampling.swift',
                     'Sources/VoxeliaImaging/SamplingCoordinates.swift',
                     'Tools/consolidation_output_mapping_check.py']:
            self.assertTrue(gate.inventory_errors([path]))

    def test_numerical_and_admission_invariants(self):
        sources = self.sources()
        sources = {name: gate.compact(value) for name, value in sources.items()}
        mutations = {'MetalPlaneNearestCoordinates.swift': ['Self.inverseMayDepend(basis,indexAxis:axis,worldAxis:$0)&&components[$0]!=0', 'letrows=(0..<3).filter{$0!=worldAxis}', 'letcolumns=(0..<3).filter{$0!=indexAxis}', '(basis[rows[0]][columns[0]]!=0&&basis[rows[1]][columns[1]]!=0)||(basis[rows[0]][columns[1]]!=0&&basis[rows[1]][columns[0]]!=0)', 'grid.pixelCount.multipliedReportingOverflow(by:depth.sampleCount)', 'sampler.nearestVoxelIndices(at:sampler.voxelIndex(ofWorldPoint:point))', 'ifoutput&255==0{tryTask.checkCancellation()}', 'buffer.contents().advanced(by:startWord*4)'], 'ScalarVolumeSampler.swift': ['privateletcoordinates:VoxelCoordinateProjection', 'coordinates=tryVoxelCoordinateProjection(geometry:volume.geometry)', 'letindex=trycoordinates.indexPosition(of:point)', 'x:Self.bracket(index.x,count:dimensions.x)?.nearest', 'y:Self.bracket(index.y,count:dimensions.y)?.nearest', 'z:Self.bracket(index.z,count:dimensions.z)?.nearest']}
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
            sources = self.sources();sources['ScalarVolumeSampler.swift'] += '\n' + token
            self.assertTrue(gate.source_errors(sources))

if __name__ == '__main__': unittest.main()
