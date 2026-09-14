#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Bounded generic scalar masks; source and exact predecessor verification."""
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
BASE = '566e76a9495e1f1d25bf91b7373c30f225d900f3'
RECORD = 'Governance/CONSOLIDATION_SCALAR_MASK_GENERATION.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
PRODUCTION = {'Sources/VoxeliaImaging/ConnectedVoxelSelection.swift', 'Sources/VoxeliaImaging/ScalarVolumeSampler.swift', 'Sources/VoxeliaImaging/ScalarMaskGenerationContracts.swift', 'Sources/VoxeliaImaging/ScalarMaskGeneration.swift'}
BOUND = {'Sources/VoxeliaImaging/ConnectedVoxelSelection.swift', 'Tests/VoxeliaCoreFoundationTests/ScalarMaskGenerationTests.swift', 'Sources/VoxeliaImaging/ScalarMaskGeneration.swift', 'Sources/VoxeliaImaging/ScalarVolumeSampler.swift', 'Sources/VoxeliaImaging/ScalarMaskGenerationContracts.swift'}
ALLOWED = BOUND | {RECORD, LEDGER, "AGENTS.md", "Scripts/lint.sh", "Scripts/conformance.sh", "Tools/consolidation_scalar_mask_generation_check.py", "Tools/Tests/test_consolidation_scalar_mask_generation_check.py"}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside scalar-mask-generation inventory']


def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == BOUND
    valid = valid and all(record.get(k) is True for k in ['preflightsPayloadAndWork', 'fixedFrontier', 'separateInclusion', 'preservesSourceGeometry', 'sharedScalarValues'])
    valid = valid and all(record.get(k) is False for k in ['sourceCopiedFromLegacy', 'sourceSamplesChanged',
        'rendererAdded', 'inputProfileExpanded', 'productAdopted', 'acceptanceClaim', 'releaseClaim'])
    return [] if valid else ['mask ownership or qualification claim differs']


def compact(source):
    return re.sub(r'\s+', '', re.sub(r'(?m)//[^\n]*', '', source))


def source_errors(sources):
    source = {name: compact(value) for name, value in sources.items()}
    required = {'ScalarMaskGenerationContracts.swift': ['lowerBound?.isFinite!=false,upperBound?.isFinite!=false', 'lowerBound>upperBound', '!tolerance.isFinite||tolerance<0', 'field.volume.layout.byteOffset(x:seed.x,y:seed.y,z:seed.z,component:component)', 'encoder.append(field.fieldIdentity)', 'encoder.append(pipeline.contentIdentity)', 'encoder.append(connectivity.rawValue)'], 'ScalarMaskGeneration.swift': ['letfootprint=trypreflight(request,budget:budget)', 'count<=budget.maximumVoxelCount,bytes*2<=budget.maximumOutputBytes', 'working<=budget.maximumWorkingBytes,!connected||frontier>0', 'frontier.multipliedReportingOverflow(by:MemoryLayout<Int>.stride)', 'included[index/8]|=bit', 'sampler.sampleVoxel(', 'ConnectedVoxelSelection.execute(candidate:&candidate,', 'ifindex.isMultiple(of:4096){tryTask.checkCancellation()}', 'geometry:request.field.volume.geometry', 'encoder.append(request.contentIdentity)', 'encoder.append(role)'], 'ConnectedVoxelSelection.swift': ['whileletindex=frontier.pop(){tryTask.checkCancellation()', 'connectivity!=.faces||distance==1', 'connectivity!=.edges||distance<=2', 'guardcount<indices.countelse{throwScalarMaskGenerationError.frontierLimitExceeded}', 'candidate[index/8]&=~bit', 'indices=[Int](repeating:0,count:capacity)', 'tail=(tail+1)%indices.count', 'head=(head+1)%indices.count'], 'ScalarVolumeSampler.swift': ['letstored=tryvolume.storedInteger(x:x,y:y,z:z,component:component)', 'guardletvalue=tryincludedValue(stored,values:values)else{returnnil}', 'volume.calibration.apply(to:stored)']}
    errors = []
    for name, tokens in required.items():
        errors += [name + ': missing invariant ' + token for token in tokens if token not in source[name]]
    for name, value in source.items():
        for token in ['importVoxeliaMedical', 'importDICOMAdapter', 'importOneRender', 'fatalError(']:
            if token in value: errors.append(name + ': prohibited dependency or unchecked failure')
    for name, value in sources.items():
        if re.search(r"\btry!", re.sub(r"(?m)//[^\n]*", "", value)):
            errors.append(name + ": forced try is prohibited")
    return errors



def sampler_delta_errors(previous, current):
    start = current.find('    /// Exact integer-centre read')
    end = current.find('    private func includedValue(', start)
    if start < 0 or end < 0 or current[:start] + current[end:] != previous:
        return ['historical scalar reconstruction changed']
    return []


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
    sampler = 'Sources/VoxeliaImaging/ScalarVolumeSampler.swift'
    errors += sampler_delta_errors(git('show', BASE + ':' + sampler), (root / sampler).read_text())
    previous = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    items = ledger.get('items', [])
    if len(items) != len(previous['items']) + 1 or items[:-1] != previous['items'] or (
        dict(ledger, items=previous['items']) != previous) or items[-1].get('id') != 'C32-scalar-mask-generation':
        errors.append('conceptual reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_visibility_complement_check', 'consolidation_scalar_mask_generation_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs: ' + path)
    if replay:
        result = command(root, sys.executable, '-m', 'unittest', 'discover', '-s', 'Tools/Tests',
            '-p', 'test_consolidation_scalar_mask_generation_check.py')
        print(result.stdout, result.stderr, flush=True)
        if result.returncode: errors.append('mask checker mutation tests failed')
        with tempfile.TemporaryDirectory(prefix='voxelia-mask-predecessor-', dir='/tmp') as directory:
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
    print(json.dumps({'gate': 'core-scalar-mask-generation', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
