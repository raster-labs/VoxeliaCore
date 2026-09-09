# SPDX-License-Identifier: MIT
import sys
import unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import plane_presentation_probe as check

class SharedProbeEvidenceTests(unittest.TestCase):
    def test_each_view_requires_actual_evidence_and_context_must_drain(self):
        record = dict(onGlass=True, presentedNanoseconds=3, warmupEvidence='scheduled', transientAllocations=4,
          transientReleases=4, sourcePublications=1, recordedFrames=5, terminalReservations=0,
          terminalResidentBytes=0, terminalSourceAllocations=0,
          sharedContext=dict(firstViewNanoseconds=1, secondViewNanoseconds=2, survivingViewNanoseconds=3,
            sourceAllocationsBeforeClose=1, observersAfterFirstClose=0, observersAfterContextClose=0,
            sessionsAfterContextClose=0, everyFrameReleasedFourBuffers=True))
        self.assertEqual(check.errors(record, 'shared-context'), [])
        for key in record['sharedContext']:
            changed = dict(record, sharedContext={**record['sharedContext'], key: None})
            self.assertTrue(check.errors(changed, 'shared-context'))
        self.assertTrue(check.errors(record, 'volume-strict'))

if __name__ == '__main__': unittest.main()
