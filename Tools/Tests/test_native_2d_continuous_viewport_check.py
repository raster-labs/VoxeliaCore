# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import native_2d_continuous_viewport_check as check


class ContinuousViewportCheckTests(unittest.TestCase):
    def test_inventory_preserves_history_and_other_owners(self):
        self.assertEqual(check.inventory_errors(check.ALLOWED), [])
        for path in ['Package.swift', 'Sources/VoxeliaImaging/BinaryMaskPlaneCopy.swift',
                     'Shaders/VoxeliaVolume.metal', 'Tools/consolidation_mixed_overlay_check.py']:
            self.assertTrue(check.inventory_errors(check.ALLOWED | {path}))

    def test_every_required_invariant(self):
        sources = {p: (check.ROOT / p).read_text() for p in check.REQUIRED}
        self.assertEqual(check.contract_errors(sources), [])
        for path, tokens in check.REQUIRED.items():
            for token in tokens:
                with self.subTest(path=path, token=token):
                    changed = dict(sources)
                    self.assertIn(token, changed[path])
                    changed[path] = changed[path].replace(token, 'MUTATED')
                    self.assertTrue(check.contract_errors(changed))

    def test_domain_and_unsafe_shortcuts_refuse(self):
        sources = {p: (check.ROOT / p).read_text() for p in check.REQUIRED}
        for forbidden in ['import VoxeliaMedical', 'import DICOMAdapter', 'try! unsafeOperation()']:
            self.assertTrue(check.contract_errors(dict(sources, **{check.EDIT: sources[check.EDIT] + forbidden})))

    def test_claims_cannot_expand(self):
        record = json.loads((check.ROOT / check.RECORD).read_text())
        self.assertEqual(check.record_errors(record), [])
        for key in ['baseCommit', 'sourceSHA256', 'preservesZeroIdentity', 'nonOrthogonalRows',
                    'domainMeaning', 'productAdopted', 'qualificationClaim']:
            self.assertTrue(check.record_errors(dict(record, **{key: None})))


if __name__ == '__main__':
    unittest.main()
