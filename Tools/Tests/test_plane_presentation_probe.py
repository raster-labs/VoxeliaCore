# SPDX-License-Identifier: MIT
import json
import subprocess
import sys
import unittest
from pathlib import Path
from unittest.mock import patch
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import plane_presentation_probe as probe


class PlaneProbeEvidenceTests(unittest.TestCase):
    def setUp(self):
        self.record = dict(onGlass=True, presentedNanoseconds=42, transientAllocations=4,
            transientReleases=4, sourcePublications=1, recordedFrames=2, warmupEvidence='scheduled',
            terminalReservations=0, terminalResidentBytes=0, terminalSourceAllocations=0)

    def test_positive_and_incomplete_records(self):
        self.assertEqual(probe.errors(self.record), [])
        for record in [None, [], {}, {'status': 'failed', 'error': 'presentationTimeout'}]:
            self.assertTrue(probe.errors(record))
        for key in self.record:
            record = self.record.copy()
            del record[key]
            self.assertTrue(probe.errors(record), key)

    def test_scheduled_zero_boolean_and_unbalanced_evidence_refuse(self):
        for key, values in [('onGlass', [False, 'true', 1]),
                            ('presentedNanoseconds', [0, -1, True, '42']),
                            ('warmupEvidence', ['onGlass', None]),
                            ('terminalResidentBytes', [1, False]),
                            ('transientReleases', [0, 3, 5])]:
            for value in values:
                self.assertTrue(probe.errors(dict(self.record, **{key: value})))

    def test_forced_failure_exit_status_cannot_be_a_signal_or_success(self):
        for status in [0, -5, 133]:
            result = subprocess.CompletedProcess([], status, '{"status":"failed","error":"activationUnavailable"}', '')
            with patch.object(probe.subprocess, 'run', return_value=result):
                with self.assertRaises(ValueError): probe.verify_failure_reporting(Path('/synthetic-probe'))

    def test_forced_failure_json_must_match_each_error(self):
        def correct(command, **kwargs):
            return subprocess.CompletedProcess(command, 1,
                json.dumps({'status': 'failed', 'error': command[-1]}), '')
        with patch.object(probe.subprocess, 'run', side_effect=correct):
            probe.verify_failure_reporting(Path('/synthetic-probe'))
        result = subprocess.CompletedProcess([], 1, '{"status":"pass"}', '')
        with patch.object(probe.subprocess, 'run', return_value=result):
            with self.assertRaises(ValueError): probe.verify_failure_reporting(Path('/synthetic-probe'))


if __name__ == '__main__': unittest.main()
