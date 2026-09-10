#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_planar_patch_check as gate


class PlanarPatchGateTests(unittest.TestCase):
    def test_live_contract(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_prior_source_graph_and_renderer_are_frozen(self):
        for path in ['Package.swift', 'Sources/VoxeliaSpatial/FinitePoint2D.swift',
                     'Sources/VoxeliaMetal/MetalFramePresentation.swift', 'Tools/consolidation_presentation_retry_check.py']:
            self.assertTrue(gate.inventory_errors([path]))

    def test_no_qualification_or_domain_policy_claim(self):
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        for key in ['sourceCopiedFromLegacy', 'shaderChanged', 'rendererAdded', 'activeSelectionMade',
                    'inputProfileExpanded', 'acceptanceClaim', 'releaseClaim']:
            self.assertTrue(gate.record_errors(dict(record, **{key: True})))
        self.assertTrue(gate.record_errors(dict(record, callerSuppliedTolerances=False)))

    def test_each_bound_finiteness_and_policy_are_enforced(self):
        source = (gate.ROOT / gate.SOURCE).read_text()
        self.assertEqual(gate.source_errors(source), [])
        for token in ['width.isFinite', 'minimumSineAngle.isFinite', 'minimumSegmentLength.isFinite',
                      'boundaryTolerance.isFinite', 'sine >= limits.minimumSineAngle',
                      'extent: target.width', 'extent: target.height', 'extent: source.width', 'extent: source.height',
                      'length > limits.minimumSegmentLength', 'guard value.isFinite',
                      'guard -value <= tolerance', 'guard value - extent <= tolerance']:
            with self.subTest(token=token):
                self.assertIn(token, source)
                self.assertTrue(gate.source_errors(source.replace(token, 'bypass', 1)))
        self.assertTrue(gate.source_errors(source + '\nimport VoxeliaMedical\n'))


if __name__ == '__main__': unittest.main()
