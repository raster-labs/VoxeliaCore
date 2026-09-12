#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_mask_distance_check as gate


class MaskDistanceGateTests(unittest.TestCase):
    def originals(self):
        return {Path(p).name: (gate.ROOT / p).read_text() for p in gate.PRODUCTION}

    def test_live_candidate(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_predecessor_sources_and_graph_are_immutable(self):
        for path in ['Package.swift', 'Sources/VoxeliaSpatial/ExactBinary.swift',
                     'Sources/VoxeliaImaging/BinaryVoxelMask.swift',
                     'Tests/VoxeliaCoreFoundationTests/PolylineSmoothingTests.swift',
                     'Tools/consolidation_smoothing_check.py', 'Shaders/VoxeliaVolume.metal']:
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
            sources['BinaryMaskDistanceTransform.swift'] += '\nimport ' + module + '\n'
            self.assertTrue(gate.source_errors(sources))

    def test_admission_identity_and_exact_order_mutations(self):
        originals = self.originals()
        self.assertEqual(gate.distance_errors(originals), [])
        mutations = [
            ('BinaryMaskDistanceContracts.swift', 'maximumVoxelCount > 0', 'true'),
            ('BinaryMaskDistanceTransform.swift', 'size.voxelCount <= budget.maximumVoxelCount', 'true'),
            ('BinaryMaskDistanceTransform.swift', 'output <= budget.maximumOutputBytes', 'true'),
            ('BinaryMaskDistanceTransform.swift', 'working <= budget.maximumWorkingBytes', 'true'),
            ('BinaryMaskDistanceTransform.swift', 'predicates <= budget.maximumPredicateCount', 'true'),
            ('BinaryMaskDistanceTransform.swift', 'mask.selectedVoxelCount < size.voxelCount', 'true'),
            ('BinaryMaskDistanceTransform.swift', 'minimum.isFinite, minimum > 0', 'true'),
            ('BinaryMaskDistanceTransform.swift', 'extentSquared.isFinite', 'true'),
            ('BinaryMaskDistanceTransform.swift', 'try preflight(mask, budget: budget)', 'assumedFootprint'),
            ('BinaryMaskDistanceTransform.swift', 'try Task.checkCancellation()', '/* omit cancellation */'),
            ('BinaryMaskDistanceTransform.swift', 'predicateCount < footprint.maximumPredicateCount', 'true'),
            ('BinaryMaskDistanceTransform.swift', 'at: point, scale: scale) < 0', 'at: point, scale: scale) <= 0'),
            ('BinaryMaskDistanceTransform.swift', 'encoder.append(mask.fieldIdentity)', 'encoder.append(other)'),
            ('SquaredIndexDistanceOrder.swift', 'if let sign = difference.certifiedSign { return sign }', 'return 0'),
            ('SquaredIndexDistanceOrder.swift', 'Int(exactly: Double(value[$0])) == value[$0]', 'true'),
            ('SquaredIndexDistanceOrder.swift', 'ExactBinary(point[axis])', 'ExactBinary(0)'),
        ]
        for name, token, replacement in mutations:
            with self.subTest(name=name, token=token):
                self.assertIn(token, originals[name])
                sources = dict(originals)
                sources[name] = sources[name].replace(token, replacement) + '\n/* ' + token + ' */\n'
                self.assertTrue(gate.distance_errors(sources))

    def test_source_platform_and_safety_guards(self):
        for transform in [lambda s: s.replace('#if !arch(arm64)', '#if false'),
                          lambda s: s.replace('// SPDX-License-Identifier: MIT', '// no license'),
                          lambda s: s + '\nlet value = try! operation()\n']:
            sources = {name: transform(value) for name, value in self.originals().items()}
            self.assertTrue(gate.source_errors(sources))


if __name__ == '__main__':
    unittest.main()
