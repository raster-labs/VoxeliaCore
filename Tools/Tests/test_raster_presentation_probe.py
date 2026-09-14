# SPDX-License-Identifier: MIT
import copy
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import plane_presentation_probe as probe

class RasterPresentationEvidenceTests(unittest.TestCase):
    def record(self):
        return dict(onGlass=True, presentedNanoseconds=1, transientAllocations=4, transientReleases=4,
                    sourcePublications=1, recordedFrames=2, warmupEvidence='scheduled', terminalReservations=0,
                    terminalResidentBytes=0, terminalSourceAllocations=0,
                    raster=dict(rowCount=128, distinctRowOrigins=True, sourceBindingsMatched=True,
                                actualGeometryIdentityRetained=True))

    def test_valid_actual_raster_evidence(self):
        self.assertEqual([], probe.errors(self.record(), 'raster'))

    def test_missing_geometry_or_source_evidence_refuses(self):
        for key in self.record()['raster']:
            record = self.record()
            record['raster'].pop(key)
            with self.subTest(key=key): self.assertTrue(probe.errors(record, 'raster'))
        for key in ['distinctRowOrigins', 'sourceBindingsMatched', 'actualGeometryIdentityRetained']:
            record = self.record()
            record['raster'][key] = False
            with self.subTest(key=key): self.assertTrue(probe.errors(record, 'raster'))

    def test_plane_receipt_cannot_stand_in_for_raster(self):
        record = self.record()
        del record['raster']
        self.assertEqual([], probe.errors(record, 'plane'))
        self.assertTrue(probe.errors(record, 'raster'))

    def test_surface_and_lifetime_fields_remain_required(self):
        for key in ['onGlass', 'presentedNanoseconds', 'transientReleases', 'terminalResidentBytes', 'sourcePublications']:
            record = copy.deepcopy(self.record())
            record[key] = None
            with self.subTest(key=key): self.assertTrue(probe.errors(record, 'raster'))

if __name__ == '__main__': unittest.main()
