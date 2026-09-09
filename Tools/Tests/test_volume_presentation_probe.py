# SPDX-License-Identifier: MIT
import copy
import sys
import unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import plane_presentation_probe as probe


class VolumeProbeEvidenceTests(unittest.TestCase):
    def record(self, evidence):
        return dict(onGlass=True, presentedNanoseconds=42, transientAllocations=4,
            transientReleases=4, sourcePublications=1, recordedFrames=4, warmupEvidence='scheduled',
            terminalReservations=0, terminalResidentBytes=0, terminalSourceAllocations=0,
            volumeSession=dict(interactiveEvidence=evidence, actualInteractiveTimestamp=True,
                settledEvidence='onGlass', requestedEvidencePreserved=True,
                resizePreservedSource=True, everyFrameReleasedFourBuffers=True))

    def test_both_requested_evidence_modes_require_actual_display(self):
        for scenario, evidence in [('volume-strict', 'onGlass'), ('volume-scheduled', 'scheduled')]:
            record = self.record(evidence)
            self.assertEqual(probe.errors(record, scenario), [])
            for key in record['volumeSession']:
                mutated = copy.deepcopy(record)
                del mutated['volumeSession'][key]
                self.assertTrue(probe.errors(mutated, scenario), key)
            for key in ['actualInteractiveTimestamp', 'resizePreservedSource', 'everyFrameReleasedFourBuffers']:
                for value in [False, 1, 'true']:
                    mutated = copy.deepcopy(record)
                    mutated['volumeSession'][key] = value
                    self.assertTrue(probe.errors(mutated, scenario))

    def test_records_cannot_be_substituted_between_scenarios(self):
        self.assertTrue(probe.errors(self.record('scheduled'), 'volume-strict'))
        self.assertTrue(probe.errors(self.record('onGlass'), 'volume-scheduled'))
        self.assertTrue(probe.errors(self.record('onGlass'), 'plane'))
        self.assertTrue(probe.errors(self.record('onGlass'), 'unknown'))
        record = self.record('onGlass')
        record['recordedFrames'] = 2
        self.assertTrue(probe.errors(record, 'volume-strict'))


if __name__ == '__main__': unittest.main()
