# SPDX-License-Identifier: MIT
import copy
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_plane_copy_check as check


class PlaneCopyCheckTests(unittest.TestCase):
    def test_predecessor_clone_materializes_objects_without_rewriting_history(self):
        checker = (check.ROOT / 'Tools/consolidation_plane_copy_check.py').read_text()
        self.assertIn("'--shared', '--dissociate'", checker)
        self.assertIn("'checkout', '--quiet', '--detach', BASE", checker)

    def test_preserves_history_and_graph(self):
        self.assertEqual(check.inventory_errors(check.ALLOWED), [])
        for path in ['Package.swift', 'Sources/VoxeliaImaging/BinaryVoxelMask.swift',
                     'Tools/consolidation_planar_brush_check.py',
                     'Governance/CONSOLIDATION_PLANAR_BRUSH.json']:
            self.assertTrue(check.inventory_errors(check.ALLOWED | {path}))

    def test_contract_mutations(self):
        source = (check.ROOT / check.SOURCE).read_text()
        self.assertEqual(check.editing_errors(source), [])
        for token in ['maximumPlanes >= 0, maximumVoxelAssignments >= 0',
                      'copy.destinationIndices.count <= maximumPlanes',
                      '(0..<shape.depth).contains(copy.sourceIndex)',
                      '(0..<shape.depth).contains(index)',
                      '!plane.overflow, !assignments.overflow',
                      'assignments.partialValue <= maximumVoxelAssignments',
                      'storage.count <= budget.maximumBytes',
                      'try Task.checkCancellation()', 'encoder.append(UInt64(index))',
                      'let included = try storage.byte(at: source / 8)',
                      'bytes[target / 8] &= ~bit']:
            with self.subTest(token=token):
                self.assertIn(token, source)
                self.assertTrue(check.editing_errors(source.replace(token, 'true')))

    def test_allocation_before_admission_rejected(self):
        source = (check.ROOT / check.SOURCE).read_text()
        allocation = 'var bytes = [UInt8](repeating: 0, count: storage.count)'
        self.assertIn(allocation, source)
        altered = source.replace(allocation, '').replace(
            'let size = geometry.dimensions', allocation + '\nlet size = geometry.dimensions', 1)
        self.assertTrue(check.editing_errors(altered))

    def test_exact_record_claims(self):
        record = json.loads((check.ROOT / check.RECORD).read_text())
        self.assertEqual(check.record_errors(record), [])
        for key in ['baseCommit', 'immutableInput', 'externalPublicClient', 'qualificationClaim']:
            altered = copy.deepcopy(record)
            altered[key] = None
            self.assertTrue(check.record_errors(altered))
        self.assertTrue(check.record_errors(dict(record, sourceSHA256={})))
        self.assertTrue(check.record_errors(dict(record, qualificationClaim=0)))


if __name__ == '__main__':
    unittest.main()
