#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Generic frame timeline candidate; no Medical timing admission or product adoption."""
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
from consolidation_resident_preflight_check import compact, source_errors

ROOT = Path(__file__).resolve().parents[1]
BASE = 'a13a8acdc181f19e6759518dd0e97cf949cf2728'
RECORD = 'Governance/CONSOLIDATION_FRAME_TIMELINE.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
SOURCE = 'Sources/VoxeliaImaging/ScalarFrameTimeline.swift'
CLIENT = 'Tools/Fixtures/FrameTimelineClient.swift'
BOUND = {SOURCE, CLIENT, 'Tests/VoxeliaCoreFoundationTests/ScalarFrameTimelineTests.swift'}
ALLOWED = BOUND | {RECORD, LEDGER, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh',
    'Tools/consolidation_frame_timeline_check.py', 'Tools/Tests/test_consolidation_frame_timeline_check.py'}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside frame-timeline inventory']


def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == BOUND
    valid = valid and all(record.get(k) is True for k in ['explicitDurationsAndMode', 'boundedPayloadAndWork',
        'finiteAdvancingPrefixSums', 'strictStoppedOffset', 'noClockOrExecution', 'shaderArtifactsUnchanged'])
    valid = valid and all(record.get(k) is False for k in ['sourceCopiedFromLegacy', 'medicalEligibilityInferred',
        'productAdopted', 'acceptanceClaim', 'releaseClaim', 'performanceQualification'])
    return [] if valid else ['timeline ownership or qualification claim differs']


def timeline_errors(source):
    code = compact(source)
    tokens = ['maximumFrameCount>0,maximumEntryCount>0,maximumPayloadBytes>0', 'guardcount>0else',
        'count<=budget.maximumFrameCount', 'count.addingReportingOverflow(reverseCount)',
        'count.addingReportingOverflow(entries)', 'elements.multipliedReportingOverflow(by:MemoryLayout<Double>.stride)',
        '!countOverflow,!elementsOverflow,!bytesOverflow', 'entries<=budget.maximumEntryCount',
        'bytes<=budget.maximumPayloadBytes', 'letindex=entry<count?entry:count-2-(entry-count)',
        'duration.isFinite,duration>0', 'next.isFinite,next>sum', 'tryTask.checkCancellation()',
        'encoder.append(mode.rawValue)', 'tryencoder.append(duration)', 'guardelapsed.isFinite,elapsed>=0else',
        'elapsed.truncatingRemainder(dividingBy:periodDuration)',
        'mode==.once?offset<=periodDuration:offset<periodDuration',
        'ifentryStarts[middle]>offset{upper=middle}else{lower=middle+1}',
        'letentry=max(0,lower-1)', 'frameCount-2-(entry-frameCount)',
        'withinFrameOffset:min(durations[frame],max(0,offset-entryStarts[entry]))']
    errors = ['timeline contract missing: ' + token for token in tokens if token not in code]
    if code.find('bytes<=budget.maximumPayloadBytes') > code.find('starts.reserveCapacity(entries)'):
        errors.append('payload admission follows allocation')
    for token in ['importOnePixel', 'importFoundation', 'Task.sleep', 'Date(', 'DispatchTime', 'defaultRate']:
        if token in code: errors.append('timeline owns external timing or execution: ' + token)
    return errors + source_errors({SOURCE: source})


def client_errors(source):
    code = compact(source)
    return [] if ('ScalarFrameTimeline(durations:durations,mode:mode,budget:budget)' in code
        and 'timeline.position(atPeriodOffset:offset)' in code and '@testable' not in code
        and set(re.findall(r'^import (\w+)', source, flags=re.M)) == {'VoxeliaImaging'}) else ['public client differs']


def evaluate(root, replay=False):
    def git(*args):
        result = command(root, 'git', *args)
        if result.returncode: raise ValueError('Git input unavailable')
        return result.stdout
    git('merge-base', '--is-ancestor', BASE, 'HEAD')
    errors = inventory_errors(git('diff', '--name-only', BASE, '--').splitlines()
        + git('ls-files', '--others', '--exclude-standard').splitlines())
    if any(not (root / p).is_file() or (root / p).is_symlink() for p in ALLOWED):
        errors.append('required regular file missing')
    record = json.loads((root / RECORD).read_text())
    errors += record_errors(record)
    for path in BOUND:
        if hashlib.sha256((root / path).read_bytes()).hexdigest() != record.get('sourceSHA256', {}).get(path):
            errors.append('reviewed source digest differs: ' + path)
    errors += timeline_errors((root / SOURCE).read_text())
    errors += client_errors((root / CLIENT).read_text())
    previous = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    items = ledger.get('items', [])
    if len(items) != len(previous['items']) + 1 or items[:-1] != previous['items'] or (
        dict(ledger, items=previous['items']) != previous) or items[-1].get('id') != 'C36-generic-frame-timeline':
        errors.append('conceptual reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_resident_preflight_check',
            'consolidation_frame_timeline_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs: ' + path)
    if replay:
        with tempfile.TemporaryDirectory(prefix='voxelia-frame-timeline-predecessor-', dir='/tmp') as directory:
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
    print(json.dumps({'gate': 'core-frame-timeline', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
