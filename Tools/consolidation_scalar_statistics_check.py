#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Bounded scalar population statistics; source and exact predecessor verification."""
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
BASE = '4060e035cd812ab32cc60f9c76db1a026b259c3c'
RECORD = 'Governance/CONSOLIDATION_SCALAR_STATISTICS.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
PRODUCTION = {'Sources/VoxeliaImaging/ScalarVolumeStatisticsContracts.swift', 'Sources/VoxeliaImaging/ScalarVolumeStatistics.swift'}
BOUND = {'Sources/VoxeliaImaging/ScalarVolumeStatisticsContracts.swift', 'Tests/VoxeliaCoreFoundationTests/ScalarVolumeStatisticsTests.swift', 'Sources/VoxeliaImaging/ScalarVolumeStatistics.swift'}
ALLOWED = BOUND | {RECORD, LEDGER, "AGENTS.md", "Scripts/lint.sh", "Scripts/conformance.sh", "Tools/consolidation_scalar_statistics_check.py", "Tools/Tests/test_consolidation_scalar_statistics_check.py"}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside scalar-statistics inventory']


def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == BOUND
    valid = valid and all(record.get(k) is True for k in ['preflightsWork', 'separateExclusion', 'scaledCentralMoment', 'constantAdditionalSamplePayload', 'preservesSourceGeometry', 'sharedScalarValues'])
    valid = valid and all(record.get(k) is False for k in ['sourceCopiedFromLegacy', 'sourceSamplesChanged',
        'rendererAdded', 'inputProfileExpanded', 'productAdopted', 'acceptanceClaim', 'releaseClaim'])
    return [] if valid else ['statistics ownership or qualification claim differs']


def compact(source):
    without_comments = re.sub(r'/\*.*?\*/|//[^\n]*', '', source, flags=re.S)
    return re.sub(r'\s+', '', without_comments)


def source_errors(sources):
    source = {name: compact(value) for name, value in sources.items()}
    required = {
        'ScalarVolumeStatisticsContracts.swift': [
            'mask.geometry!=field.volume.geometry', 'encoder.append(field.fieldIdentity)',
            'encoder.append(pipeline.contentIdentity)', 'encoder.append(mask.fieldIdentity)',
            'maximumVoxelCount>=0', 'additionalSamplePayloadBytes:Int=0'],
        'ScalarVolumeStatistics.swift': [
            'count<=budget.maximumVoxelCount', 'letfootprint=trypreflight(request,budget:budget)',
            'ifvisited.isMultiple(of:4096){tryTask.checkCancellation()}',
            'try!mask.contains(x:x,y:y,z:z)',
            'sampler.sampleVoxel(x:x,y:y,z:z,values:request.values)',
            'footprint.maximumSampleReadCount-accumulator.count',
            'tryTask.checkCancellation()returntry.init(requestIdentity:request.contentIdentity',
            'guardcount>0else{returnnil}', 'value.isFinite,count<Int.max',
            'nextMean=mean+delta/Double(nextCount)',
            'mean*(Double(count)/Double(nextCount))+value/Double(nextCount)',
            'value/2-mean/2,value/2-nextMean/2,multiplier:4',
            'momentSum*=ratio*ratio', 'momentScale*(momentSum/Double(count)).squareRoot()',
            'guarddeviation.isFiniteelse', 'guardfirst.sign==second.signelse']}
    errors = []
    for name, tokens in required.items():
        errors += [name + ': missing invariant ' + token for token in tokens if token not in source[name]]
    for name, value in source.items():
        for token in ['importVoxeliaMedical', 'importDICOMAdapter', 'importOneRender',
                      'fatalError(', '[Double](repeating:', 'MTLCreateSystemDefaultDevice(']:
            if token in value: errors.append(name + ': prohibited domain, backend or sample staging')
    for name, value in sources.items():
        # Negated optional mask membership uses `try !predicate`, not forced try.
        code = re.sub(r'/\*.*?\*/|//[^\n]*', '', value, flags=re.S)
        if re.search(r'\btry!(?=\s|[A-Za-z_(])', code): errors.append(name + ': forced try')
    return errors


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
    errors += source_errors({Path(p).name: (root / p).read_text() for p in PRODUCTION if p.endswith(('.swift', '.metal'))})
    previous = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    items = ledger.get('items', [])
    if len(items) != len(previous['items']) + 1 or items[:-1] != previous['items'] or (
        dict(ledger, items=previous['items']) != previous) or items[-1].get('id') != 'C34-scalar-statistics':
        errors.append('conceptual reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_scalar_mask_generation_check', 'consolidation_scalar_statistics_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs: ' + path)
    if replay:
        result = command(root, sys.executable, '-m', 'unittest', 'discover', '-s', 'Tools/Tests',
            '-p', 'test_consolidation_scalar_statistics_check.py')
        print(result.stdout, result.stderr, flush=True)
        if result.returncode: errors.append('statistics checker mutation tests failed')
        with tempfile.TemporaryDirectory(prefix='voxelia-statistics-predecessor-', dir='/tmp') as directory:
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
    print(json.dumps({'gate': 'core-scalar-statistics', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
