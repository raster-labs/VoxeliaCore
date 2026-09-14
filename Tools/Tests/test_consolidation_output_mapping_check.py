#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_output_mapping_check as gate

class OutputMappingGateTests(unittest.TestCase):
    def sources(self):
        return {Path(p).name: (gate.ROOT / p).read_text() for p in gate.PRODUCTION if p.endswith(('.swift', '.metal'))}

    def test_live(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_boundaries(self):
        for path in ['Package.swift', 'Sources/VoxeliaImaging/ScalarVolumeSampler.swift',
                     'Sources/VoxeliaMetal/MetalPlaneMasking.swift',
                     'Tools/consolidation_plane_precision_check.py']:
            self.assertTrue(gate.inventory_errors([path]))

    def test_numerical_and_admission_invariants(self):
        sources = self.sources()
        mutations = {
            'ScalarDisplayPipeline.swift': ['encoder.append(precedingIdentity)',
                'encoder.append(outputMapping.contentIdentity)', 'contentIdentity = precedingIdentity',
                'let output = try postLookup?.apply(to: mapped) ?? mapped',
                'return try outputMapping?.apply(to: output) ?? output'],
            'MetalScalarPlaneExecutor.swift': ['pipelines.contains { $0.outputMapping != nil }',
                'controls[2].w |= 0x200', 'descriptions.append(pipeline.outputMapping)',
                'Self.product(rows.count, 16)', 'Self.product(controls.count, 16)'],
            'VoxeliaVolume.metal': ['(counts[2].w & 0x200u) != 0u ? 3u : 2u',
                'channel * stageCount', 'counts[5 + stage]',
                'vectors + 6u + counts[2].x * planeDisplayStageCount(counts)',
                'const uint stages = counts[2].x * planeDisplayStageCount(counts)']}
        for name, tokens in mutations.items():
            for token in tokens:
                with self.subTest(token=token):
                    self.assertIn(token, sources[name])
                    changed = dict(sources)
                    changed[name] = changed[name].replace(token, '/* ' + token + ' */')
                    self.assertTrue(gate.source_errors(changed))

    def test_scope(self):
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        for key, value in record.items():
            if isinstance(value, bool):
                self.assertTrue(gate.record_errors(dict(record, **{key: not value})))

    def test_domain_boundary(self):
        for token in ['import VoxeliaMedical', 'import DICOMAdapter', 'import OneRender', 'fatalError()']:
            sources = self.sources();sources['ScalarDisplayPipeline.swift'] += '\n' + token
            self.assertTrue(gate.source_errors(sources))

if __name__ == '__main__': unittest.main()
