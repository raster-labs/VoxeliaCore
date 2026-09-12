# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_raster_rendering_check as gate

class RasterRenderingGateTests(unittest.TestCase):
    def test_live_candidate(self):
        self.assertEqual([], gate.evaluate(gate.ROOT))

    def test_unrelated_sources_and_historical_tests_are_protected(self):
        for path in ['Package.swift','Sources/VoxeliaImaging/ScalarVolumeSampler.swift',
                     'Tests/VoxeliaCoreFoundationTests/MetalScalarPlaneTests.swift',
                     'Tools/consolidation_row_sampling_check.py']:
            self.assertTrue(gate.inventory_errors([path]))

    def test_qualification_claims_are_explicit(self):
        record = json.loads((gate.ROOT/gate.RECORD).read_text())
        for key,value in record.items():
            if isinstance(value,bool): self.assertTrue(gate.record_errors(dict(record,**{key:not value})))

    def test_layer_boundaries_and_single_device_owner(self):
        path = 'Sources/VoxeliaMetal/MetalScalarRowCoordinates.swift'
        source = (gate.ROOT/path).read_text()
        for addition in ['import VoxeliaCPU','import VoxeliaMedical','import DICOMAdapter','import OneRender',
                         'let device = MTLCreateSystemDefaultDevice()','let value = try! execute()']:
            with self.subTest(addition=addition): self.assertTrue(gate.source_errors({path:source+'\n'+addition}))
        path = 'Sources/VoxeliaRendering/ScalarRasterRenderRequest.swift'
        self.assertTrue(gate.source_errors({path:(gate.ROOT/path).read_text()+'\nimport Metal'}))

    def test_existing_cpu_loop_is_shared(self):
        path = 'Sources/VoxeliaCPU/ReferenceScalarPlaneRenderer.swift'
        before = gate.command(gate.ROOT,'git','show',gate.BASE+':'+path).stdout
        after = (gate.ROOT/path).read_text()
        self.assertEqual([],gate.shared_cpu_errors(before,after))
        self.assertTrue(gate.shared_cpu_errors(before,after.replace('alpha = 0','alpha = 1')))

    def test_all_shader_artifacts_bind_current_source(self):
        self.assertEqual([],gate.artifact_errors(gate.ROOT))

if __name__ == '__main__': unittest.main()
