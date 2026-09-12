#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_resident_preflight_check as gate


class ResidentPreflightGateTests(unittest.TestCase):
    def test_live_candidate(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_graph_executor_shaders_and_prior_witnesses_stay_frozen(self):
        for path in ['Package.swift', 'Sources/VoxeliaMetal/MetalVolumeExecutor.swift',
                     'Sources/VoxeliaStorage/ResourceLedger.swift', 'Shaders/VoxeliaVolume.metal',
                     'Tests/VoxeliaCoreFoundationTests/PA04MetalResidentPreflightTests.swift',
                     'Tools/consolidation_public_world_selection_check.py']:
            self.assertTrue(gate.inventory_errors([path]))

    def test_no_adoption_or_qualification_overclaim(self):
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        for key, value in record.items():
            if isinstance(value, bool):
                self.assertTrue(gate.record_errors(dict(record, **{key: not value})))

    def test_session_revalidates_without_execution_or_reservation(self):
        previous = gate.command(gate.ROOT, 'git', 'show', gate.BASE + ':' + gate.SESSION).stdout
        current = (gate.ROOT / gate.SESSION).read_text()
        for old, new in [('ledger.preflight(requestedBytes: [requestedBytes])', 'ledger.other([requestedBytes])'),
                         ('currentResidentVolume == resident', 'true'),
                         ('residency.validateResidentPresentationResources(', 'residency.other('),
                         ('try Task.checkCancellation()', 'try other()'),
                         ('public func clearResidentVolume()', 'public func changedClear()')]:
            with self.subTest(old=old):
                self.assertIn(old, current)
                try:
                    self.assertTrue(gate.session_errors(current.replace(old, new), previous))
                except ValueError:
                    pass  # Missing source delimiters are a hard checker refusal.

    def test_resource_validation_is_shared_and_nonmutating(self):
        previous = gate.command(gate.ROOT, 'git', 'show', gate.BASE + ':' + gate.RESIDENCY).stdout
        current = (gate.ROOT / gate.RESIDENCY).read_text()
        for old, new in [('handle.inputIdentity == expectedInputIdentity', 'true'),
                         ('expectedLedgerIdentity == ledgerIdentity', 'true'),
                         ('filter == .none || volume.gradientFieldFilter == filter', 'true'),
                         ('guard let mask else', 'guard false else'),
                         ('else if mask != nil', 'else if false'),
                         ('increment(&lifetimeReuseCount)', 'other()')]:
            with self.subTest(old=old):
                self.assertIn(old, current)
                self.assertTrue(gate.residency_errors(current.replace(old, new), previous))

    def test_domain_platform_and_public_client(self):
        original = (gate.ROOT / gate.VALUE).read_text()
        for source in [original + '\nimport VoxeliaMedical\n', original + '\nimport DICOMAdapter\n',
                       original.replace('#if !arch(arm64)', '#if false'), original + '\nlet x = try! bad()\n']:
            self.assertTrue(gate.source_errors({gate.VALUE: source}))
        client = (gate.ROOT / gate.CLIENT).read_text()
        self.assertEqual(gate.client_errors(client), [])
        self.assertTrue(gate.client_errors(client.replace('import VoxeliaMetal', '@testable import VoxeliaMetal')))


if __name__ == '__main__':
    unittest.main()
