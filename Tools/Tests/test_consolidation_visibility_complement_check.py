#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_visibility_complement_check as gate


class VisibilityComplementGateTests(unittest.TestCase):
    def sources(self):
        return {Path(p).name: (gate.ROOT / p).read_text() for p in gate.PRODUCTION if p.endswith(('.swift', '.metal'))}

    def test_live(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_historical_and_owner_boundaries(self):
        for path in ['Package.swift', 'Sources/VoxeliaImaging/BinaryVoxelMask.swift',
                     'Tests/VoxeliaCoreFoundationTests/PlaneMaskReferenceTests.swift',
                     'Tools/consolidation_plane_masking_check.py', 'Sources/VoxeliaCPU/ReferenceVolumeRenderer.swift']:
            self.assertTrue(gate.inventory_errors([path]))

    def test_projection_and_outside_mutations(self):
        sources = self.sources()
        for name, old, new in [
            ('RenderVolumeMasking.swift', '!invertsVisibility || visibilityMaskIndex != nil', 'true'),
            ('RenderVolumeMasking.swift', 'return masking.visibleOutsideMask', 'return !masking.visibleOutsideMask'),
            ('RenderVolumeMasking.swift', 'return masking.invertsVisibility ? !included : included', 'return included'),
            ('RenderVolumeMasking.swift', '"voxelia.rendering.volume-masking.v1"', '"changed"'),
            ('RenderPlaneMasking.swift', 'inverted ? !masking.selection.visibleOutsideMask', 'inverted ? masking.selection.visibleOutsideMask'),
            ('RenderPlaneMasking.swift', 'return inverted ? !included : included', 'return included'),
            ('RenderPlaneMasking.swift', 'row: row, outside: false)', 'row: row, outside: true)'),
            ('MetalVolumeMasking.swift', 'masking.invertsVisibility ? 1 : 0', '0'),
            ('VoxeliaVolume.metal', '!= (maskRows[5].w > 0.5f)', '== (maskRows[5].w > 0.5f)'),
            ('VoxeliaVolume.metal', 'const bool outside = (maskRows[0].y > 0.5f) != inverted', 'const bool outside = false'),
            ('VoxeliaVolume.metal', 'visible = included != inverted', 'visible = included'),
            ('VoxeliaVolume.metal', 'uint(maskRows[offset].x), false)', 'uint(maskRows[offset].x), true)')]:
            with self.subTest(token=old):
                self.assertIn(old, sources[name])
                changed = dict(sources)
                changed[name] = changed[name].replace(old, new, 1)
                self.assertTrue(gate.source_errors(changed))

    def test_scope_truth(self):
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        for key in ['sourceCopiedFromLegacy', 'sourceSamplesChanged', 'rendererAdded', 'inputProfileExpanded',
                    'productAdopted', 'acceptanceClaim', 'releaseClaim', 'complementsProjectedVisibility',
                    'preservesDefaultIdentity', 'preservesPackedData', 'preservesParameterFootprint', 'independentAppearance']:
            self.assertTrue(gate.record_errors(dict(record, **{key: not record[key]})))

    def test_no_domain_or_unchecked_errors(self):
        for token in ['import VoxeliaMedical', 'import DICOMAdapter', 'import OneRender', 'let a = try! f()']:
            changed = self.sources()
            changed['RenderVolumeMasking.swift'] += '\n' + token
            self.assertTrue(gate.source_errors(changed))


if __name__ == '__main__': unittest.main()
