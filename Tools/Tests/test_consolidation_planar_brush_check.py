# SPDX-License-Identifier: MIT
import copy
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_planar_brush_check as check


class PlanarBrushCheckTests(unittest.TestCase):
    def test_preserves_historical_runtime_graph_and_checks(self):
        self.assertEqual(check.inventory_errors(check.ALLOWED), [])
        for path in ['Package.swift', 'Sources/VoxeliaSpatial/OutwardInterval.swift',
                     'Sources/VoxeliaImaging/BinaryMaskMembershipEditing.swift',
                     'Tools/consolidation_mask_editing_check.py']:
            self.assertTrue(check.inventory_errors(check.ALLOWED | {path}))

    def test_mutations_reject_lost_admission_projection_and_rounding(self):
        source = (check.ROOT / check.SOURCE).read_text()
        candidates = (check.ROOT / check.CANDIDATES).read_text()
        self.assertEqual(check.editing_errors(source, candidates), [])
        for token in ['tests <= maximumTests', 'guard result.count < maximumEdits',
                      'try Task.checkCancellation()', 'abs(depth) <= halfDepth']:
            self.assertIn(token, source)
            self.assertTrue(check.editing_errors(source.replace(token, 'true'), candidates))
        for token in ['lower.nextDown, upper.nextUp', '[2, 1, 0].first',
                      'return Self(-.infinity, .infinity)',
                      'projected(stroke.frame.yAxis).overlaps(vertical)']:
            self.assertIn(token, candidates)
            self.assertTrue(check.editing_errors(source, candidates.replace(token, 'true')))

    def test_record_has_exact_baseline_inventory_and_boolean_claims(self):
        record = json.loads((check.ROOT / check.RECORD).read_text())
        self.assertEqual(check.record_errors(record), [])
        for key in ['baseCommit', 'conservativeCandidates', 'externalPublicClient', 'qualificationClaim']:
            altered = copy.deepcopy(record)
            altered[key] = None
            self.assertTrue(check.record_errors(altered))
        self.assertTrue(check.record_errors(dict(record, sourceSHA256={})))
        self.assertTrue(check.record_errors(dict(record, qualificationClaim=0)))


if __name__ == '__main__':
    unittest.main()
