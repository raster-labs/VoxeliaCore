# SPDX-License-Identifier: MIT
import subprocess
import sys
import unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_context_check as check

class ContextBoundaryTests(unittest.TestCase):
    def setUp(self):
        self.sources = {p: (check.ROOT / p).read_text()
                        for p in [check.CONTEXT, check.SESSION, check.OBSERVERS, check.EXECUTOR]}

    def test_one_generic_resource_owner(self):
        self.assertEqual(check.source_errors(self.sources), [])
        for path, token in [(check.SESSION, 'try MetalVolumeExecutor()'),
                            (check.CONTEXT, 'device.makeBuffer()'),
                            (check.CONTEXT, 'import VoxeliaMedical'),
                            (check.OBSERVERS, 'Task.detached {}')]:
            changed = dict(self.sources)
            changed[path] += '\n' + token
            self.assertTrue(check.source_errors(changed))

    def test_observer_and_source_drains_are_required(self):
        for path, token in [(check.CONTEXT, 'await executor.drainPresentationObservations()'),
                            (check.CONTEXT, 'try await residency.close()'),
                            (check.SESSION, 'await executor.drainPresentationObservations(for: sessionIdentity)'),
                            (check.OBSERVERS, 'await entry.task.value'),
                            (check.EXECUTOR, 'guard !Task.isCancelled else { return }')]:
            changed = dict(self.sources)
            changed[path] = changed[path].replace(token, 'removed')
            self.assertTrue(check.source_errors(changed))

    def test_volume_arithmetic_and_strict_evidence_are_preserved(self):
        before = subprocess.check_output(['git', 'show', check.ENTRY + ':' + check.EXECUTOR],
                                         cwd=check.ROOT, text=True)
        source = self.sources[check.EXECUTOR]
        self.assertEqual(check.execution_errors(before, source), [])
        for old, new in [('for _ in 0..<250 {', 'for _ in 0..<4 {'),
                         ('throw MetalContractError.presentationTimeout', 'presentedSeconds = CACurrentMediaTime()'),
                         ('encoder.drawPrimitives(type: .triangle', 'encoder.drawPrimitives(type: .line')]:
            self.assertTrue(check.execution_errors(before, source.replace(old, new, 1)))

if __name__ == '__main__': unittest.main()
