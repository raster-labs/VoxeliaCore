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
SCENARIOS = ("plane", "volume-strict", "volume-scheduled", "shared-context", "raster", "pipeline")


def errors(record: object, scenario: str = "plane") -> list[str]:
    if scenario not in SCENARIOS: return ["unknown presentation scenario"]
    if not isinstance(record, dict): return ['probe record must be an object']
    if record.get('status') == 'failed': return ['probe failed: ' + str(record.get('error', 'missingError'))]
    failures = []
    if record.get('onGlass') is not True: failures.append('actual drawable evidence missing')
    if scenario == 'pipeline':
        warmup = record.get('warmupEvidence')
        pipeline = record.get('pipeline')
        modes = pipeline.get('modes') if isinstance(pipeline, dict) else None
        if warmup not in ('scheduled', 'onGlass') or not isinstance(modes, list) or any(
                not isinstance(mode, dict) or mode.get('warmupEvidence') != warmup for mode in modes):
            failures.append('pipeline warmup evidence differs')
    elif record.get('warmupEvidence') != 'scheduled': failures.append('warmup evidence must remain scheduled')
    instant = record.get('presentedNanoseconds')
    if type(instant) is not int or instant <= 0: failures.append('actual drawable timestamp missing')
    for name, expected in [('transientAllocations', 4), ('transientReleases', 4),
                           ('sourcePublications', 3 if scenario == 'pipeline' else 1), ('recordedFrames', 147 if scenario == 'pipeline' else 2 if scenario in ('plane', 'raster') else 5 if scenario == 'shared-context' else 4),
                           ('terminalReservations', 0), ('terminalResidentBytes', 0),
                           ('terminalSourceAllocations', 0)]:
        if type(record.get(name)) is not int or record[name] != expected:
            failures.append('presentation/resource evidence differs: ' + name)
    if scenario.startswith('volume-'):
        session = record.get('volumeSession')
        if not isinstance(session, dict): return failures + ['volume session evidence missing']
        expected = 'scheduled' if scenario == 'volume-scheduled' else 'onGlass'
        if session.get('interactiveEvidence') != expected: failures.append('interactive evidence differs')
        if session.get('settledEvidence') != 'onGlass': failures.append('settled drawable evidence missing')
        for key in ['actualInteractiveTimestamp', 'requestedEvidencePreserved',
                    'resizePreservedSource', 'everyFrameReleasedFourBuffers']:
            if session.get(key) is not True: failures.append('volume session control missing: ' + key)
    if scenario == 'shared-context':
        shared = record.get('sharedContext')
        if not isinstance(shared, dict): return failures + ['shared context evidence missing']
        for key in ['firstViewNanoseconds', 'secondViewNanoseconds', 'survivingViewNanoseconds']:
            if type(shared.get(key)) is not int or shared[key] <= 0:
                failures.append('shared view actual timestamp missing: ' + key)
        for key, expected in [('sourceAllocationsBeforeClose', 1), ('observersAfterFirstClose', 0),
                              ('observersAfterContextClose', 0), ('sessionsAfterContextClose', 0)]:
            if type(shared.get(key)) is not int or shared[key] != expected:
                failures.append('shared context ownership differs: ' + key)
        if shared.get('everyFrameReleasedFourBuffers') is not True:
            failures.append('shared frame resource release missing')
    if scenario == 'raster':
        raster = record.get('raster')
        if not isinstance(raster, dict): return failures + ['raster evidence missing']
        if type(raster.get('rowCount')) is not int or raster['rowCount'] != 128:
            failures.append('raster row extent differs')
        for key in ['distinctRowOrigins', 'sourceBindingsMatched', 'actualGeometryIdentityRetained']:
            if raster.get(key) is not True: failures.append('raster evidence missing: ' + key)
    if scenario == 'pipeline':
        from presentation_pipeline_probe_check import errors as pipeline_errors
        failures += pipeline_errors(record.get('pipeline'))
    return failures


def verify_failure_reporting(binary: Path) -> None:
    for error in ['activationUnavailable', 'presentationTimeout']:
        result = subprocess.run([str(binary), '--test-failure-reporting', error],
                                capture_output=True, text=True, timeout=10)
        if result.returncode != 1 or result.stderr:
            raise ValueError('probe failure boundary did not exit cleanly: ' + error)
        if json.loads(result.stdout) != {'status': 'failed', 'error': error}:
            raise ValueError('probe failure boundary emitted incorrect evidence: ' + error)


def run(configuration: str, output: Path, scenario: str = "plane", pipeline_phase=None, pipeline_idle_bursts=False) -> None:
    if scenario not in SCENARIOS: raise ValueError("unknown presentation scenario")
    output.parent.mkdir(parents=True, exist_ok=True)
    output.unlink(missing_ok=True)
    env = os.environ.copy()
    env.setdefault('DEVELOPER_DIR', '/Applications/Xcode-26.2.app/Contents/Developer')
    package = ROOT / 'Tests/Probes/MetalPlanePresentation'
    build = ['swift', 'build', '--package-path', str(package), '--configuration', configuration,
             '--disable-build-manifest-caching']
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
        arguments = [] if scenario == 'plane' else ['--args', '--volume-session']
        if scenario == 'volume-scheduled': arguments.append('--scheduled-interaction')
        if scenario == 'shared-context': arguments = ['--args', '--shared-context']
        if scenario == 'raster': arguments = ['--args', '--raster']
        if scenario == 'pipeline':
            arguments = ['--args', '--pipeline']
            if pipeline_phase is not None: arguments.append('--pipeline-phase=' + str(pipeline_phase))
            if pipeline_idle_bursts: arguments.append('--pipeline-idle-bursts')
        try:
            subprocess.run(['/usr/bin/open', '-W', '-n', '--stdout', str(output), '--stderr', str(stderr), str(app)] + arguments,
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
        failures = errors(record, scenario)
        if failures: raise ValueError('; '.join(failures))
        print(json.dumps({'status': 'pass', 'configuration': configuration, 'scenario': scenario, 'evidence': record}, sort_keys=True))


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--configuration', choices=['debug', 'release'], default='release')
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--scenario', choices=SCENARIOS, default='plane')
    parser.add_argument('--pipeline-phase', type=int, choices=range(4))
    parser.add_argument('--pipeline-idle-bursts', action='store_true')
    args = parser.parse_args()
    try:
        run(args.configuration, args.output.resolve(), args.scenario, args.pipeline_phase, args.pipeline_idle_bursts)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(json.dumps({'status': 'failed', 'error': str(error)}, sort_keys=True), file=sys.stderr)
        sys.exit(1)
