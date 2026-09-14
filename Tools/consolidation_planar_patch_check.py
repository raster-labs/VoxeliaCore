#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Additive domain-independent bounded patch geometry; preserve prior execution."""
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
BASE = '7fe568f4af7204418189854ffb33c0622768ddaf'
RECORD = 'Governance/CONSOLIDATION_PLANAR_PATCH.json'
SOURCE = 'Sources/VoxeliaSpatial/PlanarPatchIntersection.swift'
TEST = 'Tests/VoxeliaCoreFoundationTests/PlanarPatchIntersectionTests.swift'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
SWIFT = {SOURCE, TEST}
ALLOWED = SWIFT | {RECORD, LEDGER, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh',
                  'Tools/consolidation_planar_patch_check.py', 'Tools/Tests/test_consolidation_planar_patch_check.py'}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside additive planar geometry scope']


def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == SWIFT
    valid = valid and record.get('callerSuppliedTolerances') is True
    valid = valid and all(record.get(key) is False for key in ['sourceCopiedFromLegacy', 'shaderChanged',
        'rendererAdded', 'inputProfileExpanded', 'activeSelectionMade', 'acceptanceClaim', 'releaseClaim'])
    return [] if valid else ['planar geometry boundary or qualification differs']


def source_errors(source):
    code = re.sub(r'\s+', '', re.sub(r'(?m)//[^\n]*', '', source))
    required = ['width.isFinite,height.isFinite,width>0,height>0',
        'minimumSineAngle.isFinite,minimumSineAngle>0,minimumSineAngle<=1',
        'minimumSegmentLength.isFinite,minimumSegmentLength>=0',
        'boundaryTolerance.isFinite,boundaryTolerance>=0',
        'guardsine>=limits.minimumSineAngleelse{return.parallel}',
        'interval.clip(base:base.x,direction:dx,extent:target.width)',
        'interval.clip(base:base.y,direction:dy,extent:target.height)',
        'interval.clip(base:sourceBase.x,direction:sourceDX,extent:source.width)',
        'interval.clip(base:sourceBase.y,direction:sourceDY,extent:source.height)',
        'letlength=tryfinite(interval.upper-interval.lower)',
        'guardlength>limits.minimumSegmentLengthelse{return.disjoint}',
        'sourceStart:point(sourceBase,sourceDX,sourceDY,at:interval.lower,in:source)',
        'targetEnd:point(base,dx,dy,at:interval.upper,in:target)',
        'guardvalue.isFiniteelse{throwPlanarPatchIntersectionError.arithmeticUnavailable}',
        'guard-value<=toleranceelse', 'guardvalue-extent<=toleranceelse']
    forbidden = ['import', 'DICOM', 'Medical', 'OneRender', 'Metal', 'unsafe', 'try!', 'fatalError', 'preconditionFailure']
    return [] if all(token in code for token in required) and not any(token in code for token in forbidden) else [
        'generic finite geometry, caller policy, clipping or refusal invariant differs']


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
    previous = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    items = ledger.get('items', [])
    if len(items) != len(previous['items']) + 1 or items[:-1] != previous['items'] or (
            dict(ledger, items=previous['items']) != previous) or items[-1].get('id') != 'C07-bounded-plane-intersection':
        errors.append('conceptual reuse history or new entry differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_presentation_retry_check', 'consolidation_planar_patch_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs: ' + path)
    if replay:
        with tempfile.TemporaryDirectory(prefix='voxelia-planar-patch-predecessor-', dir='/tmp') as directory:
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
    print(json.dumps({'gate': 'core-planar-patch', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
