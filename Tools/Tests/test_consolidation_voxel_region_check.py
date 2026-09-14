# SPDX-License-Identifier: MIT
import copy
import json
from pathlib import Path
import subprocess
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_voxel_region_check as gate


class VoxelRegionCheckerTests(unittest.TestCase):
    def test_reviewed_candidate(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_inventory_rejects_other_source_or_test_changes(self):
        self.assertEqual(gate.inventory_errors(gate.ALLOWED), [])
        for path in ['Sources/VoxeliaStorage/ByteStorage.swift', 'Tests/RemovedSafetyTest.swift', 'Package.resolved']:
            self.assertTrue(gate.inventory_errors(gate.ALLOWED | {path}))

    def test_graph_allows_only_the_explicit_acyclic_edge(self):
        before = subprocess.check_output(['git', 'show', gate.BASE + ':Package.swift'], cwd=gate.ROOT, text=True)
        after = (gate.ROOT / 'Package.swift').read_text()
        self.assertEqual(gate.package_errors(before, after), [])
        self.assertTrue(gate.package_errors(before, before))
        self.assertTrue(gate.package_errors(before, after.replace('dependencies: [],', 'dependencies: ["Medical"],')))

    def test_scope_and_qualification_cannot_be_promoted(self):
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        self.assertEqual(gate.record_errors(record), [])
        for key in ['sourceCopiedFromLegacy', 'sourceSamplesChanged', 'rendererAdded', 'inputProfileExpanded', 'acceptanceClaim', 'releaseClaim', 'shaderChanged']:
            changed = copy.deepcopy(record)
            changed[key] = not changed[key]
            self.assertTrue(gate.record_errors(changed), key)

    def test_lattice_identity_flag_and_accounting_mutations(self):
        paths = ['Shaders/VoxeliaVolume.metal', 'Sources/VoxeliaCPU/ReferenceVolumeRenderer.swift',
                 'Sources/VoxeliaRendering/RenderScene.swift', 'Sources/VoxeliaInteraction/InteractionRenderState.swift',
                 'Sources/VoxeliaMetal/MetalVolumeExecutor.swift']
        original = [gate.compact((gate.ROOT / p).read_text()) for p in paths]
        self.assertEqual(gate.execution_errors(*original), [])
        for index, before, after in [
            (0, 'travelled+=sampleLength;continue;', 'travelled=0;continue;'),
            (0, 'hasStoredValueExclusion=(sampleOptions&1u)!=0u', 'hasStoredValueExclusion=sampleOptions>0u'),
            (0, 'hasRegion=(sampleOptions&2u)!=0u', 'hasRegion=false'),
            (1, 'tryregion?.requireDimensions(volume.layout.dimensions)', ''),
            (2, 'encoder.append("voxel-region.v1")', ''),
            (3, 'ifletregion{encoder.append(region.contentIdentity)}', ''),
            (4, 'vectorRowCount:Self.vectorRowCount+(tryMetalVoxelRegion.rows(request.scene.region)).count', 'vectorRowCount:Self.vectorRowCount'),
            (4, '+(request.scene.region==nil?0:2)', '+0'),
        ]:
            with self.subTest(path=paths[index], token=before):
                changed = list(original)
                self.assertIn(before, changed[index])
                changed[index] = changed[index].replace(before, after, 1)
                self.assertTrue(gate.execution_errors(*changed))


if __name__ == '__main__':
    unittest.main()
