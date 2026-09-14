# SPDX-License-Identifier: MIT
import copy
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_support_spans_check as gate


class SupportSpanGateTests(unittest.TestCase):
    def test_repository(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_inventory_and_claims(self):
        self.assertTrue(gate.inventory_errors([gate.SOURCE, 'Sources/VoxeliaMetal/Unexpected.swift']))
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        for key, value in record.items():
            if type(value) is bool:
                changed = copy.deepcopy(record); changed[key] = not value
                self.assertTrue(gate.record_errors(changed), key)

    def test_connectivity_queue_and_bounds_mutations(self):
        source = (gate.ROOT / gate.SOURCE).read_text()
        for old, new in [('for dz in -1...1', 'for dz in 0...1'),
                         ('for dy in -1...1', 'for dy in 0...1'),
                         ('max(0, x - 1)', 'max(0, x)'),
                         ('end % nx + 1', 'end % nx'),
                         ('queue.append(Int32(first))', 'queue.append(Int32(index))'),
                         ('try Task.checkCancellation()', '()'),
                         ('result.labels[index] = label', 'result.labels[index] = 1')]:
            self.assertIn(old, source)
            self.assertTrue(gate.span_errors(source.replace(old, new)), old)

    def test_public_classification_is_frozen(self):
        old = gate.command(gate.ROOT, 'git', 'show', gate.BASE + ':' + gate.CALLER).stdout
        current = (gate.ROOT / gate.CALLER).read_text()
        self.assertEqual(gate.caller_errors(old, current), [])
        self.assertTrue(gate.caller_errors(old, current.replace('policy.calibratedThreshold', '0')))
