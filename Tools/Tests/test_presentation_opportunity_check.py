# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import presentation_opportunity_check as check


class PresentationOpportunityCheckTests(unittest.TestCase):
    def test_inventory_preserves_history_and_other_owners(self):
        self.assertEqual(check.inventory_errors(check.ALLOWED), [])
        for path in ['Package.swift', 'Sources/VoxeliaMetal/MetalFramePresentation.swift',
                     'Shaders/VoxeliaVolume.metal', 'Tools/native_2d_region_projection_check.py']:
            self.assertTrue(check.inventory_errors(check.ALLOWED | {path}))

    def test_executor_only_changes_observation_wait(self):
        before = 'encoding\n' + check.BEGIN + 'old observation\n' + check.END + 'timeout and receipt\n'
        after = before.replace('old observation', 'new observation')
        self.assertEqual(check.unchanged_executor_errors(before, after), [])
        for text in ['encoding', 'timeout and receipt', check.BEGIN, check.END]:
            self.assertTrue(check.unchanged_executor_errors(before, after.replace(text, 'changed')))

    def test_every_required_invariant(self):
        sources = {path: (check.ROOT / path).read_text() for path in check.REQUIRED}
        self.assertEqual(check.contract_errors(sources), [])
        for path, tokens in check.REQUIRED.items():
            for token in tokens:
                with self.subTest(path=path, token=token):
                    changed = dict(sources)
                    self.assertIn(token, changed[path])
                    changed[path] = changed[path].replace(token, 'MUTATED')
                    self.assertTrue(check.contract_errors(changed))

    def test_domain_and_unsafe_shortcuts_refuse(self):
        sources = {path: (check.ROOT / path).read_text() for path in check.REQUIRED}
        for forbidden in ['import VoxeliaMedical', 'import DICOMAdapter', 'try! unsafeOperation()']:
            changed = dict(sources)
            changed[check.CLOCK] += forbidden
            self.assertTrue(check.contract_errors(changed))

    def test_claims_cannot_expand(self):
        record = json.loads((check.ROOT / check.RECORD).read_text())
        self.assertEqual(check.record_errors(record), [])
        for key in ['baseCommit', 'sourceSHA256', 'timingOnly', 'requiresPositiveTimestamp',
                    'retryCountUnchanged', 'clockJoined', 'domainMeaning', 'productAdopted', 'qualificationClaim']:
            self.assertTrue(check.record_errors(dict(record, **{key: None})))


if __name__ == '__main__':
    unittest.main()
