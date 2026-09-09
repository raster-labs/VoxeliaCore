#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import subprocess
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_presentation_retry_check as gate

class PresentationRetryTests(unittest.TestCase):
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

    def test_retry_ownership_timing_and_actual_evidence(self):
        sources = {path: (gate.ROOT / path).read_text() for path in gate.SWIFT}
        before = {path: subprocess.check_output(['git', 'show', gate.BASE + ':' + path],
                  cwd=gate.ROOT, text=True) for path in gate.SWIFT}
        self.assertEqual(gate.source_errors(sources, before), [])
        for path, token in [(gate.FRAME, 'try Task.checkCancellation()'),
                (gate.FRAME, 'try await target.finish(drawableID: acquired.drawableID)'),
                (gate.FRAME, 'attempt.gpuDuration.nanoseconds'),
                (gate.FRAME, 'instant: retry.instant'),
                (gate.EXECUTOR, 'self == .initial ? 25 : 250'),
                (gate.EXECUTOR, 'throw MetalContractError.presentationTimeout'),
                (gate.PROBE, 'try await Task.sleep(for: .seconds(4))')]:
            with self.subTest(token=token):
                changed = dict(sources)
                self.assertIn(token, changed[path])
                changed[path] = changed[path].replace(token, '/* bypass */')
                self.assertTrue(gate.source_errors(changed, before))

if __name__ == '__main__': unittest.main()
