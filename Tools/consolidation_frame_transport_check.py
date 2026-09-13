#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Generic injected-time frame transport candidate; source and product timing policy remain external."""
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
BASE = '42e3f2316f07a7f21def5f024cf25deb6da14f03'
RECORD = 'Governance/CONSOLIDATION_FRAME_TRANSPORT.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
SOURCE = 'Sources/VoxeliaImaging/ScalarFrameTransport.swift'
CLIENT = 'Tools/Fixtures/FrameTransportClient.swift'
BOUND = {SOURCE, CLIENT, 'Tests/VoxeliaCoreFoundationTests/ScalarFrameTransportTests.swift'}
ALLOWED = BOUND | {RECORD, LEDGER, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh',
    'Tools/consolidation_frame_transport_check.py', 'Tools/Tests/test_consolidation_frame_transport_check.py'}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside frame-transport inventory']


def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == BOUND
    valid = valid and all(record.get(k) is True for k in ['sharedBoundedTimeline', 'injectedFiniteTime', 'overflowSafeStepping', 'strictStoppedOffset',
        'atomicRefusals', 'noClockOrExecution', 'shaderArtifactsUnchanged'])
    valid = valid and all(record.get(k) is False for k in ['sourceCopiedFromLegacy', 'medicalEligibilityInferred',
        'productAdopted', 'acceptanceClaim', 'releaseClaim', 'performanceQualification'])
    return [] if valid else ['timeline ownership or qualification claim differs']


def transport_errors(source):
    code = compact(source)
    tokens = ['publiclettimeline:ScalarFrameTimeline', 'timeline.position(atPeriodOffset:stoppedPeriodOffset)',
        'state=.stopped(offset:position.periodOffset)', 'guardtime.isFiniteelse', 'guardtime>=anchorelse',
        'letelapsed=time-anchor', 'lettotal=offset+elapsed', 'guardelapsed.isFinite,total.isFiniteelse',
        'timeline.position(atElapsed:total)', 'isPlaying:!position.isCompleted',
        'letcurrent=tryposition(at:time)guard!current.isPlayingelse{return}',
        'current.timelinePosition.isCompleted?0:current.timelinePosition.periodOffset',
        'state=.stopped(offset:current.timelinePosition.periodOffset)',
        'letcurrent=tryposition(at:time).timelinePosition.entryIndex', 'letcount=timeline.entryStarts.count',
        'current+min(delta,count-1-current)', 'delta<=-current?0:current+delta',
        'letremainder=delta%count', 'letdistance=count-current',
        'remainder>=distance?remainder-distance:current+remainder',
        'letdistance=-remainder', 'distance>current?count-(distance-current):current-distance',
        'state=.stopped(offset:timeline.entryStarts[target])',
        'guard(0..<timeline.frameCount).contains(frameIndex)else',
        'state=.stopped(offset:timeline.entryStarts[frameIndex])',
        'returncurrent.isPlaying?nil:current.timelinePosition.periodOffset']
    errors = ['transport contract missing: ' + token for token in tokens if token not in code]
    for token in ['importOnePixel', 'importFoundation', 'Task{', 'Task.sleep', 'Date(', 'DispatchTime',
                  'ProcessInfo', 'defaultRate', 'CineSchedule', 'ScalarFrameTimeline(durations:']:
        if token in code: errors.append('transport owns source interpretation or execution: ' + token)
    if code.find('guardelapsed.isFinite,total.isFiniteelse') > code.find('timeline.position(atElapsed:total)'):
        errors.append('time validation follows evaluation')
    return errors + source_errors({SOURCE: source})


def client_errors(source):
    code = compact(source)
    tokens = ['ScalarFrameTransport(timeline:timeline,stoppedPeriodOffset:offset)',
        'transport.play(at:time)', 'transport.pause(at:time)', 'transport.stoppedPeriodOffset(at:time)',
        'transport.seek(frameIndex:frame)', 'transport.step(by:steps,at:time)']
    return [] if (all(t in code for t in tokens) and '@testable' not in code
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
    errors += transport_errors((root / SOURCE).read_text())
    errors += client_errors((root / CLIENT).read_text())
    previous = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    items = ledger.get('items', [])
    if len(items) != len(previous['items']) + 1 or items[:-1] != previous['items'] or (
        dict(ledger, items=previous['items']) != previous) or items[-1].get('id') != 'C36-generic-frame-transport':
        errors.append('conceptual reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_frame_timeline_check',
            'consolidation_frame_transport_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs: ' + path)
    if replay:
        with tempfile.TemporaryDirectory(prefix='voxelia-frame-transport-predecessor-', dir='/tmp') as directory:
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
    print(json.dumps({'gate': 'core-frame-transport', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
