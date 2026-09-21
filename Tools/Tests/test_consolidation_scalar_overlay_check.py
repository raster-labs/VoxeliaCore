# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_scalar_overlay_check as check


class ScalarOverlayCheckTests(unittest.TestCase):
    def test_inventory(self):
        self.assertEqual(check.inventory_errors(check.ALLOWED), [])
        for path in ['Package.swift', 'Sources/VoxeliaMetal/MetalVolumeExecutor.swift',
                     'Sources/VoxeliaRendering/RenderPlaneMasking.swift',
                     'Tools/consolidation_plane_copy_check.py']:
            self.assertTrue(check.inventory_errors(check.ALLOWED | {path}))

    def test_contract(self):
        source = (check.ROOT / check.SOURCE).read_text()
        self.assertEqual(check.contract_errors(source), [])
        for token in ['volume.geometry == assessment.geometry', 'mapping.outputRange == .normalized',
                      '!bytes.overflow, bytes.partialValue <= maximumRetainedBytes',
                      'assessment.contains(x: x, y: y, z: z)',
                      'overlay.volume.storedValueExclusion.excludes(value)',
                      'encoder.append(mapping.contentIdentity)', 'try Task.checkCancellation()']:
            self.assertTrue(check.contract_errors(source.replace(token, 'true')))

    def test_claims(self):
        record = json.loads((check.ROOT / check.RECORD).read_text())
        self.assertEqual(check.record_errors(record), [])
        for key in ['baseCommit', 'rendererIntegrated', 'productAdopted', 'independentAssessment']:
            changed = dict(record)
            changed[key] = None
            self.assertTrue(check.record_errors(changed))

    def test_upload(self):
        source = (check.ROOT / 'Sources/VoxeliaMetal/MetalScalarFieldSource.swift').read_text()
        self.assertEqual(check.upload_errors(source), [])
        for token in ['byteOffset >= 0', '!end.overflow',
                      'end.partialValue <= buffer.length',
                      'byteOffset.isMultiple(of: MemoryLayout<Float>.alignment)',
                      'try unsafe fill(buffer, byteOffset: 0)']:
            self.assertTrue(check.upload_errors(source.replace(token, 'true')))

    def test_overlay_upload(self):
        source = (check.ROOT / check.UPLOAD).read_text()
        self.assertEqual(check.overlay_upload_errors(source), [])
        for token in ['values: .stored', 'key.append(mask.fieldIdentity)',
                      '!total.overflow', 'total.partialValue <= maximumByteCount',
                      'buffer.length >= byteCount']:
            self.assertTrue(check.overlay_upload_errors(source.replace(token, 'true')))
        self.assertTrue(check.overlay_upload_errors(source + '\n// .mapping'))

    def test_residency(self):
        source = (check.ROOT / check.RESIDENCY).read_text()
        self.assertEqual(check.residency_errors(source), [])
        for token in ['publishImmutableField(source, slot: .scalarOverlayData(source.identity))',
                      'preflightImmutableField(source, slot: .scalarOverlayData(source.identity))',
                      'case (.scalarOverlayData, _): false']:
            self.assertTrue(check.residency_errors(source.replace(token, 'true')))

    def test_packet(self):
        source = (check.ROOT / check.PACKET).read_text()
        self.assertEqual(check.packet_errors(source), [])
        for token in ['MetalPlaneNearestCoordinates(sampling)',
                      'bytes.partialValue <= maximumCoordinateBytes',
                      'bytes.partialValue <= buffer.length', 'try validateStart(startWord)']:
            self.assertTrue(check.packet_errors(source.replace(token, 'true')))

    def test_shader(self):
        source = (check.ROOT / check.SHADER).read_text()
        self.assertEqual(check.shader_errors(source), [])
        for token in ['alpha > 0.0f && (counts[2].w & 0x800u)',
                      'if (control[1].y != 0xffffffffu)',
                      'if (isExcludedSample(value)) continue',
                      '(assessment & (1u << (address % 8u))) == 0u']:
            self.assertTrue(check.shader_errors(source.replace(token, 'true')))

    def test_retained(self):
        sources = {p: (check.ROOT / p).read_text() for p in
                   [check.METAL, check.PRESENTATION, check.CONTEXT, check.SESSION]}
        self.assertEqual(check.retained_errors(sources), [])
        for path, token in [(check.METAL, 'includingOverlays: false'),
                            (check.PRESENTATION, 'if let overlayUse { try? await residency.release(overlayUse) }'),
                            (check.CONTEXT, 'defer { finishSourceOperation() }'),
                            (check.SESSION, 'residentScalarOverlayData: residentScalarOverlayData')]:
            changed = dict(sources)
            changed[path] = changed[path].replace(token, '')
            self.assertTrue(check.retained_errors(changed))

    def test_integration(self):
        sources = {p: (check.ROOT / p).read_text() for p in
            [check.STACK, check.RASTER, check.PLANE, check.CPU, check.METAL, check.RESULT]}
        self.assertEqual(check.integration_errors(sources), [])
        for path, token in [(check.STACK, 'sum.partialValue <= maximumRetainedBytes'),
                            (check.PLANE, '!extraOverflow, !samplerOverflow'),
                            (check.CPU, 'if alpha > 0, let selection = request.scalarOverlays'),
                            (check.METAL, 'completeWork <= maximumSampleCount')]:
            changed = dict(sources)
            changed[path] = changed[path].replace(token, 'true')
            self.assertTrue(check.integration_errors(changed))


if __name__ == '__main__':
    unittest.main()
