#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
import json
import os
import subprocess
import tempfile
from pathlib import Path
import sys
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import consolidation_camera_viewport_check as gate


class CameraViewportGateTests(unittest.TestCase):
    def test_live_contract(self):
        self.assertEqual(gate.evaluate(gate.ROOT), [])

    def test_prior_contracts_graph_and_execution_are_frozen(self):
        for path in ['Package.swift', 'Sources/VoxeliaRendering/RenderCamera.swift',
                     'Sources/VoxeliaMetal/MetalFramePresentation.swift', 'Tools/consolidation_camera_raster_check.py']:
            self.assertTrue(gate.inventory_errors([path]))

    def test_no_qualification_or_domain_policy_claim(self):
        record = json.loads((gate.ROOT / gate.RECORD).read_text())
        for key in ['sourceCopiedFromLegacy', 'shaderChanged', 'rendererAdded', 'activeSelectionMade',
                    'inputProfileExpanded', 'acceptanceClaim', 'releaseClaim']:
            self.assertTrue(gate.record_errors(dict(record, **{key: True})))
        self.assertTrue(gate.record_errors(dict(record, existingParallelCameraContract=False)))

    def test_geometry_and_checked_arithmetic_are_required(self):
        source = (gate.ROOT / gate.SOURCE).read_text()
        self.assertEqual(gate.source_errors(source), [])
        for token in ['if source == destination { return self }',
                      'guard height.isFinite', 'Double(source.rows) / Double(destination.rows)',
                      'columnSpacing * scale', 'rowSpacing * scale',
                      'columns.isFinite, rows.isFinite, columns > 0, rows > 0',
                      'nearPlaneCenter(in: source)', 'Double(destination.columns - 1)',
                      'Double(destination.rows - 1)', 'depth: depth']:
            with self.subTest(token=token):
                self.assertIn(token, source)
                self.assertTrue(gate.source_errors(source.replace(token, 'bypass')))
        self.assertTrue(gate.source_errors(source + '\nimport VoxeliaMedical\n'))

    def invoke_driver(self, explicit, failure=False):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            binary = root / 'usr/bin/swift'
            binary.parent.mkdir(parents=True)
            binary.write_text("#!" + sys.executable + "\n" + r"""import json, os, sys
from pathlib import Path
if sys.argv[1:] == ['--version']:
    print('test-only compiler identity')
    raise SystemExit(0)
Path(os.environ['DRIVER_TRACE']).write_text(json.dumps({'args': sys.argv[1:],
    'frameworks': os.environ.get('DYLD_FRAMEWORK_PATH'), 'libraries': os.environ.get('DYLD_LIBRARY_PATH')}))
raise SystemExit(int(os.environ['DRIVER_EXIT']))
""")
            binary.chmod(0o755)
            env = dict(os.environ, PATH=str(binary.parent) + os.pathsep + os.environ['PATH'],
                       DRIVER_TRACE=str(root / 'trace.json'), DRIVER_EXIT='7' if failure else '0')
            env.pop('D87_REPRODUCER_TOOLCHAIN_ROOT', None)
            env.pop('DYLD_FRAMEWORK_PATH', None)
            env.pop('DYLD_LIBRARY_PATH', None)
            if explicit: env['D87_REPRODUCER_TOOLCHAIN_ROOT'] = str(root)
            args = ['test', '--filter', 'D87.test', '--xunit-output', 'report with spaces.xml']
            result = subprocess.run(['bash', str(gate.ROOT / 'Scripts/d87-reproducer-swift.sh'), *args],
                                    env=env, capture_output=True, text=True, check=False)
            trace = json.loads((root / 'trace.json').read_text())
            return result, trace, args, str(root)

    def test_default_and_explicit_compiler_selection_preserve_arguments_and_bind_testing(self):
        result, trace, args, root = self.invoke_driver(False)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(trace['args'], args)
        self.assertIsNone(trace['frameworks'])
        result, trace, args, root = self.invoke_driver(True)
        self.assertEqual(result.returncode, 0, result.stderr)
        frameworks = root + '/Library/Developer/Frameworks'
        libraries = root + '/Library/Developer/usr/lib'
        self.assertEqual(trace['frameworks'], frameworks)
        self.assertEqual(trace['libraries'], libraries)
        self.assertEqual(trace['args'], args + ['-Xswiftc', '-I', '-Xswiftc',
            frameworks + '/Testing.framework/Modules', '-Xswiftc', '-F', '-Xswiftc', frameworks,
            '-Xlinker', frameworks + '/Testing.framework/Testing', '-Xlinker', '-rpath', '-Xlinker',
            frameworks, '-Xlinker', '-rpath', '-Xlinker', libraries])

    def test_secondary_test_failure_is_not_hidden(self):
        for explicit in [False, True]:
            result, _, _, _ = self.invoke_driver(explicit, failure=True)
            self.assertEqual(result.returncode, 7)


if __name__ == '__main__': unittest.main()
