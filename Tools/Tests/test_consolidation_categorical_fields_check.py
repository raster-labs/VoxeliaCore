#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_categorical_fields_check as gate


class CategoricalFieldsGateTests(unittest.TestCase):
    def test_live_contract(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_prior_sources_graph_and_backends_stay_frozen(self):
        for path in ['Package.swift', 'Sources/VoxeliaImaging/ScalarVolumeSampler.swift',
                     'Sources/VoxeliaCPU/ReferenceVolumeRenderer.swift', 'Shaders/VoxeliaVolume.metal',
                     'Tools/consolidation_volume_clipping_check.py']:
            self.assertTrue(gate.inventory_errors([path]))

    def test_no_adoption_or_domain_claim(self):
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        for key in ['sourceCopiedFromLegacy', 'shaderChanged', 'rendererAdded', 'activeSegmentationMade',
                    'inputProfileExpanded', 'acceptanceClaim', 'releaseClaim']:
            self.assertTrue(gate.record_errors(dict(record, **{key: True})))
        self.assertTrue(gate.record_errors(dict(record, packedMasks=False)))

    def test_categorical_and_geometry_invariants(self):
        sources = {Path(p).name: (gate.ROOT / p).read_text() for p in gate.NEW if p.startswith('Sources/')}
        self.assertEqual(gate.source_errors(sources), [])
        for file, token in [('CategoricalLabelVolume.swift', '!layout.encoding.isSigned'),
            ('CategoricalLabelVolume.swift', 'counts.count < maximumDistinctLabels'),
            ('BinaryVoxelMask.swift', 'guard geometry == other.geometry else'),
            ('BinaryVoxelMask.swift', 'packedBits.byte(at: expected - 1) & ~finalMask == 0'),
            ('BinaryVoxelMask.swift', 'try Self.requireBudget(storage.count, budget: budget)'),
            ('CategoricalVolumeSampling.swift', 'index.x < Double(size.x) - 0.5'),
            ('CategoricalVolumeSampling.swift', 'encoder.append(value != nil)'),
            ('CategoricalVolumeSampling.swift', 'MemoryLayout<UInt32?>.stride')]:
            with self.subTest(token=token):
                self.assertIn(token, sources[file])
                changed = dict(sources); changed[file] = changed[file].replace(token, 'bypass', 1)
                self.assertTrue(gate.source_errors(changed))

    def test_refusal_alignment_keeps_historical_assertions(self):
        for path in gate.ALIGNMENT:
            result = gate.command(gate.ROOT, 'git', 'show', gate.BASE + ':' + path)
            self.assertEqual(result.returncode, 0)
            expected = gate.aligned_predecessor(path, result.stdout)
            self.assertEqual((gate.ROOT / path).read_text(), expected)
            self.assertEqual(gate.alignment_errors(path, result.stdout, expected), [])
            token = '#expect(' if '#expect(' in expected else 'case'
            self.assertIn(token, expected)
            self.assertTrue(gate.alignment_errors(path, result.stdout, expected.replace(token, 'bypass(', 1)))


if __name__ == '__main__': unittest.main()
