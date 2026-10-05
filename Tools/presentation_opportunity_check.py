#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Host-clock retry scope, positive evidence and exact predecessor preservation."""
import hashlib
import json
from pathlib import Path
import sys
import tempfile
from consolidation_coordinates_check import command
from consolidation_resident_preflight_check import compact, source_errors

ROOT = Path(__file__).resolve().parents[1]
BASE = 'c6b9ff9db8f22cc2840e3648f68bb24d133f6688'
RECORD = 'Governance/PRESENTATION_OPPORTUNITY.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
EXECUTOR = 'Sources/VoxeliaMetal/MetalVolumeExecutor.swift'
TARGET = 'Sources/VoxeliaMetal/MetalLayerPresentationTarget.swift'
CLOCK = 'Sources/VoxeliaMetal/MetalPresentationAttemptClock.swift'
BOUND = {EXECUTOR, TARGET, CLOCK,
    'Tests/VoxeliaCoreFoundationTests/MetalPresentationAttemptClockTests.swift',
    'Tests/VoxeliaCoreFoundationTests/MetalPresentationOpportunityEvidenceTests.swift'}
ALLOWED = BOUND | {RECORD, LEDGER, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh',
    'Tools/presentation_opportunity_check.py', 'Tools/Tests/test_presentation_opportunity_check.py'}
BEGIN = '    // The scheduled presentation is now eligible for display. Poll both\n'
END = '    guard let seconds = presentedSeconds else {\n'
REQUIRED = {
    EXECUTOR: ['let opportunity = observationAttempt == .initial',
        '? lease.initialPresentationOpportunity.map { MetalPresentationAttemptClock(wait: $0) }',
        'callbackSeconds.isFinite, callbackSeconds > 0',
        'if propertySeconds.isFinite, propertySeconds > 0',
        'if opportunity?.isComplete == true { break }',
        '} catch {\n      await opportunity?.finish()\n      throw error\n    }',
        'await opportunity?.finish()\n    guard let seconds = presentedSeconds else',
        'throw UnobservedPresentationAttempt(gpuDuration: try gpuDuration(commandBuffer))',
        'throw MetalContractError.presentationTimeout'],
    TARGET: ['initialPresentationOpportunity: (@MainActor @Sendable () async throws -> Void)? = nil',
        'self.initialPresentationOpportunity = initialPresentationOpportunity',
        'initialPresentationOpportunity: initialPresentationOpportunity'],
    CLOCK: ['try await wait()\n        try Task.checkCancellation()\n        state.complete()',
        'func finish() async {\n    task.cancel()\n    await task.value',
        'var isComplete: Bool { state.isComplete() }', 'lock.withLock { ready = true }']
}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside presentation-opportunity inventory']


def unchanged_executor_errors(before, after):
    try:
        old_prefix, old_wait = before.split(BEGIN)
        new_prefix, new_wait = after.split(BEGIN)
        _, old_suffix = old_wait.split(END, 1)
        _, new_suffix = new_wait.split(END, 1)
    except ValueError:
        return ['presentation observation boundary missing']
    return [] if old_prefix == new_prefix and old_suffix == new_suffix else [
        'execution, scheduling, timeout or pixel calculations changed outside observation wait']


def contract_errors(sources):
    errors = source_errors(sources)
    for path, tokens in REQUIRED.items():
        errors += ['missing presentation invariant: ' + path + ': ' + token for token in tokens
                   if compact(token) not in compact(sources[path])]
    return errors


def record_errors(record):
    hashes = record.get('sourceSHA256')
    valid = record.get('baseCommit') == BASE and isinstance(hashes, dict) and set(hashes) == BOUND
    for key in ['timingOnly', 'requiresPositiveTimestamp', 'retryCountUnchanged', 'clockJoined']:
        valid = valid and record.get(key) is True
    for key in ['domainMeaning', 'productAdopted', 'qualificationClaim']:
        valid = valid and record.get(key) is False
    return [] if valid else ['presentation-opportunity claims differ']


def evaluate(root, replay=False):
    def git(*args):
        result = command(root, 'git', *args)
        if result.returncode:
            raise ValueError('Git input unavailable')
        return result.stdout
    git('merge-base', '--is-ancestor', BASE, 'HEAD')
    errors = inventory_errors(git('diff', '--name-only', BASE, '--').splitlines()
        + git('ls-files', '--others', '--exclude-standard').splitlines())
    if any(not (root / path).is_file() or (root / path).is_symlink() for path in ALLOWED):
        return errors + ['required regular file missing']
    record = json.loads((root / RECORD).read_text())
    errors += record_errors(record)
    for path in BOUND:
        if hashlib.sha256((root / path).read_bytes()).hexdigest() != record.get('sourceSHA256', {}).get(path):
            errors.append('reviewed source digest differs: ' + path)
    errors += contract_errors({path: (root / path).read_text() for path in REQUIRED})
    errors += unchanged_executor_errors(git('show', BASE + ':' + EXECUTOR), (root / EXECUTOR).read_text())
    prior = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    if (ledger['items'][:-1] != prior['items'] or ledger['items'][-1].get('id') != 'C56-presentation-opportunity'
            or dict(ledger, items=prior['items']) != prior):
        errors.append('reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('native_2d_region_projection_check',
            'presentation_opportunity_check')
        if (root / path).read_text() != expected:
            errors.append('verification routing differs')
    if replay:
        with tempfile.TemporaryDirectory(prefix='voxelia-presentation-predecessor-', dir='/tmp') as directory:
            clone = Path(directory) / 'source'
            for args in [('clone', '--quiet', '--shared', '--dissociate', '--no-checkout', str(root), str(clone)),
                         ('-C', str(clone), 'checkout', '--quiet', '--detach', BASE)]:
                if command(root, 'git', *args).returncode:
                    return errors + ['reference clone/checkout failed']
            for script in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
                result = command(clone, 'bash', script)
                print(json.dumps({'reference': BASE, 'gate': script, 'exitCode': result.returncode}), flush=True)
                if result.returncode:
                    print(result.stdout, result.stderr, flush=True)
                    errors.append('reference failed: ' + script)
    return errors


if __name__ == '__main__':
    if sys.argv[1:] not in (['lint'], ['conformance']):
        sys.exit(2)
    try:
        errors = evaluate(ROOT, replay=sys.argv[1] == 'conformance')
    except (OSError, ValueError, KeyError) as error:
        print(json.dumps({'status': 'failed', 'reason': str(error)}))
        sys.exit(2)
    print(json.dumps({'gate': 'core-presentation-opportunity', 'errors': errors}))
    sys.exit(bool(errors))
