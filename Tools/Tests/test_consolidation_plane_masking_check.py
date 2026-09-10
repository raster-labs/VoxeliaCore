#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_plane_masking_check as gate


class PlaneMaskGateTests(unittest.TestCase):
    def test_live_contract(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_preserved_owners_and_witnesses(self):
        for path in ['Package.swift', 'Sources/VoxeliaImaging/BinaryVoxelMask.swift',
                     'Sources/VoxeliaCPU/ReferenceVolumeRenderer.swift', 'Tools/consolidation_volume_masking_check.py',
                     'Tests/VoxeliaCoreFoundationTests/VolumeMaskRenderingTests.swift']:
            self.assertTrue(gate.inventory_errors([path]))

    def test_no_qualification_claims(self):
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        for key in ['sourceCopiedFromLegacy', 'sourceSamplesChanged', 'rendererAdded', 'productAdopted',
                    'inputProfileExpanded', 'acceptanceClaim', 'releaseClaim']:
            self.assertTrue(gate.record_errors(dict(record, **{key: True})))
        for key in ['packedMasks', 'sharedResidency', 'originalWorldGeometry', 'explicitMaskDepth', 'preservesScalarCoverage']:
            self.assertTrue(gate.record_errors(dict(record, **{key: False})))

    def test_sampling_cleanup_and_encoding_mutations(self):
        sources = {Path(p).name: (gate.ROOT / p).read_text() for p in gate.PRODUCTION if p.endswith(('.swift', '.metal'))}
        self.assertEqual(gate.source_errors(sources), [])
        for file, token in [
            ('RenderPlaneMasking.swift', 'masking.selection.appearances.reversed()'),
            ('RenderPlaneMasking.swift', 'MemoryLayout<BinaryVoxelMaskSampler>.stride'),
            ('MetalPlaneMasking.swift', 'span.isFinite'),
            ('MetalPlaneMasking.swift', 'expectedDataIdentity: masking.selection.data.contentIdentity'),
            ('MetalScalarPlaneExecutor.swift', 'try? await residency.release(maskUse)'),
            ('MetalScalarPlanePresentation.swift', 'try? await residency.release(maskUse)'),
            ('VoxeliaVolume.metal', 'maskIndex < float3(maskDimensions) - 0.5f'),
            ('VoxeliaVolume.metal', 'alpha == 1.0f && !tinted'),
            ('ReferenceScalarPlaneRenderer.swift', 'color.red * remaining + overlay.red * overlay.opacity')]:
            with self.subTest(token=token):
                self.assertIn(token, sources[file])
                changed = dict(sources); changed[file] = changed[file].replace(token, 'bypass', 1)
                self.assertTrue(gate.source_errors(changed))

    def test_dependency_boundary_and_checked_errors(self):
        sources = {Path(p).name: (gate.ROOT / p).read_text() for p in gate.PRODUCTION if p.endswith(('.swift', '.metal'))}
        for token in ['import VoxeliaMedical', 'import DICOMAdapter', 'import OneRender', 'let value = try! unavailable()']:
            changed = dict(sources); changed['RenderPlaneMasking.swift'] += '\n' + token
            self.assertTrue(gate.source_errors(changed))

    def test_old_attachment_helper_only_shares_access_and_work(self):
        for name in gate.ALIGNMENT:
            path = 'Tests/VoxeliaCoreFoundationTests/' + name
            previous = gate.command(gate.ROOT, 'git', 'show', gate.BASE + ':' + path)
            self.assertEqual(previous.returncode, 0)
            source = (gate.ROOT / path).read_text()
            self.assertEqual(gate.alignment_errors(name, previous.stdout, source), [])
            self.assertTrue(gate.alignment_errors(name, previous.stdout, source.replace('#expect(', 'bypass(', 1)))


if __name__ == '__main__': unittest.main()
