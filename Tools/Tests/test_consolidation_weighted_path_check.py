#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_weighted_path_check as gate


class WeightedPathGateTests(unittest.TestCase):
    def originals(self):
        return {Path(p).name: (gate.ROOT / p).read_text() for p in gate.PRODUCTION}

    def test_live_candidate(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_predecessor_sources_and_graph_are_immutable(self):
        for path in ['Package.swift', 'Sources/VoxeliaSpatial/ExactBinary.swift',
                     'Sources/VoxeliaImaging/BinaryMaskDistanceTransform.swift',
                     'Tests/VoxeliaCoreFoundationTests/BinaryMaskDistanceTests.swift',
                     'Tools/consolidation_mask_distance_check.py', 'Shaders/VoxeliaVolume.metal']:
            self.assertTrue(gate.inventory_errors([path]))

    def test_no_downstream_or_qualification_claim(self):
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        for key, value in record.items():
            if isinstance(value, bool):
                with self.subTest(key=key):
                    self.assertTrue(gate.record_errors(dict(record, **{key: not value})))

    def test_domain_neutral_imports(self):
        for module in ['VoxeliaMedical', 'DICOMAdapter', 'OneRender', 'Metal', 'SwiftUI']:
            sources = self.originals()
            sources['WeightedVoxelPathExtraction.swift'] += '\nimport ' + module + '\n'
            self.assertTrue(gate.source_errors(sources))

    def test_admission_identity_cost_and_queue_mutations(self):
        originals = self.originals()
        self.assertEqual(gate.weighted_path_errors(originals), [])
        for name, tokens in gate.REQUIRED.items():
            for token in tokens:
                with self.subTest(name=name, token=token):
                    sources = {key: gate.compact(value) for key, value in originals.items()}
                    compact = gate.compact(token)
                    self.assertIn(compact, sources[name])
                    sources[name] = sources[name].replace(compact, 'MUTATED') + '\n/* ' + token + ' */\n'
                    self.assertTrue(gate.weighted_path_errors(sources))

    def test_source_platform_and_safety_guards(self):
        for transform in [lambda s: s.replace('#if !arch(arm64)', '#if false'),
                          lambda s: s.replace('// SPDX-License-Identifier: MIT', '// no license'),
                          lambda s: s + '\nlet value = try! operation()\n']:
            sources = {name: transform(value) for name, value in self.originals().items()}
            self.assertTrue(gate.source_errors(sources))


if __name__ == '__main__':
    unittest.main()
