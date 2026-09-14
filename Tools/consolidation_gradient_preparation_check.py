#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Exact, bounded gradient preparation with preserved predecessor governance."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from consolidation_coordinates_check import command
from consolidation_resident_preflight_check import compact, source_errors

ROOT = Path(__file__).resolve().parents[1]
BASE = 'be5f017fa788633012215eef0946969622b0f350'
SOURCE = 'Sources/VoxeliaMetal/MetalGradientField.swift'
TEST = 'Tests/VoxeliaCoreFoundationTests/GradientFieldPreparationPerformanceTests.swift'
RECORD = 'Governance/CONSOLIDATION_GRADIENT_PREPARATION.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
BOUND = {SOURCE, TEST}
ALLOWED = BOUND | {RECORD, LEDGER, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh',
    'Tools/consolidation_gradient_preparation_check.py', 'Tools/Tests/test_consolidation_gradient_preparation_check.py'}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside gradient preparation inventory']


def preparation_errors(source):
    code = compact(source)
    required = ['count >= 1_048_576 ? 4 : 1', 'let linesPerWorker = 256',
                'for axis in 0..<3', 'try Task.checkCancellation()',
                'DispatchQueue.concurrentPerform(iterations: workerCount, execute: process)',
                'samples[count + index] = samples[index]',
                'line.indices where line[position].isFinite',
                'filtered(line, at: position, extent: line.count)']
    return ['bounded preparation missing: ' + token for token in required if compact(token) not in code] + source_errors({SOURCE: source})


def evaluate(root, replay=False):
    def git(*args):
        result = command(root, 'git', *args)
        if result.returncode: raise ValueError('Git reference unavailable')
        return result.stdout
    git('merge-base', '--is-ancestor', BASE, 'HEAD')
    errors = inventory_errors(git('diff', '--name-only', BASE, '--').splitlines()
                              + git('ls-files', '--others', '--exclude-standard').splitlines())
    if any(not (root / p).is_file() or (root / p).is_symlink() for p in ALLOWED):
        errors.append('required regular file missing')
    record = json.loads((root / RECORD).read_text())
    if record.get('baseCommit') != BASE or set(record.get('sourceSHA256', {})) != BOUND:
        errors.append('baseline binding differs')
    expected = dict(axisOrderUnchanged=True, bitwiseReferenceRequired=True, maximumWorkers=4,
                    maximumScratchFloatCount='4 * max(x, y, z)', sourcePlaneUnchanged=True,
                    shaderArtifactsUnchanged=True, publicAPIChanged=False, qualificationClaim=False)
    if any(type(record.get(k)) is not type(v) or record.get(k) != v for k,v in expected.items()):
        errors.append('contract claims differ')
    for path in BOUND:
        if hashlib.sha256((root / path).read_bytes()).hexdigest() != record['sourceSHA256'].get(path):
            errors.append('reviewed source digest differs: ' + path)
    source = (root / SOURCE).read_text()
    previous = git('show', BASE + ':' + SOURCE)
    errors += preparation_errors(source)
    # Preserve the entire scalar arithmetic function, including evaluation order.
    anchor = '  private static func filtered('
    if source[source.index(anchor):] != previous[previous.index(anchor):]:
        errors.append('filter arithmetic changed')
    frozen = previous[previous.index('enum MetalGradientField'):].replace(
        'enum MetalGradientField', 'private enum PreviousGradientField')
    if not (root / TEST).read_text().endswith(frozen): errors.append('predecessor reference changed')
    prior = json.loads(git('show', BASE + ':' + LEDGER)); ledger = json.loads((root / LEDGER).read_text())
    if ledger['items'][:-1] != prior['items'] or ledger['items'][-1].get('id') != 'C42-exact-gradient-preparation' or dict(ledger, items=prior['items']) != prior:
        errors.append('reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_support_spans_check', 'consolidation_gradient_preparation_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs')
    if replay:
        with tempfile.TemporaryDirectory(prefix='voxelia-gradient-predecessor-', dir='/tmp') as directory:
            clone = Path(directory) / 'source'
            if command(root, 'git', 'clone', '--quiet', '--shared', '--no-checkout', str(root), str(clone)).returncode:
                return errors + ['reference clone failed']
            if command(clone, 'git', 'checkout', '--quiet', '--detach', BASE).returncode:
                return errors + ['reference checkout failed']
            for script in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
                result = command(clone, 'bash', script)
                print(json.dumps({'reference': BASE, 'gate': script, 'exitCode': result.returncode}), flush=True)
                if result.returncode: errors.append('reference check failed: ' + script)
    return errors


if __name__ == '__main__':
    if sys.argv[1:] not in (['lint'], ['conformance']): sys.exit(2)
    try: errors = evaluate(ROOT, replay=sys.argv[1] == 'conformance')
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(json.dumps({'status':'failed', 'reason':str(error)})); sys.exit(2)
    print(json.dumps({'gate':'core-gradient-preparation', 'status':'fail' if errors else 'pass', 'errors':errors}))
    sys.exit(bool(errors))
