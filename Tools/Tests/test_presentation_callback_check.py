# SPDX-License-Identifier: MIT
import copy
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import presentation_callback_check as check


class PresentationCallbackCheckTests(unittest.TestCase):
    def test_inventory_preserves_history_and_other_owners(self):
        self.assertEqual(check.inventory_errors(check.ALLOWED), [])
        for path in ['Package.swift', 'Sources/VoxeliaMetal/MetalFramePresentation.swift',
                     'Sources/VoxeliaMetal/MetalPresentationAttemptClock.swift',
                     'Shaders/VoxeliaVolume.metal', 'Tools/presentation_opportunity_check.py',
                     'Tools/Tests/test_presentation_opportunity_check.py',
                     'Governance/PRESENTATION_OPPORTUNITY.json']:
            self.assertTrue(check.inventory_errors(check.ALLOWED | {path}))

    def test_executor_allows_only_the_two_substitutions(self):
        before = 'encoding\n' + ''.join(old for old, _ in check.SUBSTITUTIONS) + 'retry and receipt\n'
        after = before
        for old, new in check.SUBSTITUTIONS:
            after = after.replace(old, new)
        self.assertEqual(check.unchanged_executor_errors(before, after), [])
        for text in ['encoding', 'retry and receipt'] + [new for _, new in check.SUBSTITUTIONS]:
            self.assertTrue(check.unchanged_executor_errors(before, after.replace(text, 'changed')))
        for old, _ in check.SUBSTITUTIONS:
            self.assertTrue(check.unchanged_executor_errors(before + old, after))
            self.assertTrue(check.unchanged_executor_errors(before.replace(old, ''), after))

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
            changed[check.SIGNAL] += forbidden
            self.assertTrue(check.contract_errors(changed))

    def test_claims_cannot_expand(self):
        record = json.loads((check.ROOT / check.RECORD).read_text())
        self.assertEqual(check.record_errors(record), [])
        for key in ['baseCommit', 'sourceSHA256', 'timingOnly', 'requiresPositiveTimestamp',
                    'retryCountUnchanged', 'clockJoined', 'callbackWake', 'fallbackEightMilliseconds',
                    'waiterBounded', 'childrenJoined', 'domainMeaning', 'productAdopted',
                    'qualificationClaim', 'latencyAcceptanceClaim']:
            self.assertTrue(check.record_errors(dict(record, **{key: None})))

    def test_ledger_is_append_only(self):
        prior = {'schemaVersion': '1', 'items': [{'id': 'historical'}]}
        current = copy.deepcopy(prior)
        current['items'].append({'id': 'C57-presentation-callback'})
        self.assertEqual(check.ledger_errors(prior, current), [])
        self.assertTrue(check.ledger_errors(prior, prior))
        for key in ['schemaVersion', 'items']:
            changed = copy.deepcopy(current)
            changed[key] = 'changed' if key == 'schemaVersion' else []
            self.assertTrue(check.ledger_errors(prior, changed))
        for index in [0, 1]:
            changed = copy.deepcopy(current)
            changed['items'][index]['id'] = 'rewritten'
            self.assertTrue(check.ledger_errors(prior, changed))


if __name__ == '__main__':
    unittest.main()
