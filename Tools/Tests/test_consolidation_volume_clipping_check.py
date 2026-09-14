# SPDX-License-Identifier: MIT
import copy
import json
from pathlib import Path
import subprocess
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_volume_clipping_check as gate


class VolumeClippingCheckerTests(unittest.TestCase):
    def test_reviewed_candidate(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_inventory_rejects_other_source_or_test_changes(self):
        self.assertEqual(gate.inventory_errors(gate.ALLOWED), [])
        for path in ['Sources/VoxeliaStorage/ByteStorage.swift', 'Tests/RemovedSafetyTest.swift', 'Package.resolved', 'Package.swift']:
            self.assertTrue(gate.inventory_errors(gate.ALLOWED | {path}))

    def test_graph_is_unchanged(self):
        before = subprocess.check_output(['git', 'show', gate.BASE + ':Package.swift'], cwd=gate.ROOT, text=True)
        after = (gate.ROOT / 'Package.swift').read_text()
        self.assertEqual(gate.package_errors(before, after), [])
        self.assertTrue(gate.package_errors(before, after + '\n'))

    def test_scope_and_qualification_cannot_be_promoted(self):
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        self.assertEqual(gate.record_errors(record), [])
        for key in ['sourceCopiedFromLegacy', 'sourceSamplesChanged', 'rendererAdded', 'inputProfileExpanded', 'acceptanceClaim', 'releaseClaim', 'shaderChanged']:
            changed = copy.deepcopy(record)
            changed[key] = not changed[key]
            self.assertTrue(gate.record_errors(changed), key)

    def test_lattice_identity_flags_and_accounting_mutations(self):
        paths = ['Shaders/VoxeliaVolume.metal', 'Sources/VoxeliaCPU/ReferenceVolumeRenderer.swift',
                 'Sources/VoxeliaRendering/RenderScene.swift', 'Sources/VoxeliaInteraction/InteractionRenderState.swift',
                 'Sources/VoxeliaMetal/MetalVolumeExecutor.swift']
        original = [gate.compact((gate.ROOT / p).read_text()) for p in paths]
        self.assertEqual(gate.execution_errors(*original), [])
        for index, before, after in [
            (0, 'hasClipping=(sampleOptions&4u)!=0u', 'hasClipping=false'),
            (0, 'vectors+10u+(hasRegion?2u:0u)', 'vectors+10u'),
            (0, 'hasStoredValueExclusion=(sampleOptions&1u)!=0u', 'hasStoredValueExclusion=sampleOptions>0u'),
            (1, 'ifletclipping,try!clipping.contains(point){travelled+=sampleLengthcontinue}', 'ifletclipping,try!clipping.contains(point){travelled=0;continue}'),
            (1, 'region:region,clipping:clipping', 'region:region'),
            (2, 'encoder.append("volume-clipping.v1")', ''),
            (2, 'self.clipping=clipping', 'self.clipping=nil'),
            (3, 'ifletclipping{encoder.append(clipping.contentIdentity)}', ''),
            (4, '+(tryMetalVolumeClipping.rows(request.scene.clipping,origin:request.scene.volume.geometry.frame.origin)).count', ''),
            (4, '+(request.scene.clipping==nil?0:4)', '+0'),
            (4, '+(tryMetalVolumeClipping.rows(request.scene.clipping,origin:geometry.frame.origin))', ''),
        ]:
            with self.subTest(path=paths[index], token=before):
                changed = list(original)
                self.assertIn(before, changed[index])
                changed[index] = changed[index].replace(before, after, 1)
                self.assertTrue(gate.execution_errors(*changed))


if __name__ == '__main__':
    unittest.main()
