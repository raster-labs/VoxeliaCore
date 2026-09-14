#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Viewport boundary mutations complement independent numerical Swift fixtures."""
import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_viewport_check as gate


class ViewportBoundaryTests(unittest.TestCase):
    def setUp(self):
        self.point = (gate.ROOT / gate.POINT).read_text()
        self.viewport = (gate.ROOT / gate.VIEWPORT).read_text()

    def test_current_geometry_has_only_generic_dependencies(self):
        self.assertEqual(gate.source_errors(self.point, self.viewport), [])
        for module in ['VoxeliaMedical', 'DICOMAdapter', 'OneRender', 'CoreGraphics', 'AppKit', 'Metal']:
            with self.subTest(module=module):
                self.assertTrue(gate.source_errors(self.point, self.viewport + '\nimport ' + module))
                self.assertTrue(gate.source_errors(self.point + '\nimport ' + module, self.viewport))

    def test_non_geometric_ownership_and_approximate_quarter_turns_refuse(self):
        for code in ['let sample: Hounsfield', 'let image: CGImage', 'let work = Task {}',
                     'makeBuffer()', 'sin(angle)', 'cos(angle)']:
            with self.subTest(code=code):
                self.assertTrue(gate.source_errors(self.point, self.viewport + '\n' + code))

    def test_invalid_admission_cannot_be_silently_removed(self):
        for token in ['magnification.isFinite', 'magnification > 0', 'Double(exactly: columns)',
                      'Double(exactly: rows)', 'physicalWidth.isFinite', 'physicalHeight.isFinite',
                      'pixelsPerUnit.isFinite', '(1 / pixelsPerUnit).isFinite']:
            with self.subTest(token=token):
                self.assertTrue(gate.source_errors(self.point, self.viewport.replace(token, 'removed')))
        for coordinate in ['x', 'y']:
            source = self.point.replace('canonicalFinite(' + coordinate, 'other(' + coordinate)
            self.assertTrue(gate.source_errors(source, self.viewport))

    def test_request_identity_and_depth_axis_are_required(self):
        for token in ['referenceGrid.contentIdentity', 'grid.contentIdentity', 'magnification)',
                      'translation.x)', 'translation.y)', 'quarterTurn.rawValue)',
                      'UInt8(reflectColumns ? 1 : 0)', 'UInt8(reflectRows ? 1 : 0)', 'zAxis: reference.frame.zAxis']:
            with self.subTest(token=token):
                self.assertTrue(gate.source_errors(self.point, self.viewport.replace(token, 'removed')))

    def test_preserved_authorities_cannot_be_edited_or_removed(self):
        before = {'Sources/Existing.swift': b'numerical authority', 'Tests/Existing.swift': b'oracle'}
        self.assertEqual(gate.preserved_errors(before, before), [])
        for name in before:
            changed = dict(before)
            changed[name] = b'different'
            self.assertTrue(gate.preserved_errors(before, changed))
            del changed[name]
            self.assertTrue(gate.preserved_errors(before, changed))

    def test_scope_cannot_claim_adoption_or_qualification(self):
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        self.assertEqual(gate.record_errors(record), [])
        for key in ['sourceCopiedFromLegacy', 'qualificationClaim', 'liveProductAdoptionClaim', 'legacyDecommissioningClaim']:
            self.assertTrue(gate.record_errors(dict(record, **{key: True})))
        self.assertTrue(gate.record_errors(dict(record, entryCoreRevision='main')))


if __name__ == '__main__':
    unittest.main()
