#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_world_nearest_boundary_check as gate

class WorldNearestBoundaryGateTests(unittest.TestCase):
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
        mutations = {'ExactBinary.swift': ['casesmall(UInt128)', 'casewide([UInt64])', 'storedExponent==0?-1074:storedExponent-1075', 'a.leadingZeroBitCount+b.leadingZeroBitCount>=128', 'lhs[index].subtractingReportingOverflow(b)', 'UInt128(a[i])*UInt128(b[j])+UInt128(result[i+j])+carry'], 'OutwardInterval.swift': ['lower.nextDown', 'upper.nextUp', 'iflower>0{return1}', 'ifupper<0{return-1}', 'ifisZero{return0}', 'ifa.isNaN||b.isNaN||c.isNaN||d.isNaN{return.entire}'], 'CartesianFrameCoordinateOrder.swift': ['ifletsign=difference.certifiedSign{returnsign*determinant.sign}', 'ExactBinary(point.x)-ExactBinary(origin.x)', 'ExactBinary(point.y)-ExactBinary(origin.y)', 'ExactBinary(point.z)-ExactBinary(origin.z)', '(ExactBinary(integer)+.half)*ExactBinary(scale)', '(numerator-exactBoundary*determinant).sign*determinant.sign'], 'NearestWorldVoxelProjection.swift': ['coordinate.compareToHalfInteger(after:-1,scale:spacing)>=0', 'coordinate.compareToHalfInteger(after:count-1,scale:spacing)<=0', 'coordinate.compareToHalfInteger(after:candidate-1,scale:spacing)>=0', 'coordinate.compareToHalfInteger(after:candidate,scale:spacing)<0', 'coordinate.compareToHalfInteger(after:middle,scale:spacing)>=0', 'lower+(upper-lower)/2'], 'ScalarVolumeSampler.swift': ['worldNearest.indices(at:point,hint:try?coordinates.indexPosition(of:point))', 'ifinterpolation==.nearest', 'returntrysampleVoxel(x:x,y:y,z:z,values:values)', 'returntrysample(at:voxelIndex(ofWorldPoint:point),interpolation:interpolation,values:values)'], 'MetalPlaneNearestCoordinates.swift': ['returnsampler.nearestVoxelIndices(atWorldPoint:point)', 'Self.inverseMayDepend(basis,indexAxis:axis,worldAxis:$0)&&components[$0]!=0', 'grid.pixelCount.multipliedReportingOverflow(by:depth.sampleCount)', 'ifoutput&255==0{tryTask.checkCancellation()}', 'buffer.contents().advanced(by:startWord*4)']}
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
