#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Bounded destination-weighted voxel path; preserved predecessor replay."""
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
BASE = '170b6f7790ee2d063edb9b7019acf26009976ed1'
RECORD = 'Governance/CONSOLIDATION_WEIGHTED_PATH.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
PRODUCTION = {'Sources/VoxeliaImaging/WeightedVoxelPathContracts.swift', 'Sources/VoxeliaImaging/WeightedVoxelPathExtraction.swift'}
BOUND = {'Sources/VoxeliaImaging/WeightedVoxelPathContracts.swift', 'Tests/VoxeliaCoreFoundationTests/WeightedVoxelPathTests.swift', 'Sources/VoxeliaImaging/WeightedVoxelPathExtraction.swift'}
ALLOWED = BOUND | {RECORD, LEDGER, "AGENTS.md", "Scripts/lint.sh", "Scripts/conformance.sh", "Tools/consolidation_weighted_path_check.py", "Tools/Tests/test_consolidation_weighted_path_check.py"}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside weighted-path inventory']


def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == BOUND
    valid = valid and all(record.get(k) is True for k in ['destinationWeightedSpacingMetric', 'deterministicCostAndIndexTies', 'fixedIndexedHeap', 'completePayloadAndWorkPreflight', 'explicitRefusals', 'cancellationDuringSearch', 'shaderArtifactsUnchanged'])
    valid = valid and all(record.get(k) is False for k in ['sourceCopiedFromLegacy', 'sourceSamplesChanged', 'rendererAdded', 'inputProfileExpanded', 'productAdopted', 'medicalApplicabilityEstablished', 'acceptanceClaim', 'releaseClaim', 'performanceQualification'])
    return [] if valid else ['weighted-path ownership or qualification claim differs']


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


REQUIRED = {'WeightedVoxelPathContracts.swift': ['distanceField.maskFieldIdentity == mask.fieldIdentity', 'distanceField.geometry == mask.geometry', 'distanceField.squaredDistances.count == mask.geometry.dimensions.voxelCount', 'distanceField.nearestBackgroundIndices.count == mask.geometry.dimensions.voxelCount', 'distancePreference.isFinite, distancePreference >= 0', 'seed.x >= 0, seed.x < size.x', 'seed.z >= 0, seed.z < size.z', 'guard try mask.contains(x: seed.x, y: seed.y, z: seed.z)', 'encoder.append(mask.fieldIdentity); encoder.append(distanceField.requestIdentity)', 'encoder.append(UInt64(seed.x)); encoder.append(UInt64(seed.y)); encoder.append(UInt64(seed.z))', 'encoder.append(connectivity.rawValue); try encoder.append(self.distancePreference)', 'maximumVoxelCount > 0', 'maximumOutputBytes > 0', 'maximumWorkingBytes > 0', 'maximumFrontierCount > 0', 'maximumPathCount > 0', 'maximumNeighborCount > 0', 'maximumHeapComparisonCount > 0'], 'WeightedVoxelPathExtraction.swift': ['let footprint = try preflight(request, budget: budget)', 'var work = WeightedPathWork(request: request, footprint: footprint)', 'count <= budget.maximumVoxelCount', 'output <= budget.maximumOutputBytes', 'working <= budget.maximumWorkingBytes', 'neighbors <= budget.maximumNeighborCount', 'comparisons <= budget.maximumHeapComparisonCount', 'let frontier = min(count, budget.maximumFrontierCount)', 'let path = min(request.mask.selectedVoxelCount, budget.maximumPathCount)', 'first.multipliedReportingOverflow(by: second)', 'first.addingReportingOverflow(second)', 'costs = [Double](repeating: .infinity, count: size.voxelCount)', 'predecessors = [Int](repeating: -1, count: size.voxelCount)', 'positions = [Int](repeating: -1, count: size.voxelCount)', 'heap = [Int](repeating: -1, count: footprint.frontierCapacity)', 'while heapCount > 0 { try Task.checkCancellation()', 'neighborCount < footprint.maximumNeighborCount', 'candidate.isFinite, candidate > costs[current]', 'if candidate < costs[next]', 'request.distanceField.squaredDistances[destination].squareRoot()', '1 + request.distancePreference * max(0, (maximumRadius - radius) / maximumRadius)', 'edge.isFinite, edge > 0', 'count < footprint.pathCapacity', 'while index != first { try Task.checkCancellation()', 'heapComparisonCount < footprint.maximumHeapComparisonCount', 'costs[first] == costs[second] && first < second', 'heapCount < heap.count', 'positions[result] = -2', 'while position < heapCount / 2 { try Task.checkCancellation()', 'let indices = try work.execute() try Task.checkCancellation()']}

def weighted_path_errors(sources):
    code = {name: compact(value) for name, value in sources.items()}
    errors = [name + ": path guard missing: " + token for name, tokens in REQUIRED.items()
              for token in tokens if compact(token) not in code.get(name, "")]
    execution = code.get("WeightedVoxelPathExtraction.swift", "")
    if execution.find("varwork=WeightedPathWork") < execution.find("letfootprint=trypreflight"):
        errors.append("path execution precedes admission")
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
    errors += weighted_path_errors({Path(p).name: (root / p).read_text() for p in PRODUCTION})
    previous = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    items = ledger.get('items', [])
    if len(items) != len(previous['items']) + 1 or items[:-1] != previous['items'] or (
        dict(ledger, items=previous['items']) != previous) or items[-1].get('id') != 'C17-weighted-path':
        errors.append('conceptual reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_mask_distance_check', 'consolidation_weighted_path_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs: ' + path)
    if replay:
        result = command(root, sys.executable, '-m', 'unittest', 'discover', '-s', 'Tools/Tests',
            '-p', 'test_consolidation_weighted_path_check.py')
        print(result.stdout, result.stderr, flush=True)
        if result.returncode: errors.append('weighted-path checker mutation tests failed')
        with tempfile.TemporaryDirectory(prefix='voxelia-weighted-path-predecessor-', dir='/tmp') as directory:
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
    print(json.dumps({'gate': 'core-weighted-path', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
