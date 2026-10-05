# SPDX-License-Identifier: MIT
import copy
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import presentation_pipeline_check as check


class PresentationPipelineCheckTests(unittest.TestCase):
    def test_inventory_preserves_history_and_other_owners(self):
        self.assertEqual(check.inventory_errors(check.ALLOWED), [])
        for path in ['Package.swift', 'Sources/VoxeliaMetal/MetalPresentationObservers.swift',
                     'Sources/VoxeliaMetal/MetalPresentationAttemptClock.swift',
                     'Shaders/VoxeliaVolume.metal', 'Tools/presentation_opportunity_check.py',
                     'Tools/Tests/test_presentation_opportunity_check.py',
                     'Governance/PRESENTATION_OPPORTUNITY.json']:
            self.assertTrue(check.inventory_errors(check.ALLOWED | {path}))

    def test_executor_allows_only_governed_substitutions(self):
        before = check.command(check.ROOT, 'git', 'show', check.BASE + ':' + check.EXECUTOR).stdout
        after = (check.ROOT / check.EXECUTOR).read_text()
        self.assertEqual(check.unchanged_executor_errors(before, after), [])
        # Later substitutions intentionally alter earlier replacement text. Mutate
        # each final semantic boundary rather than an absent intermediate string.
        for text in ['commandBuffer.commit()', 'guard commandSucceeded else',
                     'scheduled: (@Sendable () async -> Void)? = nil', 'await scheduled?()',
                     'guard target.maximumInFlightPresentations == 1 else',
                     'if let minimumDuration = lease.minimumPresentationDuration',
                     'guard lease.minimumPresentationDuration == nil else',
                     'afterMinimumDuration: Double(minimumDuration.nanoseconds) / 1_000_000_000',
                     'observationAttempt == .initial && lease.minimumPresentationDuration == nil']:
            self.assertIn(text, after)
            self.assertTrue(check.unchanged_executor_errors(before, after.replace(text, 'changed')))
        for old, _ in check.SUBSTITUTIONS:
            self.assertTrue(check.unchanged_executor_errors(before + old, after))
            self.assertTrue(check.unchanged_executor_errors(before.replace(old, ''), after))

    def test_scalar_numerics_and_cleanup_are_predecessor_exact(self):
        before = check.command(check.ROOT, 'git', 'show', check.BASE + ':' + check.SCALAR).stdout
        after = (check.ROOT / check.SCALAR).read_text()
        self.assertEqual(check.unchanged_scalar_errors(before, after), [])
        for token in ['if presentationAuthority.maximumInFlightPresentations == 1',
                      'try await presentationAuthority.beginPresentationOperation(scheduled.ticket)',
                      'await presentationAuthority.finishPresentationOperation(scheduled.ticket)',
                      'try await ledger.release(permit)', 'try await residency.release(use)']:
            self.assertIn(token, after)
            self.assertTrue(check.unchanged_scalar_errors(before, after.replace(token, 'MUTATED', 1)))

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
            changed[check.PIPELINE] += forbidden
            self.assertTrue(check.contract_errors(changed))

    def test_claims_cannot_expand(self):
        record = json.loads((check.ROOT / check.RECORD).read_text())
        self.assertEqual(check.record_errors(record), [])
        for key in ['baseCommit', 'sourceSHA256'] + check.TRUE_CLAIMS + check.FALSE_CLAIMS:
            self.assertTrue(check.record_errors(dict(record, **{key: None})))

    def test_ledger_is_append_only(self):
        prior = {'schemaVersion': '1', 'items': [{'id': 'historical'}]}
        current = copy.deepcopy(prior)
        current['items'].append({'id': 'C58-presentation-pipeline'})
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

    def test_native_evidence_rejects_each_missing_binding_and_terminal_leak(self):
        import presentation_pipeline_probe_check as probe
        modes = []
        for name, bound in [('serial-positive', 1), ('bounded2-positive', 2), ('serial-positive-confirm', 1)]:
            modes.append(dict(mode=name, status='passed', submitted=48, maximumPendingPositive=bound,
                hostScreenNumber=1, hostMaximumFramesPerSecond=60, idleBurstCount=0,
                phaseIndex=0, phaseRequestedTime=1.0, phaseEntryTime=1.001, warmupEvidence="onGlass",
                hostMinimumRefreshInterval=1/60, hostMaximumRefreshInterval=1/60,
                minimumPresentationDurationNanoseconds=16666667 if bound == 2 else 0,
                immediateOpportunityCallback=bound == 2,
                sourcePublications=1, recordedFrames=49, terminalReservations=0, terminalResidentBytes=0,
                terminalSourceAllocations=0, terminalObservers=0, omittedObservers=0,
                allResultBindingsMatched=True, allTransientAllocationsReleased=True, reservationBytesBalanced=True,
                positives=[dict(index=i, generation=i+2, instant=100+i) for i in range(48)],
                finalRequestIdentity='a'*64, finalCentre=20, finalWidth=40))
        record = dict(modes=modes, displaySync=True, columns=32, rows=32)
        self.assertEqual(probe.errors(record), [])
        for mode_index in range(3):
            for key in modes[mode_index]:
                changed = copy.deepcopy(record); changed['modes'][mode_index][key] = None
                self.assertTrue(probe.errors(changed), (mode_index, key))
            for index in [0, 24, 47]:
                for key in ['index', 'generation', 'instant']:
                    changed = copy.deepcopy(record); changed['modes'][mode_index]['positives'][index][key] = -1
                    self.assertTrue(probe.errors(changed))
        for key in ['modes', 'displaySync', 'columns', 'rows']:
            self.assertTrue(probe.errors(dict(record, **{key: None})))


if __name__ == '__main__':
    unittest.main()
