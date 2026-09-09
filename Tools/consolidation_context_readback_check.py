#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Explicit resident plane readback through the shared context with immutable predecessor replay."""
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
BASE = '0d8c72c11902eeb1f96f60459754b62d32095e3d'
RECORD = 'Governance/CONSOLIDATION_CONTEXT_READBACK.json'
SOURCE = 'Sources/VoxeliaMetal/MetalRenderContext.swift'
SWIFT = {SOURCE, 'Tests/VoxeliaCoreFoundationTests/MetalContextReadbackTests.swift'}
ALLOWED = SWIFT | {RECORD, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh',
                  'Tools/consolidation_context_readback_check.py', 'Tools/Tests/test_consolidation_context_readback_check.py'}

def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside shared-context readback scope']

def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == SWIFT
    valid = valid and all(record.get(key) is False for key in ['sourceCopiedFromLegacy', 'shaderChanged',
        'rendererAdded', 'inputProfileExpanded', 'activeSelectionMade', 'acceptanceClaim', 'releaseClaim'])
    return [] if valid else ['context readback scope or qualification differs']

def source_errors(source, before):
    start = source.find('  /// Explicit offscreen execution using this context')
    end = source.find('  /// Eviction is an explicit source-owner operation;')
    if start < 0 or end < start:
        return ['shared readback operation missing']
    added = source[start:end]
    errors = []
    if source[:start] + source[end:] != before:
        errors.append('existing context lifetime or resource contracts changed')
    code = re.sub(r'\s+', '', re.sub(r'(?m)//[^\n]*', '', added))
    expected = (
        'publicfuncexecuteScalarPlaneFloat32(request:ScalarPlaneRenderRequest,'
        'residentField:MetalResidentScalarFieldHandle,maximumSampleCount:UInt64,'
        'reservationIdentity:ResourceReservationIdentity)asyncthrows->MetalScalarPlaneExecutionObservation{'
        'tryTask.checkCancellation()trybeginSourceOperation()defer{finishSourceOperation()}'
        'letresult=tryawaitexecutor.executeScalarPlaneFloat32(request:request,residentField:residentField,'
        'residency:residency,maximumSampleCount:maximumSampleCount,ledger:ledger,'
        'reservationIdentity:reservationIdentity)tryTask.checkCancellation()tryrequireOpen()returnresult}')
    if code != expected:
        errors.append('readback bypasses shared ownership, admission, executor or terminal checks')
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
            errors.append('reviewed context readback source digest differs: ' + path)
    errors += source_errors((root / SOURCE).read_text(), git('show', BASE + ':' + SOURCE))
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_image_planes_check', 'consolidation_context_readback_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs: ' + path)
    if replay:
        with tempfile.TemporaryDirectory(prefix='voxelia-context-readback-predecessor-', dir='/tmp') as directory:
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
    print(json.dumps({'gate': 'core-context-readback', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
