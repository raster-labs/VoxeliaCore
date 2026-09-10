#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_volume_masking_check as gate


class VolumeMaskGateTests(unittest.TestCase):
    def test_live_contract(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_frozen_graph_sampler_and_history(self):
        for path in ['Package.swift', 'Sources/VoxeliaImaging/CategoricalLabelVolume.swift',
                     'Sources/VoxeliaImaging/BinaryVoxelMask.swift', 'Sources/VoxeliaImaging/CategoricalVolumeSampling.swift',
                     'Tools/consolidation_categorical_fields_check.py']:
            self.assertTrue(gate.inventory_errors([path]))

    def test_no_adoption_or_qualification_claim(self):
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        for key in ['sourceCopiedFromLegacy', 'sourceSamplesChanged', 'rendererAdded', 'productAdopted',
                    'inputProfileExpanded', 'acceptanceClaim', 'releaseClaim']:
            self.assertTrue(gate.record_errors(dict(record, **{key: True})))
        for key in ['packedMasks', 'sharedResidency', 'originalWorldGeometry']:
            self.assertTrue(gate.record_errors(dict(record, **{key: False})))

    def test_sampling_ownership_and_cleanup_mutations(self):
        sources = {Path(p).name: (gate.ROOT / p).read_text() for p in gate.PRODUCTION if p.endswith(('.swift', '.metal'))}
        self.assertEqual(gate.source_errors(sources), [])
        for file, token in [
            ('RenderVolumeMasking.swift', 'masks.allSatisfy({ $0.geometry == first.geometry })'),
            ('RenderVolumeMasking.swift', 'bytes.partialValue <= maximumPackedBytes'),
            ('MetalVolumeExecutor.swift', 'try? await residency.release(maskUseToken)'),
            ('MetalVolumeExecutor.swift', 'request.scene.masking?.appearances.isEmpty == false ? nil : blockRanges'),
            ('MetalVolumeResidency.swift', 'preflightImmutableField(source, slot: .maskData(source.identity))'),
            ('VoxeliaVolume.metal', 'maskIndex < float3(maskDimensions) - 0.5f'),
            ('VoxeliaVolume.metal', 'maskIndex - lower >= 0.5f'),
            ('VoxeliaVolume.metal', 'classified.w *= scalar.coverage')]:
            with self.subTest(token=token):
                self.assertIn(token, sources[file])
                changed = dict(sources); changed[file] = changed[file].replace(token, 'bypass', 1)
                self.assertTrue(gate.source_errors(changed))

    def test_throwing_negation_is_not_forced_try(self):
        sources = {Path(p).name: (gate.ROOT / p).read_text() for p in gate.PRODUCTION if p.endswith(('.swift', '.metal'))}
        self.assertIn('try !maskSampler', sources['ReferenceVolumeRenderer.swift'])
        self.assertEqual(gate.source_errors(sources), [])
        sources['ReferenceVolumeRenderer.swift'] += '\nlet invalid = try! unavailable()\n'
        self.assertTrue(gate.source_errors(sources))

    def test_old_witnesses_only_align_refusal_counts(self):
        for name in gate.ALIGNMENT:
            path = 'Tests/VoxeliaCoreFoundationTests/' + name
            result = gate.command(gate.ROOT, 'git', 'show', gate.BASE + ':' + path)
            self.assertEqual(result.returncode, 0)
            source = (gate.ROOT / path).read_text()
            self.assertEqual(gate.alignment_errors(name, result.stdout, source), [])
            self.assertTrue(gate.alignment_errors(name, result.stdout, source.replace('#expect(', 'bypass(', 1)))


if __name__ == '__main__': unittest.main()
