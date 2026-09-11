#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_plane_nearest_geometry_check as gate

class PlaneNearestGeometryGateTests(unittest.TestCase):
    def sources(self):
        return {Path(p).name: (gate.ROOT / p).read_text() for p in gate.PRODUCTION if p.endswith(('.swift', '.metal'))}

    def test_live(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_boundaries(self):
        for path in ['Package.swift', 'Sources/VoxeliaImaging/ScalarGridSampling.swift',
                     'Sources/VoxeliaMetal/MetalPlaneMasking.swift',
                     'Tools/consolidation_output_mapping_check.py']:
            self.assertTrue(gate.inventory_errors([path]))

    def test_numerical_and_admission_invariants(self):
        sources = self.sources()
        sources = {name: gate.compact(value) for name, value in sources.items()}
        mutations = {'VoxeliaVolume.metal': ['planeNearestAddressSample(samples,tables,counts,pixel,index)', 'ulong(sampleIndex)*counts[1].x*counts[1].y', 'if(address==0xffffffffu)return{0.0f,0.0f,false}', 'counts[3u+stages+(counts[0].w==0u?1u:0u)]', 'sample=planePreciseSample(samples,dimensions,precise)'], 'MetalScalarPlaneExecutor.swift': ['Self.sum(max(1,tableCount),coordinateRows)', 'Self.product(allTableRows,16)', 'tryunsafenearestCoordinates?.fill(buffer,startWord:nearestStartWord)'], 'MetalPlaneNearestCoordinates.swift': ['inverse[axis*4+$0]!=0&&components[$0]!=0', 'grid.pixelCount.multipliedReportingOverflow(by:depth.sampleCount)', 'sampler.nearestVoxelIndices(at:sampler.voxelIndex(ofWorldPoint:point))', 'ifoutput&255==0{tryTask.checkCancellation()}', 'buffer.contents().advanced(by:startWord*4)'], 'ScalarVolumeSampler.swift': ['x:Self.bracket(index.x,count:dimensions.x)?.nearest', 'y:Self.bracket(index.y,count:dimensions.y)?.nearest', 'z:Self.bracket(index.z,count:dimensions.z)?.nearest']}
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
