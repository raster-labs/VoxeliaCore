#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Generic display aspect and native plane grids with immutable predecessor replay."""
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
BASE = '82b4b56a0f928f60c7cbb082e2714d626ae7bb8e'
RECORD = 'Governance/CONSOLIDATION_IMAGE_PLANES.json'
SWIFT = {'Sources/VoxeliaImaging/ScalarPlaneViewport.swift',
         'Sources/VoxeliaImaging/ScalarImageSequence.swift',
         'Tests/VoxeliaCoreFoundationTests/ScalarPlaneDisplayAspectTests.swift'}
ALLOWED = SWIFT | {RECORD, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh',
                  'Tools/consolidation_image_planes_check.py', 'Tools/Tests/test_consolidation_image_planes_check.py'}

def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside image-plane geometry scope']

def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == SWIFT
    valid = valid and all(record.get(key) is False for key in ['sourceCopiedFromLegacy', 'shaderChanged',
        'rendererAdded', 'inputProfileExpanded', 'activeSelectionMade', 'acceptanceClaim', 'releaseClaim'])
    return [] if valid else ['image-plane scope or qualification differs']

def source_errors(source):
    code = re.sub(r'(?m)//[^\n]*', '', source)
    errors = []
    if set(re.findall(r'(?m)^\s*import\s+(\w+)', code)) != {'VoxeliaCore', 'VoxeliaSpatial'}:
        errors.append('image-plane dependency boundary differs')
    for token in ['DICOM', 'Medical', 'OneRender', 'Metal', 'CGImage', 'Task', 'Unsafe', 'storedInteger(', 'try!']:
        if token in code: errors.append('non-geometric responsibility: ' + token)
    required = ['displayPixelAspectRatio: Double? = nil', 'displayPixelAspectRatio.isFinite',
                '(1 / displayPixelAspectRatio).isFinite',
                'displayPixelAspectRatio == nil ? reference.columnSpacing : 1',
                'displayPixelAspectRatio ?? reference.rowSpacing',
                'first.x * reference.columnSpacing', 'first.y * reference.rowSpacing',
                'sourceScale(along: right)', 'sourceScale(along: down)']
    for token in required:
        if token not in code: errors.append('explicit aspect/source-coordinate contract missing: ' + token)
    return errors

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
            errors.append('reviewed image-plane source digest differs: ' + path)
    errors += source_errors((root / 'Sources/VoxeliaImaging/ScalarPlaneViewport.swift').read_text())
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_coordinates_check', 'consolidation_image_planes_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs: ' + path)
    if replay:
        with tempfile.TemporaryDirectory(prefix='voxelia-image-plane-predecessor-', dir='/tmp') as directory:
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
    print(json.dumps({'gate': 'core-image-plane-geometry', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
