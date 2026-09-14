#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import subprocess
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_frame_presentation_check as check


class CommonFramePresentationCheckTests(unittest.TestCase):
    def test_only_presentation_transaction_changes(self):
        before = subprocess.check_output(
            ['git', 'show', check.ENTRY + ':' + check.EXECUTOR], cwd=check.ROOT, text=True)
        current = (check.ROOT / check.EXECUTOR).read_text()
        self.assertEqual(check.executor_errors(before, current), [])
        for old, new in [('private func renderResidentForPresentation(', 'private func changedKernel('),
                         ('usesTargetScheduledFallback: true', 'usesTargetScheduledFallback: false'),
                         ('try await unsafe presentCompletedFrame(', 'try await unsafe alternatePresenter(')]:
            self.assertIn(old, current)
            self.assertTrue(check.executor_errors(before, current.replace(old, new, 1)))

    def test_authority_and_error_cleanup(self):
        source = (check.ROOT / check.PRESENTER).read_text()
        self.assertEqual(check.presenter_errors(source), [])
        for token in ['executionGate.outputDecision(', 'abandonPresentationCommit(committedPermit)',
                      'await target.invalidate()', 'evidence: presentation.evidence',
                      'expectedDeviceRegistryID: deviceRegistryID', 'try Task.checkCancellation()']:
            self.assertIn(token, source)
            self.assertTrue(check.presenter_errors(source.replace(token, 'removed', 1)))

    def test_no_parallel_owner_or_public_resource_escape(self):
        source = (check.ROOT / check.PRESENTER).read_text()
        for addition in ['\nimport VoxeliaMedical', '\nactor OtherOwner {}',
                         '\npublic let buffer: MTLBuffer', '\nlet gate = LatestWinsExecutionGate()',
                         '\nledger.release(permit)', '\nCGImage(...)']:
            self.assertTrue(check.presenter_errors(source + addition))


if __name__ == '__main__':
    unittest.main()
