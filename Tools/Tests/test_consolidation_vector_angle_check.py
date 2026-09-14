#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_vector_angle_check as gate


class VectorAngleGateTests(unittest.TestCase):
    def test_live_contract(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_prior_source_graph_and_renderer_are_frozen(self):
        for path in ['Package.swift', 'Sources/VoxeliaSpatial/FiniteSpatialValues.swift',
                     'Sources/VoxeliaMetal/MetalFramePresentation.swift', 'Tools/consolidation_planar_patch_check.py']:
            self.assertTrue(gate.inventory_errors([path]))

    def test_no_qualification_or_domain_policy_claim(self):
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        for key in ['sourceCopiedFromLegacy', 'shaderChanged', 'rendererAdded', 'activeSelectionMade',
                    'inputProfileExpanded', 'acceptanceClaim', 'releaseClaim']:
            self.assertTrue(gate.record_errors(dict(record, **{key: True})))
        self.assertTrue(gate.record_errors(dict(record, normalizedDirections=False)))

    def test_normalization_and_angle_are_required(self):
        source = (gate.ROOT / gate.SOURCE).read_text()
        self.assertEqual(gate.source_errors(source), [])
        for token in ['normalized().vector', 'other.normalized().vector', 'first.cross(second).magnitude()',
                      'first.dot(second)', 'atan2(sine, cosine)', 'angle == 0 ? 0 : angle']:
            with self.subTest(token=token):
                self.assertIn(token, source)
                self.assertTrue(gate.source_errors(source.replace(token, 'bypass', 1)))
        self.assertTrue(gate.source_errors(source + '\nimport VoxeliaMedical\n'))


if __name__ == '__main__': unittest.main()
