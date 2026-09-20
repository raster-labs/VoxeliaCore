# SPDX-License-Identifier: MIT
import sys
from pathlib import Path
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_camera_tumble_check as check


class CameraTumbleCheckTests(unittest.TestCase):
    def test_preserves_existing_sources_graph_and_shaders(self):
        self.assertEqual(check.inventory_errors(check.ALLOWED), [])
        for path in ['Package.swift', 'Shaders/VoxeliaVolume.metal',
                     'Sources/VoxeliaRendering/ParallelCameraTransform.swift',
                     'Sources/VoxeliaSpatial/Other.swift']:
            self.assertTrue(check.inventory_errors(check.ALLOWED | {path}))

    def test_rotation_guards_and_geometry_cannot_be_removed(self):
        source = (check.ROOT / check.SOURCE).read_text()
        self.assertEqual(check.rotation_errors(source), [])
        mutations = [('angle.isFinite', 'true'), ('azimuthRadians.isFinite', 'true'),
            ('elevationRadians.isFinite', 'true'), ('if angle == 0 { return self }', ''),
            ('azimuthRadians / angle', 'azimuthRadians'),
            ('forward.vector.cross(across).normalized()', 'across.normalized()'),
            ('viewDirection.vector.scaled(by: depth / 2)', 'viewDirection.vector.scaled(by: 0)'),
            ('rowSpacing: rowSpacing', 'rowSpacing: columnSpacing')]
        for old, new in mutations:
            with self.subTest(token=old):
                self.assertIn(old, source)
                self.assertTrue(check.rotation_errors(source.replace(old, new)))


if __name__ == '__main__':
    unittest.main()
