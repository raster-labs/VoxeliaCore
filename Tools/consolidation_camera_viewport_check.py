#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Explicit generic camera raster preservation; retain historical execution contracts."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
os.environ['PYTHONDONTWRITEBYTECODE'] = '1'
sys.dont_write_bytecode = True
from consolidation_coordinates_check import command

ROOT = Path(__file__).resolve().parents[1]
BASE = '440df3538e6a369411a04087c5823507d3d780e2'
RECORD = 'Governance/CONSOLIDATION_CAMERA_VIEWPORT.json'
SOURCE = 'Sources/VoxeliaRendering/ParallelCameraViewport.swift'
TEST = 'Tests/VoxeliaCoreFoundationTests/ParallelCameraViewportTests.swift'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
SWIFT = {SOURCE, TEST}
ALLOWED = SWIFT | {RECORD, LEDGER, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh', 'Scripts/test.sh', 'Scripts/d87-reproducer-swift.sh',
                  'Tools/consolidation_camera_viewport_check.py', 'Tools/Tests/test_consolidation_camera_viewport_check.py'}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside additive camera geometry scope']


def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == SWIFT
    valid = valid and record.get('existingParallelCameraContract') is True
    valid = valid and record.get('secondaryCompilerSelectionChanged') is True
    valid = valid and all(record.get(key) is False for key in ['sourceCopiedFromLegacy', 'shaderChanged',
        'rendererAdded', 'inputProfileExpanded', 'activeSelectionMade', 'acceptanceClaim', 'releaseClaim'])
    return [] if valid else ['camera geometry boundary or qualification differs']


def source_errors(source):
    code = re.sub(r'\s+', '', re.sub(r'(?m)//[^\n]*', '', source))
    required = ['importVoxeliaSpatial', 'extensionParallelRenderCamera',
        'publicfuncresizedPreservingVerticalExtent(', 'ifsource==destination{returnself}',
        'height=rowSpacing*Double(source.rows)', 'guardheight.isFinite',
        'scale=Double(source.rows)/Double(destination.rows)',
        'columns=columnSpacing*scale', 'rows=rowSpacing*scale',
        'columns.isFinite,rows.isFinite,columns>0,rows>0', 'nearPlaneCenter(in:source)',
        '-Double(destination.columns-1)*0.5*columns', '-Double(destination.rows-1)*0.5*rows',
        'columnDirection:columnDirection,rowDirection:rowDirection,viewDirection:viewDirection',
        'columnSpacing:columns,rowSpacing:rows,depth:depth']
    forbidden = ['DICOM', 'Medical', 'OneRender', 'Metal', 'unsafe', 'try!', 'fatalError', 'preconditionFailure',
        '0.05', 'initialCT', '.cross(', '.normalized(']
    return [] if all(token in code for token in required) and not any(token in code for token in forbidden) else [
        'generic raster preservation or refusal invariant differs']


def evaluate(root, replay=False):
    def git(*args):
        result = command(root, 'git', *args)
        if result.returncode: raise ValueError('Git input unavailable')
        return result.stdout
    git('merge-base', '--is-ancestor', BASE, 'HEAD')
    paths = git('diff', '--name-only', BASE, '--').splitlines() + git('ls-files', '--others', '--exclude-standard').splitlines()
    errors = inventory_errors(paths)
    if any(not (root / path).is_file() for path in ALLOWED): errors.append('required file missing')
    record = json.loads((root / RECORD).read_text())
    errors += record_errors(record)
    for path in SWIFT:
        if hashlib.sha256((root / path).read_bytes()).hexdigest() != record.get('sourceSHA256', {}).get(path):
            errors.append('reviewed geometry source digest differs: ' + path)
    errors += source_errors((root / SOURCE).read_text())
    for path in ['Scripts/test.sh', 'Scripts/d87-reproducer-swift.sh']:
        if hashlib.sha256((root / path).read_bytes()).hexdigest() != record.get('testDriverSHA256', {}).get(path):
            errors.append('reviewed test driver differs: ' + path)
    driver = (root / 'Scripts/test.sh').read_text()
    for token in ['for release_variant in primary reproducer', 'release_scratch="$support_scratch"',
                  'release_scratch="$reproducer_scratch"', '"${release_driver[@]}" test',
                  '--configuration release', '--xunit-output "$isolated_base"',
                  '"$isolated_report" "$test_name"', 'Scripts/d87-reproducer-swift.sh']:
        if token not in driver: errors.append('isolated two-compiler test contract differs')
    previous = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    items = ledger.get('items', [])
    if len(items) != len(previous['items']) + 1 or items[:-1] != previous['items'] or (
            dict(ledger, items=previous['items']) != previous) or items[-1].get('id') != 'C30-camera-viewport':
        errors.append('conceptual reuse history or new entry differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_camera_raster_check', 'consolidation_camera_viewport_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs: ' + path)
    if replay:
        with tempfile.TemporaryDirectory(prefix='voxelia-camera-viewport-predecessor-', dir='/tmp') as directory:
            clone = Path(directory) / 'source'
            if command(root, 'git', 'clone', '--quiet', '--no-local', '--no-checkout', str(root), str(clone)).returncode:
                return errors + ['reference clone failed']
            if command(clone, 'git', 'checkout', '--quiet', '--detach', BASE).returncode:
                return errors + ['reference checkout failed']
            for script in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
                result = command(clone, 'bash', script)
                print(json.dumps({'reference': BASE, 'gate': script, 'exitCode': result.returncode}), flush=True)
                if result.returncode:
                    print(result.stdout, result.stderr)
                    errors.append('reference check failed: ' + script)
    return errors


if __name__ == '__main__':
    if sys.argv[1:] not in (['lint'], ['conformance']): sys.exit(2)
    try: errors = evaluate(ROOT, replay=sys.argv[1] == 'conformance')
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(json.dumps({'status': 'failed', 'reason': str(error)})); sys.exit(2)
    print(json.dumps({'gate': 'core-camera-viewport', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
