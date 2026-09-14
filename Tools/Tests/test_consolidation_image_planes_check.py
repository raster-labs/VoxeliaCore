#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_image_planes_check as gate

class ImagePlanesTests(unittest.TestCase):
    def test_live_contract(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])
    def test_no_renderer_or_graph_expansion(self):
        for path in ['Package.swift', 'Sources/VoxeliaMetal/New.swift', 'Tools/consolidation_coordinates_check.py']:
            self.assertTrue(gate.inventory_errors([path]))
    def test_no_qualification_claim(self):
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        for key in ['sourceCopiedFromLegacy', 'shaderChanged', 'rendererAdded', 'acceptanceClaim', 'releaseClaim']:
            self.assertTrue(gate.record_errors(dict(record, **{key: True})))
    def test_aspect_cannot_replace_source_geometry_or_gain_domain_policy(self):
        source = (gate.ROOT / 'Sources/VoxeliaImaging/ScalarPlaneViewport.swift').read_text()
        self.assertEqual(gate.source_errors(source), [])
        self.assertTrue(gate.source_errors(source.replace('first.x * reference.columnSpacing', 'first.x * displayColumnSpacing')))
        self.assertTrue(gate.source_errors(source.replace('displayPixelAspectRatio: Double? = nil', 'displayPixelAspectRatio: Double? = 1')))
        self.assertTrue(gate.source_errors(source + '\nimport VoxeliaMedical\n'))

if __name__ == '__main__': unittest.main()
