#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import subprocess
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_context_readback_check as gate

class ContextReadbackTests(unittest.TestCase):
    def test_live_contract(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_no_parallel_renderer_or_graph_expansion(self):
        for path in ['Package.swift', 'Sources/VoxeliaMetal/New.swift', 'Shaders/VoxeliaVolume.metal',
                     'Tools/consolidation_image_planes_check.py']:
            self.assertTrue(gate.inventory_errors([path]))

    def test_no_qualification_claim(self):
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        for key in ['sourceCopiedFromLegacy', 'shaderChanged', 'rendererAdded', 'acceptanceClaim', 'releaseClaim']:
            self.assertTrue(gate.record_errors(dict(record, **{key: True})))

    def test_shared_ownership_and_terminal_checks_cannot_be_bypassed(self):
        source = (gate.ROOT / gate.SOURCE).read_text()
        before = subprocess.check_output(['git', 'show', gate.BASE + ':' + gate.SOURCE], cwd=gate.ROOT, text=True)
        self.assertEqual(gate.source_errors(source, before), [])
        start = source.index('  /// Explicit offscreen execution using this context')
        end = source.index('  /// Eviction is an explicit source-owner operation;')
        operation = source[start:end]
        for token in ['try Task.checkCancellation()', 'try beginSourceOperation()',
                      'defer { finishSourceOperation() }', 'try requireOpen()',
                      'residency: residency', 'ledger: ledger', 'maximumSampleCount: maximumSampleCount']:
            with self.subTest(token=token):
                altered = source[:start] + operation.replace(token, '/* bypass */', 1) + source[end:]
                self.assertTrue(gate.source_errors(altered, before))
        self.assertTrue(gate.source_errors(source.replace('await session.closeAndDrain()', 'await other.closeAndDrain()'), before))

if __name__ == '__main__': unittest.main()
