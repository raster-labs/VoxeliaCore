#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import sys
from pathlib import Path
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_coordinates_check as gate

class CoordinateBoundaryTests(unittest.TestCase):
    def test_current_source_and_scope(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_domain_and_execution_are_rejected(self):
        source = (gate.ROOT / gate.SOURCE).read_text()
        for token in ['import VoxeliaMedical', 'import AppKit', 'let work = Task {}', 'storedInteger(at: 0)']:
            self.assertTrue(gate.source_errors(source + '\n' + token))

    def test_numerical_checks_are_required(self):
        source = (gate.ROOT / gate.SOURCE).read_text()
        for token in ['frame.origin.displacement(to: world)', ').inverted()', 'index.isFinite', 'Int(exactly:']:
            self.assertTrue(gate.source_errors(source.replace(token, 'removed')))

    def test_renderer_or_historical_change_is_outside_this_increment(self):
        self.assertTrue(gate.inventory_errors(['Sources/VoxeliaMetal/NewRenderer.swift']))
        self.assertTrue(gate.inventory_errors(['Package.swift']))

if __name__ == '__main__': unittest.main()
