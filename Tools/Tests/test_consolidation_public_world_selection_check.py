#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_public_world_selection_check as gate


class PublicWorldSelectionGateTests(unittest.TestCase):
    def test_live_candidate(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_kernels_graph_and_prior_tests_are_immutable(self):
        for path in ['Package.swift', 'Sources/VoxeliaImaging/NearestWorldVoxelProjection.swift',
                     'Sources/VoxeliaSpatial/ExactBinary.swift',
                     'Sources/VoxeliaImaging/WeightedVoxelPathExtraction.swift',
                     'Tests/VoxeliaCoreFoundationTests/ScalarWorldNearestBoundaryTests.swift',
                     'Tools/consolidation_weighted_path_check.py', 'Shaders/VoxeliaVolume.metal']:
            self.assertTrue(gate.inventory_errors([path]))

    def test_no_downstream_or_qualification_claim(self):
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        for key, value in record.items():
            if isinstance(value, bool):
                self.assertTrue(gate.record_errors(dict(record, **{key: not value})))

    def test_only_visibility_may_change(self):
        path = 'Sources/VoxeliaImaging/ScalarVolumeSampler.swift'
        previous = gate.command(gate.ROOT, 'git', 'show', gate.BASE + ':' + path).stdout
        current = (gate.ROOT / path).read_text()
        self.assertEqual(gate.selection_errors(current, previous), [])
        for old, new in [('public ' + gate.SIGNATURE, 'package ' + gate.SIGNATURE),
                         ('worldNearest.indices(at: point, hint: try? coordinates.indexPosition(of: point))',
                          'nearestVoxelIndices(at: try! voxelIndex(ofWorldPoint: point))'),
                         ('component >= 0', 'component > 0')]:
            self.assertIn(old, current)
            self.assertTrue(gate.selection_errors(current.replace(old, new), previous))

    def test_external_client_uses_only_public_surface(self):
        original = (gate.ROOT / 'Tools/Fixtures/WorldVoxelSelectionClient.swift').read_text()
        self.assertEqual(gate.client_errors(original), [])
        for source in [original.replace('import VoxeliaImaging', '@testable import VoxeliaImaging'),
                       original.replace('atWorldPoint: point', 'at: point'), original + '\nimport VoxeliaMedical\n']:
            self.assertTrue(gate.client_errors(source))

    def test_domain_platform_and_safety_guards(self):
        original = (gate.ROOT / 'Sources/VoxeliaImaging/ScalarVolumeSampler.swift').read_text()
        for source in [original + '\nimport VoxeliaMedical\n', original + '\nimport DICOMAdapter\n',
                       original.replace('#if !arch(arm64)', '#if false'),
                       original.replace('// SPDX-License-Identifier: MIT', '// none'),
                       original + '\nlet x = try! unsafeCall()\n']:
            self.assertTrue(gate.source_errors({'ScalarVolumeSampler.swift': source}))


if __name__ == '__main__':
    unittest.main()
