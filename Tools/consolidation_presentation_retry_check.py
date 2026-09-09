#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Bounded retry of an unobserved drawable using the same completed GPU frame."""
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
BASE = '63969e0216499ea00954dba17940ae6c3c70201d'
RECORD = 'Governance/CONSOLIDATION_PRESENTATION_RETRY.json'
FRAME = 'Sources/VoxeliaMetal/MetalFramePresentation.swift'
EXECUTOR = 'Sources/VoxeliaMetal/MetalVolumeExecutor.swift'
PROBE = 'Tests/Probes/MetalPlanePresentation/Sources/MetalPlanePresentationProbe/SharedContextProbe.swift'
SWIFT = {FRAME, EXECUTOR, PROBE}
ALLOWED = SWIFT | {RECORD, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh',
                  'Tools/consolidation_presentation_retry_check.py', 'Tools/Tests/test_consolidation_presentation_retry_check.py'}

def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside bounded presentation retry scope']

def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == SWIFT
    valid = valid and all(record.get(key) is False for key in ['sourceCopiedFromLegacy', 'shaderChanged',
        'rendererAdded', 'inputProfileExpanded', 'activeSelectionMade', 'acceptanceClaim', 'releaseClaim'])
    return [] if valid else ['presentation retry scope or qualification differs']

def compact(source):
    return re.sub(r'\s+', '', re.sub(r'(?m)//[^\n]*', '', source))

def source_errors(sources, before):
    errors = []
    frame = sources[FRAME]
    start = frame.find('      // Keep one committed semantic frame.')
    end = frame.find('      let presented: RenderPresentedObservation', start)
    old_start = before[FRAME].find('      let presentation = try await unsafe present(')
    old_end = before[FRAME].find('      let presented: RenderPresentedObservation', old_start)
    if min(start, end, old_start, old_end) < 0:
        errors.append('bounded retry block missing')
    else:
        restored = (frame[:start] + before[FRAME][old_start:old_end] + frame[end:]).replace(
            '      var acquired = try await target.acquire(', '      let acquired = try await target.acquire(', 1)
        if restored != before[FRAME]: errors.append('existing admission, commit, publication or drain changed')
        code = compact(frame[start:end])
        tokens = ['observationAttempt:.initial', 'catchletattemptasUnobservedPresentationAttempt',
                  'tryawaittarget.finish(drawableID:acquired.drawableID)drawableLease=niltryTask.checkCancellation()',
                  'acquired=tryawaittarget.acquire(semantic:semanticLease,expectedDeviceRegistryID:deviceRegistryID)',
                  'drawableLease=acquired', 'retry.gpuDuration.nanoseconds.addingReportingOverflow(attempt.gpuDuration.nanoseconds)',
                  'guard!overflowelse{throwMetalContractError.gpuTimingUnavailable}',
                  'presentation=try.init(instant:retry.instant,evidence:retry.evidence,gpuDuration:.init(nanoseconds:totalGPU))']
        if not all(token in code for token in tokens) or code.count('tryawaitunsafepresent(') != 2:
            errors.append('retry ownership, limit, cancellation, timing or evidence changed')
    executor = sources[EXECUTOR]
    start = executor.find('  /// A dropped on-demand drawable')
    end = executor.find('  struct PresentedFrame {', start)
    if min(start, end) < 0:
        errors.append('bounded observation policy missing')
    else:
        policy = compact(executor[start:end])
        if 'varpollCount:Int{self==.initial?25:250}' not in policy:
            errors.append('observation bounds changed')
        restored = executor[:start] + executor[end:]
        restored = restored.replace('onGlass: OnGlassSink? = nil,\n    observationAttempt: PresentationObservationAttempt = .terminal',
                                    'onGlass: OnGlassSink? = nil', 1)
        restored = restored.replace('0..<observationAttempt.pollCount', '0..<250', 1)
        restored = restored.replace('      if observationAttempt == .initial {\n        throw UnobservedPresentationAttempt(gpuDuration: try gpuDuration(commandBuffer))\n      }\n', '', 1)
        if restored != before[EXECUTOR]: errors.append('existing GPU execution or terminal observation changed')
    probe = compact(sources[PROBE])
    if not all(token in probe for token in ['ifidleResume{tryawaitTask.sleep(for:.seconds(4))}',
            'recorded==5', 'beforeClose.residency.lifetimePublicationCount==1',
            'beforeClose.residency.lifetimeReuseCount==5', 'closed.resources.activeReservationCount==0',
            'gpuPresentationNanoseconds:survivor.gpuPresentationDuration.nanoseconds']):
        errors.append('idle probe source, observation or drain witness missing')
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
            errors.append('reviewed presentation retry source digest differs: ' + path)
    errors += source_errors({path: (root / path).read_text() for path in SWIFT},
                            {path: git('show', BASE + ':' + path) for path in SWIFT})
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_context_readback_check', 'consolidation_presentation_retry_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs: ' + path)
    if replay:
        with tempfile.TemporaryDirectory(prefix='voxelia-presentation-retry-predecessor-', dir='/tmp') as directory:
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
    print(json.dumps({'gate': 'core-presentation-retry', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
