#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_scalar_mask_generation_check as gate

class ScalarMaskGenerationGateTests(unittest.TestCase):
    def sources(self):
        return {Path(p).name: (gate.ROOT / p).read_text() for p in gate.PRODUCTION}

    def test_live(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_boundaries(self):
        for path in ['Package.swift', 'Shaders/VoxeliaVolume.metal',
                     'Sources/VoxeliaImaging/BinaryVoxelMask.swift',
                     'Tools/consolidation_visibility_complement_check.py']:
            self.assertTrue(gate.inventory_errors([path]))

    def test_admission_and_traversal(self):
        sources = self.sources()
        for name, old, new in [
            ('ScalarMaskGeneration.swift', 'let footprint = try preflight(request, budget: budget)', 'let footprint = fake'),
            ('ScalarMaskGeneration.swift', 'bytes * 2 <= budget.maximumOutputBytes', 'true'),
            ('ScalarMaskGeneration.swift', 'working <= budget.maximumWorkingBytes', 'true'),
            ('ScalarMaskGeneration.swift', 'included[index / 8] |= bit', '/* lose missingness */'),
            ('ScalarMaskGeneration.swift', 'geometry: request.field.volume.geometry', 'geometry: other'),
            ('ScalarMaskGeneration.swift', 'try Task.checkCancellation()', '/* abandon cancellation */'),
            ('ConnectedVoxelSelection.swift', 'candidate[index / 8] &= ~bit', '/* revisit */'),
            ('ConnectedVoxelSelection.swift', 'count < indices.count', 'true'),
            ('ConnectedVoxelSelection.swift', 'connectivity != .faces || distance == 1', 'true'),
            ('ConnectedVoxelSelection.swift', 'connectivity != .edges || distance <= 2', 'true'),
            ('ConnectedVoxelSelection.swift', 'tail = (tail + 1) % indices.count', 'tail += 1'),
            ('ScalarMaskGenerationContracts.swift', 'encoder.append(pipeline.contentIdentity)', '/* drop pipeline */'),
            ('ScalarMaskGenerationContracts.swift', 'encoder.append(field.fieldIdentity)', '/* drop source */'),
            ('ScalarVolumeSampler.swift', 'includedValue(stored, values: values)', 'other(stored, values: values)')]:
            with self.subTest(token=old):
                self.assertIn(old, sources[name])
                changed = dict(sources)
                changed[name] = sources[name].replace(old, new)
                self.assertTrue(gate.source_errors(changed))

    def test_sampler_preservation(self):
        path = 'Sources/VoxeliaImaging/ScalarVolumeSampler.swift'
        previous = gate.command(gate.ROOT, 'git', 'show', gate.BASE + ':' + path).stdout
        current = (gate.ROOT / path).read_text()
        self.assertEqual([], gate.sampler_delta_errors(previous, current))
        self.assertTrue(gate.sampler_delta_errors(previous, current.replace('x: x.nearest', 'x: y.nearest')))

    def test_scope(self):
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        for key in ['preflightsPayloadAndWork', 'fixedFrontier', 'separateInclusion', 'preservesSourceGeometry',
                    'sharedScalarValues', 'sourceCopiedFromLegacy', 'sourceSamplesChanged', 'rendererAdded',
                    'inputProfileExpanded', 'productAdopted', 'acceptanceClaim', 'releaseClaim']:
            self.assertTrue(gate.record_errors(dict(record, **{key: not record[key]})))

    def test_no_domain_or_unchecked_errors(self):
        for token in ['import VoxeliaMedical', 'import DICOMAdapter', 'import OneRender', 'let a = try! f()']:
            changed = self.sources()
            changed['ScalarMaskGeneration.swift'] += '\n' + token
            self.assertTrue(gate.source_errors(changed))

if __name__ == '__main__': unittest.main()
