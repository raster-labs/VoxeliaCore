#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Boundary mutations complement independent geometric Swift fixtures."""
import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_reference_check as gate


class ReferencePlaneBoundaryTests(unittest.TestCase):
    def setUp(self):
        self.projection = (gate.ROOT / gate.PROJECTION).read_text()
        self.stack = (gate.ROOT / gate.STACK).read_text()

    def test_geometric_owner_only(self):
        self.assertEqual(gate.source_errors(self.projection, self.stack), [])
        for token in ['import VoxeliaMedical', 'import OneRender', 'import AppKit', 'let work = Task {}',
                      'let volume: NativeScalarVolume', 'extension ScalarSamplingGrid {}', 'storedInteger(at: 0)']:
            with self.subTest(token=token):
                self.assertTrue(gate.source_errors(self.projection + '\n' + token, self.stack))
                self.assertTrue(gate.source_errors(self.projection, self.stack + '\n' + token))

    def test_support_and_center_bounds_are_distinct(self):
        for token in ['counts.map { $0 - 1 }', 'halfExtent(counts: counts, steps: steps)',
                      'frame.origin.displacement(to: geometry.frame.origin)',
                      'worldToProjected = try projectedToWorld.inverted()',
                      'half == 0 ? span == 0 : span > 0', 'value - (value - 0.5) == 0.5']:
            with self.subTest(token=token):
                self.assertTrue(gate.source_errors(self.projection.replace(token, 'removed'), self.stack))

    def test_spacing_and_all_three_count_limits_are_required(self):
        for token in ['maximumCount: maximumCounts.x', 'maximumCount: maximumCounts.y',
                      'maximumCount: maximumCounts.z', 'count <= maximumCount',
                      'span / Double(intervals) > maximumSpacing', 'addingReportingOverflow',
                      'Double(exactly: count)', 'depth.offset(at: index)', '_ = try grid(at: planeCount - 1)']:
            with self.subTest(token=token):
                self.assertTrue(gate.source_errors(self.projection, self.stack.replace(token, 'removed')))

    def test_geometry_and_policy_identity_are_bound(self):
        for token in ['encoder.append(projection.contentIdentity)', 'encoder.append(firstGrid.contentIdentity)',
                      'encoder.append(depth.contentIdentity)', 'maximumSpacing.x, maximumSpacing.y, maximumSpacing.z',
                      'maximumCounts.x, maximumCounts.y, maximumCounts.z']:
            self.assertTrue(gate.source_errors(self.projection, self.stack.replace(token, 'removed')))

    def test_historical_mutation_deletion_and_extra_source_refuse(self):
        self.assertEqual(gate.inventory_errors('A\t' + gate.PROJECTION, gate.STACK), [])
        for line in ['M\tSources/VoxeliaImaging/ScalarSamplingGrid.swift',
                     'M\tTools/consolidation_check.py', 'M\tTests/Existing.swift',
                     'D\t' + gate.STACK, 'R100\tOld.swift\t' + gate.STACK]:
            self.assertTrue(gate.inventory_errors(line, ''))
        self.assertTrue(gate.inventory_errors('', 'Sources/Another.swift'))

    def test_reuse_and_scope_cannot_rewrite_history_or_claim_cutover(self):
        after = json.loads((gate.ROOT / gate.LEDGER).read_text())
        before = dict(after, items=after['items'][:-1])
        self.assertEqual(gate.ledger_errors(before, after), [])
        self.assertTrue(gate.ledger_errors(before, before))
        self.assertTrue(gate.ledger_errors(before, dict(after, items=after['items'][1:])))
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        self.assertEqual(gate.record_errors(record), [])
        for key in ['sourceCopiedFromLegacy', 'qualificationClaim', 'liveProductAdoptionClaim', 'legacyDecommissioningClaim']:
            self.assertTrue(gate.record_errors(dict(record, **{key: True})))

    def test_verification_entrypoints_cannot_skip_checks(self):
        before_lint = gate.run(gate.ROOT, 'git', 'show', gate.ENTRY + ':Scripts/lint.sh').stdout
        before_conformance = gate.run(gate.ROOT, 'git', 'show', gate.ENTRY + ':Scripts/conformance.sh').stdout
        lint = (gate.ROOT / 'Scripts/lint.sh').read_text()
        conformance = (gate.ROOT / 'Scripts/conformance.sh').read_text()
        self.assertEqual(gate.entrypoint_errors(before_lint, lint, before_conformance, conformance), [])
        for changed in [conformance + '\nexit 0', conformance.replace('python3 -m unittest discover', 'true')]:
            self.assertTrue(gate.entrypoint_errors(before_lint, lint, before_conformance, changed))
        self.assertTrue(gate.entrypoint_errors(before_lint, lint.replace('python3 ', 'true '),
                                               before_conformance, conformance))


if __name__ == '__main__': unittest.main()
