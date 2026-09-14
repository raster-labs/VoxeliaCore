#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Bounded spacing-metric nearest background distance; preserved predecessor replay."""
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
BASE = '5138661cef56e07c3a7fc85dc3796c3178a2719a'
RECORD = 'Governance/CONSOLIDATION_MASK_DISTANCE.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
PRODUCTION = {'Sources/VoxeliaSpatial/SquaredIndexDistanceOrder.swift', 'Sources/VoxeliaImaging/BinaryMaskDistanceTransform.swift', 'Sources/VoxeliaImaging/BinaryMaskDistanceContracts.swift'}
BOUND = {'Tests/VoxeliaCoreFoundationTests/BinaryMaskDistanceTests.swift', 'Sources/VoxeliaSpatial/SquaredIndexDistanceOrder.swift', 'Sources/VoxeliaImaging/BinaryMaskDistanceTransform.swift', 'Sources/VoxeliaImaging/BinaryMaskDistanceContracts.swift'}
ALLOWED = BOUND | {RECORD, LEDGER, "AGENTS.md", "Scripts/lint.sh", "Scripts/conformance.sh", "Tools/consolidation_mask_distance_check.py", "Tools/Tests/test_consolidation_mask_distance_check.py"}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside mask-distance inventory']


def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == BOUND
    valid = valid and all(record.get(k) is True for k in ['spacingMetricExplicit', 'exactNearestOrder', 'fixedLineStorage', 'completePayloadAndWorkPreflight', 'missingBackgroundRefuses', 'cancellationDuringSearch', 'shaderArtifactsUnchanged'])
    valid = valid and all(record.get(k) is False for k in ['sourceCopiedFromLegacy', 'sourceSamplesChanged', 'rendererAdded', 'inputProfileExpanded', 'productAdopted', 'medicalApplicabilityEstablished', 'acceptanceClaim', 'releaseClaim', 'performanceQualification'])
    return [] if valid else ['mask-distance ownership or qualification claim differs']


def compact(source):
    without_comments = re.sub(r'/\*.*?\*/|//[^\n]*', '', source, flags=re.S)
    return re.sub(r'\s+', '', without_comments)


def source_errors(sources):
    source = {name: compact(value) for name, value in sources.items()}
    errors = []
    # These are boundary guards, not a substitute for numerical runtime tests.
    for name, value in sources.items():
        if not value.startswith('// SPDX-License-Identifier: MIT') or '#if !arch(arm64)' not in value:
            errors.append('source license or platform guard missing: ' + name)
    imports = set(re.findall(r'^import (\w+)', '\n'.join(sources.values()), flags=re.M))
    if not imports <= {'VoxeliaCore', 'VoxeliaSpatial'}:
        errors.append('unexpected production import')
    for name, value in source.items():
        for token in ['importVoxeliaMedical', 'importDICOMAdapter', 'importOneRender',
                      'fatalError(', '1e18', 'MTLCreateSystemDefaultDevice(']:
            if token in value: errors.append(name + ': prohibited domain, backend or sample staging')
    for name, value in sources.items():
        # Negated optional mask membership uses `try !predicate`, not forced try.
        code = re.sub(r'/\*.*?\*/|//[^\n]*', '', value, flags=re.S)
        if re.search(r'\btry!(?=\s|[A-Za-z_(])', code): errors.append(name + ': forced try')
    return errors


def distance_errors(sources):
    code = {name: compact(value) for name, value in sources.items()}
    required = {
        'BinaryMaskDistanceTransform.swift': [
            'letfootprint=trypreflight(mask,budget:budget)',
            'varwork=DistanceEnvelopeWork(mask:mask,footprint:footprint)',
            'size.voxelCount<=budget.maximumVoxelCount', 'output<=budget.maximumOutputBytes',
            'working<=budget.maximumWorkingBytes', 'predicates<=budget.maximumPredicateCount',
            'mask.selectedVoxelCount<size.voxelCount', 'minimum.isFinite,minimum>0',
            'guardextentSquared.isFiniteelse', 'first.multipliedReportingOverflow(by:second)',
            'first.addingReportingOverflow(second)', 'nearest=[Int](repeating:-1,count:size.voxelCount)',
            'sites=[Int](repeating:-1,count:longest)', 'starts=[Int](repeating:0,count:longest)',
            'whilelow<high{tryTask.checkCancellation()',
            'predicateCount<footprint.maximumPredicateCount',
            'SquaredIndexDistanceOrder.compare(first,second,at:point,scale:scale)<0',
            'if!selected{nearest[index]=index}', 'nearest[base+position*stride]=sites[active]',
            'guardsquared.isFinite,squared>0||index==nearest[index]else',
            'encoder.append(mask.fieldIdentity)tryTask.checkCancellation()',
        ],
        'SquaredIndexDistanceOrder.swift': [
            'ifletsign=difference.certifiedSign{returnsign}',
            'return(exact(first,at:point,scale:scale)-exact(second,at:point,scale:scale)).sign',
            'Int(exactly:Double(value[$0]))==value[$0]',
            '(ExactBinary(site[axis])-ExactBinary(point[axis]))*ExactBinary(scale[axis])',
        ],
        'BinaryMaskDistanceContracts.swift': [
            'maximumVoxelCount>0', 'maximumOutputBytes>0', 'maximumWorkingBytes>0', 'maximumPredicateCount>0',
        ],
    }
    errors = [name + ': distance guard missing: ' + token
              for name, tokens in required.items() for token in tokens if token not in code.get(name, '')]
    transform = code.get('BinaryMaskDistanceTransform.swift', '')
    if transform.find('varwork=DistanceEnvelopeWork') < transform.find('letfootprint=trypreflight'):
        errors.append('distance execution precedes admission')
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
    errors += distance_errors({Path(p).name: (root / p).read_text() for p in PRODUCTION})
    previous = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    items = ledger.get('items', [])
    if len(items) != len(previous['items']) + 1 or items[:-1] != previous['items'] or (
        dict(ledger, items=previous['items']) != previous) or items[-1].get('id') != 'C17-mask-distance':
        errors.append('conceptual reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_smoothing_check', 'consolidation_mask_distance_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs: ' + path)
    if replay:
        result = command(root, sys.executable, '-m', 'unittest', 'discover', '-s', 'Tools/Tests',
            '-p', 'test_consolidation_mask_distance_check.py')
        print(result.stdout, result.stderr, flush=True)
        if result.returncode: errors.append('mask-distance checker mutation tests failed')
        with tempfile.TemporaryDirectory(prefix='voxelia-mask-distance-predecessor-', dir='/tmp') as directory:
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
    print(json.dumps({'gate': 'core-mask-distance', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
