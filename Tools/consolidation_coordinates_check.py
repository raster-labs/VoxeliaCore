#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Continuous geometry scope; existing contracts replay at their recorded revision."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

os.environ['PYTHONDONTWRITEBYTECODE'] = '1'
ROOT = Path(__file__).resolve().parents[1]
BASE = '0556ca1f1b4f0f66407c36aea8d7136016b72e3f'
SOURCE = 'Sources/VoxeliaImaging/SamplingCoordinates.swift'
ALLOWED = {SOURCE, 'Tests/VoxeliaCoreFoundationTests/SamplingCoordinatesTests.swift',
           'Tools/consolidation_coordinates_check.py', 'Tools/Tests/test_consolidation_coordinates_check.py',
           'Governance/CONSOLIDATION_COORDINATES.json', 'Scripts/lint.sh', 'Scripts/conformance.sh', 'AGENTS.md'}

def command(root, *args):
    return subprocess.run(args, cwd=root, capture_output=True, text=True, timeout=600)

def source_errors(source):
    code = re.sub(r'(?m)//[^\n]*', '', source)
    errors = []
    if set(re.findall(r'(?m)^\s*import\s+(\w+)', code)) != {'VoxeliaSpatial'}:
        errors.append('geometry dependency boundary differs')
    for token in ['DICOM', 'Medical', 'OneRender', 'Metal', 'CGImage', 'Task', 'Unsafe', 'storedInteger(', 'try!']:
        if token in code: errors.append('non-geometric responsibility: ' + token)
    for token in ['frame.origin.displacement(to: world)', ').inverted()', 'index.isFinite',
                  'clampingToEndpoints ||', 'Int(exactly:', 'depthOffset = local.z']:
        if token not in code: errors.append('checked continuous geometry missing: ' + token)
    return errors

def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside continuous geometry scope']

def evaluate(root, replay=False):
    def git(*args):
        result = command(root, 'git', *args)
        if result.returncode: raise ValueError('Git input unavailable')
        return result.stdout
    git('merge-base', '--is-ancestor', BASE, 'HEAD')
    paths = git('diff', '--name-only', BASE, '--').splitlines() + git('ls-files', '--others', '--exclude-standard').splitlines()
    errors = inventory_errors(paths)
    if any(not (root / path).is_file() for path in ALLOWED): errors.append('required file missing')
    errors += source_errors((root / SOURCE).read_text())
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        before = git('show', BASE + ':' + path)
        expected = before.replace('consolidation_reference_check', 'consolidation_coordinates_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs: ' + path)
    record = json.loads((root / 'Governance/CONSOLIDATION_COORDINATES.json').read_text())
    if record.get('baseCommit') != BASE or record.get('sourceCopiedFromLegacy') is not False:
        errors.append('reuse record differs')
    if replay:
        with tempfile.TemporaryDirectory(prefix='voxelia-coordinates-reference-', dir='/tmp') as directory:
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
    errors = evaluate(ROOT, replay=sys.argv[1] == 'conformance')
    print(json.dumps({'gate': 'core-continuous-coordinates', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
