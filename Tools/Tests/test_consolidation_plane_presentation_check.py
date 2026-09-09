# SPDX-License-Identifier: MIT
import subprocess
import sys
import unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_plane_presentation_check as check


class PlanePresentationCheckTests(unittest.TestCase):
    def test_preserved_volume_and_quantization(self):
        for path, validate, mutations in [
            (check.frame.EXECUTOR, check.executor_errors,
             [('encoder.setFragmentBuffer(frame.outputBuffer', 'encoder.setFragmentBuffer(frame.vectorBuffer'),
              ('displayEncoding: MetalFrameDisplayEncoding = .linearWithSpatialDither',
               'displayEncoding: MetalFrameDisplayEncoding = .quantizedSRGB8')]),
            ('Shaders/VoxeliaVolume.metal', check.shader_errors,
             [('rint(scaled)', 'floor(scaled)'), ('result = codes / 255.0f', 'result = codes / 256.0f'),
              ('kernel void voxeliaVolumeRaycast', 'kernel void otherVolumeRaycast')]),
        ]:
            before = subprocess.check_output(['git', 'show', check.ENTRY + ':' + path], cwd=check.ROOT, text=True)
            source = (check.ROOT / path).read_text()
            self.assertEqual(validate(before, source), [])
            for old, new in mutations:
                self.assertIn(old, source)
                self.assertTrue(validate(before, source.replace(old, new, 1)))

    def test_owner_cleanup_and_no_fallback(self):
        source = (check.ROOT / check.PRESENTATION).read_text()
        compute = (check.ROOT / check.field.EXECUTOR).read_text()
        self.assertEqual(check.presentation_errors(source, compute), [])
        for token in ['expectedSourceIdentity: plan.source.identity', 'try await ledger.release(permit)',
                      'physical.liveAllocationCount == 0', 'presentCompletedFrame(']:
            self.assertTrue(check.presentation_errors(source.replace(token, 'removed'), compute))
        for addition in ['\nimport VoxeliaMedical', '\nlet image = outputPixels(buffer)',
                         '\npermitsResidentScheduledFallback: true', '\nactor OtherExecutor {}']:
            self.assertTrue(check.presentation_errors(source + addition, compute))

    def test_error_channel_and_no_image_readback(self):
        source = (check.ROOT / check.PRESENTATION).read_text()
        compute = (check.ROOT / check.field.EXECUTOR).read_text()
        for old, new in [('offset: plan.errorRow * 16', 'offset: 0'), ('guard fault == 0', 'guard true'),
                         ('encoding = .quantizedSRGB8', 'encoding = .linearWithSpatialDither'),
                         ('guard fault == 0', 'let pixels = outputPixels(output)\n    guard fault == 0')]:
            self.assertIn(old, compute)
            self.assertTrue(check.presentation_errors(source, compute.replace(old, new, 1)))

    def test_probe_catches_errors_and_requires_real_evidence(self):
        source = (check.ROOT / check.PROBE).read_text()
        self.assertEqual(check.probe_errors(source), [])
        for old, new in [('static func main() {', 'static func main() throws {'),
                         ('exit(EXIT_FAILURE)', 'exit(EXIT_SUCCESS)'),
                         ('observation.presented.evidence == .onGlass', 'true')]:
            self.assertTrue(check.probe_errors(source.replace(old, new, 1)))


if __name__ == '__main__': unittest.main()
