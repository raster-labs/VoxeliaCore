#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build and launch an isolated AppKit host; require actual plane presentation."""
from __future__ import annotations
import argparse
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def errors(record: object) -> list[str]:
    if not isinstance(record, dict): return ['probe record must be an object']
    if record.get('status') == 'failed': return ['probe failed: ' + str(record.get('error', 'missingError'))]
    failures = []
    if record.get('onGlass') is not True: failures.append('actual drawable evidence missing')
    if record.get('warmupEvidence') != 'scheduled': failures.append('warmup evidence must remain scheduled')
    instant = record.get('presentedNanoseconds')
    if type(instant) is not int or instant <= 0: failures.append('actual drawable timestamp missing')
    for name, expected in [('transientAllocations', 4), ('transientReleases', 4),
                           ('sourcePublications', 1), ('recordedFrames', 2),
                           ('terminalReservations', 0), ('terminalResidentBytes', 0),
                           ('terminalSourceAllocations', 0)]:
        if type(record.get(name)) is not int or record[name] != expected:
            failures.append('presentation/resource evidence differs: ' + name)
    return failures


def verify_failure_reporting(binary: Path) -> None:
    for error in ['activationUnavailable', 'presentationTimeout']:
        result = subprocess.run([str(binary), '--test-failure-reporting', error],
                                capture_output=True, text=True, timeout=10)
        if result.returncode != 1 or result.stderr:
            raise ValueError('probe failure boundary did not exit cleanly: ' + error)
        if json.loads(result.stdout) != {'status': 'failed', 'error': error}:
            raise ValueError('probe failure boundary emitted incorrect evidence: ' + error)


def run(configuration: str, output: Path) -> None:
    output.parent.mkdir(parents=True, exist_ok=True)
    output.unlink(missing_ok=True)
    env = os.environ.copy()
    env.setdefault('DEVELOPER_DIR', '/Applications/Xcode-26.2.app/Contents/Developer')
    package = ROOT / 'Tests/Probes/MetalPlanePresentation'
    build = ['swift', 'build', '--package-path', str(package), '--configuration', configuration]
    with output.with_suffix('.build.log').open('w') as log:
        subprocess.run(build, env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
    binary_dir = Path(subprocess.check_output(build + ['--show-bin-path'], env=env, text=True).strip())
    verify_failure_reporting(binary_dir / 'MetalPlanePresentationProbe')
    with tempfile.TemporaryDirectory(prefix='voxelia-plane-app-probe-') as temp:
        folder = Path(temp)
        app = folder / 'MetalPlanePresentationProbe.app'
        contents = app / 'Contents'
        (contents / 'MacOS').mkdir(parents=True)
        (contents / 'Resources').mkdir()
        binary = contents / 'MacOS/MetalPlanePresentationProbe'
        shutil.copy2(binary_dir / 'MetalPlanePresentationProbe', binary)
        shutil.copytree(binary_dir / 'VoxeliaCore_VoxeliaMetal.bundle', contents / 'Resources/VoxeliaCore_VoxeliaMetal.bundle')
        info = {'CFBundleExecutable': 'MetalPlanePresentationProbe',
                'CFBundleIdentifier': 'org.voxelia.tests.scalar-plane-presentation',
                'CFBundleName': 'MetalPlanePresentationProbe', 'CFBundlePackageType': 'APPL',
                'CFBundleShortVersionString': '1.0', 'CFBundleVersion': '1',
                'LSMinimumSystemVersion': '15.0', 'NSHighResolutionCapable': True}
        (contents / 'Info.plist').write_bytes(plistlib.dumps(info))
        stderr = output.with_suffix('.stderr.log')
        try:
            subprocess.run(['/usr/bin/open', '-W', '-n', '--stdout', str(output), '--stderr', str(stderr), str(app)],
                           check=True, timeout=45)
        except subprocess.TimeoutExpired:
            # Terminate only the executable in this invocation's private app.
            found = subprocess.run(['/usr/bin/pgrep', '-f', '^' + re.escape(str(binary)) + '( |$)'],
                                   capture_output=True, text=True)
            for pid in found.stdout.split():
                try: os.kill(int(pid), signal.SIGTERM)
                except ProcessLookupError: pass
            raise
        if not output.exists() or not output.read_text().strip():
            raise ValueError('AppKit probe emitted no completed result; inspect ' + str(stderr))
        record = json.loads(output.read_text())
        failures = errors(record)
        if failures: raise ValueError('; '.join(failures))
        print(json.dumps({'status': 'pass', 'configuration': configuration, 'evidence': record}, sort_keys=True))


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--configuration', choices=['debug', 'release'], default='release')
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    try:
        run(args.configuration, args.output.resolve())
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(json.dumps({'status': 'failed', 'error': str(error)}, sort_keys=True), file=sys.stderr)
        sys.exit(1)
