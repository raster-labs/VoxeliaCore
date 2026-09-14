# SPDX-License-Identifier: MIT
import subprocess
import sys
import unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_presentation_evidence_check as check


class ActualPresentationCheckTests(unittest.TestCase):
    def before(self, path):
        return subprocess.check_output(['git', 'show', check.ENTRY + ':' + path], cwd=check.ROOT, text=True)

    def test_no_automatic_fallback_and_preserved_execution(self):
        for path in [check.EXECUTOR, check.FRAME, check.TARGET, check.SESSION, check.EVIDENCE]:
            before = self.before(path)
            current = (check.ROOT / path).read_text()
            self.assertEqual(check.source_errors(path, before, current), [])
            self.assertTrue(check.source_errors(path, before, current + '\nimport VoxeliaMedical'))
            if path != check.EVIDENCE:
                self.assertTrue(check.source_errors(path, before, before))

    def test_explicit_session_selection_and_timestamp_refusal(self):
        cases = [
            (check.EXECUTOR, 'throw MetalContractError.presentationTimeout', 'presentedSeconds = CACurrentMediaTime()'),
            (check.EXECUTOR, 'for _ in 0..<250 {', 'for _ in 0..<4 {'),
            (check.FRAME, 'guard evidence == .scheduled', 'guard true'),
            (check.SESSION, 'presentationEvidence: RenderPresentationEvidence? = nil',
                            'presentationEvidence: RenderPresentationEvidence? = .scheduled'),
        ]
        for path, old, new in cases:
            source = (check.ROOT / path).read_text()
            self.assertIn(old, source)
            self.assertTrue(check.source_errors(path, self.before(path), source.replace(old, new, 1)))

    def test_historical_bodies_preserved_and_current_proof_positive(self):
        historical = (check.ROOT / check.HISTORICAL_TEST).read_text()
        probe = (check.ROOT / check.VOLUME_PROBE).read_text()
        before = self.before(check.HISTORICAL_TEST)
        self.assertEqual(check.witness_errors(before, historical, probe), [])
        self.assertTrue(check.witness_errors(before, historical.replace('beforeClose.residency', 'removed'), probe))
        for token in ['guard actualInteractive else', 'closed.resources.activeReservationCount == 0',
                      'beforeClose.residency.lifetimeReuseCount == 4', 'frames.allSatisfy(releasedFourBuffers)']:
            self.assertIn(token, probe)
            self.assertTrue(check.witness_errors(before, historical, probe.replace(token, 'removed', 1)))

    def test_probe_cannot_supply_host_time_or_render_outside_core(self):
        historical = (check.ROOT / check.HISTORICAL_TEST).read_text()
        probe = (check.ROOT / check.VOLUME_PROBE).read_text()
        for token in ['CACurrentMediaTime()', 'nextDrawable()', 'makeCommandQueue()', 'import VoxeliaValidation']:
            self.assertTrue(check.witness_errors(self.before(check.HISTORICAL_TEST), historical, probe + '\n' + token))


if __name__ == '__main__': unittest.main()
