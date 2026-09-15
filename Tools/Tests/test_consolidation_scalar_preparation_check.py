# SPDX-License-Identifier: MIT
import sys
from pathlib import Path
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_scalar_preparation_check as check

class ScalarPreparationCheckTests(unittest.TestCase):
    def test_inventory_rejects_shader_and_unrelated_source_mutations(self):
        self.assertEqual(check.inventory_errors(check.ALLOWED), [])
        for path in ['Shaders/VoxeliaVolume.metal', 'Package.swift', 'Sources/VoxeliaCore/Other.swift']:
            self.assertTrue(check.inventory_errors(check.ALLOWED | {path}))

    def test_bounds_and_cancellation_cannot_be_removed(self):
        source = (check.ROOT / check.SOURCE).read_text()
        self.assertEqual(check.preparation_errors(source), [])
        for old,new in [('index & 255 == 0','index & 65535 == 0'),
                        ('if index + 1 < count', 'if true'), ('try Task.checkCancellation()', '')]:
            self.assertTrue(check.preparation_errors(source.replace(old,new)))

if __name__ == '__main__': unittest.main()
