# SPDX-License-Identifier: MIT
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import test_consolidation_camera_viewport_check as predecessor

ROOT = Path(__file__).resolve().parents[2]


class CameraTumbleToolchainDriverTests(unittest.TestCase):
    def test_historical_default_and_framework_layout_are_unchanged(self):
        checks = predecessor.CameraViewportGateTests()
        checks.test_default_and_explicit_compiler_selection_preserve_arguments_and_bind_testing()
        checks.test_secondary_test_failure_is_not_hidden()

    def test_current_layout_uses_matching_modules_runtime_and_exit_status(self):
        for code in [0, 7]:
            with self.subTest(exit_code=code), tempfile.TemporaryDirectory() as directory:
                root = Path(directory) / 'toolchain with spaces'
                testing = root / 'usr/lib/swift/macosx/testing'
                (testing / 'Testing.swiftmodule').mkdir(parents=True)
                (testing / 'libTesting.dylib').touch()
                compiler = root / 'usr/bin/swift'
                compiler.parent.mkdir(parents=True)
                compiler.write_text('#!' + sys.executable + '\n' +
                    'import json, os, sys\nfrom pathlib import Path\n'
                    'if sys.argv[1:] == ["--version"]: raise SystemExit(0)\n'
                    'Path(os.environ["TRACE"]).write_text(json.dumps({'
                    '"args": sys.argv[1:], "runtime": os.environ["DYLD_LIBRARY_PATH"]}))\n'
                    'raise SystemExit(int(os.environ["EXIT_CODE"]))\n')
                compiler.chmod(0o755)
                trace = root / 'trace.json'
                env = dict(os.environ, D87_REPRODUCER_TOOLCHAIN_ROOT=str(root), TRACE=str(trace),
                           EXIT_CODE=str(code), DYLD_LIBRARY_PATH='prior-library-path')
                args = ['test', '--filter', 'D87.test', '--xunit-output', 'report with spaces.xml']
                # macOS strips DYLD variables when launching the system shell;
                # set the inherited value inside that shell before sourcing.
                invocation = ['bash', '-c', 'export DYLD_LIBRARY_PATH=prior-library-path; source "$@"',
                              'probe', str(ROOT / 'Scripts/d87-reproducer-swift.sh'), *args]
                result = subprocess.run(invocation,
                                        env=env, capture_output=True, text=True, check=False)
                self.assertEqual(result.returncode, code, result.stderr)
                actual = json.loads(trace.read_text())
                libraries = str(testing.parent)
                self.assertEqual(actual['runtime'], str(testing) + ':' + libraries + ':prior-library-path')
                self.assertEqual(actual['args'], args + ['--build-system', 'native',
                    '-Xswiftc', '-I', '-Xswiftc', str(testing),
                    '-Xlinker', '-L', '-Xlinker', str(testing), '-Xlinker', '-lTesting',
                    '-Xlinker', '-rpath', '-Xlinker', str(testing),
                    '-Xlinker', '-rpath', '-Xlinker', libraries])
                (testing / 'libTesting.dylib').unlink()
                refused = subprocess.run(invocation,
                                         env=env, capture_output=True, text=True, check=False)
                self.assertNotEqual(refused.returncode, 0)


if __name__ == '__main__':
    unittest.main()
