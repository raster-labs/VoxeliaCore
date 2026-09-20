# SPDX-License-Identifier: MIT
import copy
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_mask_editing_check as check


class MaskEditingCheckTests(unittest.TestCase):
    def test_existing_runtime_graph_and_evidence_are_frozen(self):
        self.assertEqual(check.inventory_errors(check.ALLOWED), [])
        for path in ['Package.swift', 'Shaders/VoxeliaVolume.metal',
                     'Sources/VoxeliaImaging/BinaryVoxelMask.swift',
                     'Governance/CONSOLIDATION_CAMERA_TUMBLE.json',
                     'Tools/consolidation_camera_tumble_check.py']:
            with self.subTest(path=path):
                self.assertTrue(check.inventory_errors(check.ALLOWED | {path}))

    def test_admission_identity_and_packing_mutations_are_rejected(self):
        source = (check.ROOT / check.SOURCE).read_text()
        self.assertEqual(check.editing_errors(source), [])
        mutations = [
            ('guard maximumEdits >= 0', 'guard true'),
            ('guard edits.count <= maximumEdits', 'guard true'),
            ('guard storage.count <= budget.maximumBytes', 'guard true'),
            ('voxel.x >= 0', 'true'), ('voxel.y < size.y', 'true'), ('voxel.z < size.z', 'true'),
            ('encoder.append(fieldIdentity)', ''), ('encoder.append(edit.included)', ''),
            ('bytes[index] = try storage.byte(at: index)', 'bytes[index] = 0'),
            ('bytes[flat / 8] &= ~bit', 'bytes[flat / 8] |= bit'),
            ('geometry: geometry', 'geometry: other'),
            ('try Task.checkCancellation()', ''),
        ]
        for old, new in mutations:
            with self.subTest(token=old):
                self.assertIn(old, source)
                self.assertTrue(check.editing_errors(source.replace(old, new)))

    def test_allocation_before_coordinate_admission_is_rejected(self):
        source = (check.ROOT / check.SOURCE).read_text()
        admission = 'let operation = try membershipEditIdentity(edits)'
        allocation = 'var bytes = [UInt8](repeating: 0, count: storage.count)'
        mutated = source.replace(admission, 'PLACEHOLDER').replace(allocation, admission).replace('PLACEHOLDER', allocation)
        self.assertTrue(check.editing_errors(mutated))

    def test_record_requires_exact_baseline_inventory_and_boolean_claims(self):
        record = json.loads((check.ROOT / check.RECORD).read_text())
        self.assertEqual(check.record_errors(record), [])
        for key in ['baseCommit', 'sourceSHA256', 'orderedAssignments', 'qualificationClaim', 'productPolicyIncluded']:
            mutated = copy.deepcopy(record)
            mutated[key] = None
            self.assertTrue(check.record_errors(mutated) if key != 'sourceSHA256'
                            else check.record_errors(dict(mutated, sourceSHA256={})))
        self.assertTrue(check.record_errors(dict(record, qualificationClaim=0)))


if __name__ == '__main__':
    unittest.main()
