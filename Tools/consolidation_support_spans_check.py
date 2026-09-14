#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Exact support-component traversal successor; no public policy or shader changes."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from consolidation_coordinates_check import command
from consolidation_resident_preflight_check import compact, source_errors

ROOT = Path(__file__).resolve().parents[1]
BASE = '01a795dfbf02be4a06d37931da6fe0789b36b1d2'
SOURCE = 'Sources/VoxeliaImaging/ScalarSupportComponents.swift'
CALLER = 'Sources/VoxeliaImaging/ScalarVolumeSupportExclusion.swift'
TEST = 'Tests/VoxeliaCoreFoundationTests/ScalarSupportComponentsTests.swift'
RECORD = 'Governance/CONSOLIDATION_SUPPORT_SPANS.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
BOUND = {SOURCE, CALLER, TEST}
ALLOWED = BOUND | {RECORD, LEDGER, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh',
                  'Tools/consolidation_support_spans_check.py', 'Tools/Tests/test_consolidation_support_spans_check.py'}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside support-span inventory']


def record_errors(record):
    if record.get('baseCommit') != BASE or set(record.get('sourceSHA256', {})) != BOUND:
        return ['source baseline binding differs']
    required = ['exact26Connectivity', 'stableComponentOrderAndReports', 'sourceClassificationUnchanged',
                'queueStoresRowSpans', 'shaderArtifactsUnchanged']
    prohibited = ['publicAPIChanged', 'sourceCopiedFromLegacy', 'productAdopted', 'acceptanceClaim',
                  'releaseClaim', 'performanceQualification']
    return [] if all(record.get(k) is True for k in required) and all(record.get(k) is False for k in prohibited) else ['claim differs']


def span_errors(source):
    code = compact(source)
    required = ['flags.count==dimensions.voxelCount', 'flags.count<Int(Int32.max)',
                'forseedinflags.indices', 'Int32(result.sizes.count+1)',
                'queue.removeAll(keepingCapacity:true)', 'queue.append(Int32(first))',
                'result.labels[index]=label', 'flags[index]&2!=0', 'tryTask.checkCancellation()',
                'for dz in -1...1', 'for dy in -1...1', '(dy!=0||dz!=0)',
                'letlower=max(0,x-1)', 'letupper=min(nx-1,end%nx+1)',
                'column=trydiscover(index,label:label)-row+1']
    errors = ['span contract missing: ' + token for token in required if compact(token) not in code]
    if 'public ' in source or 'queue.append(Int32(index))' in source:
        errors.append('public authority or voxel queue added')
    return errors + source_errors({SOURCE: source})


def caller_errors(previous, current):
    start = previous.index('        // 26-connected labelling')
    end = previous.index('        let componentCount = sizes.count', start)
    replacement = '''        let nx = dimensions.x, ny = dimensions.y, nz = dimensions.z
        let components = try ScalarSupportComponents.label(flags, dimensions: dimensions)
        let labels = components.labels
        let sizes = components.sizes
        let denseCounts = components.denseCounts
        let faces = components.faces
'''
    return [] if current == previous[:start] + replacement + previous[end:] else ['classification or output changed']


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
    errors += span_errors((root / SOURCE).read_text())
    errors += caller_errors(git('show', BASE + ':' + CALLER), (root / CALLER).read_text())
    previous = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    items = ledger.get('items', [])
    if len(items) != len(previous['items']) + 1 or items[:-1] != previous['items'] or (
            dict(ledger, items=previous['items']) != previous) or items[-1].get('id') != 'C28-exact-support-span-labeling':
        errors.append('conceptual reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_frame_transport_check',
                                                       'consolidation_support_spans_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs')
    if replay:
        with tempfile.TemporaryDirectory(prefix='voxelia-support-span-predecessor-', dir='/tmp') as directory:
            clone = Path(directory) / 'source'
            if command(root, 'git', 'clone', '--quiet', '--shared', '--no-checkout', str(root), str(clone)).returncode:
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
    print(json.dumps({'gate': 'core-support-spans', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
