#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Positive callback wake, bounded fallback and exact predecessor preservation."""
import hashlib
import json
from pathlib import Path
import sys
import tempfile
from consolidation_coordinates_check import command
from consolidation_resident_preflight_check import compact, source_errors

ROOT = Path(__file__).resolve().parents[1]
BASE = '1dd0bbe515ad9c3a2e00d0cab0121481cb385fe7'
RECORD = 'Governance/PRESENTATION_CALLBACK.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
EXECUTOR = 'Sources/VoxeliaMetal/MetalVolumeExecutor.swift'
SIGNAL = 'Sources/VoxeliaMetal/MetalPresentationCallbackSignal.swift'
BOUND = {EXECUTOR, SIGNAL,
    'Tests/VoxeliaCoreFoundationTests/MetalPresentationCallbackSignalTests.swift'}
ALLOWED = BOUND | {RECORD, LEDGER, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh',
    'Tools/presentation_callback_check.py', 'Tools/Tests/test_presentation_callback_check.py'}
SUBSTITUTIONS = [
    ('    let presentedCallback = MetalCallbackBox<Double>()\n',
     '    let presentedCallback = MetalPresentationCallbackSignal()\n'),
    ('        try await Task.sleep(for: .milliseconds(8))\n',
     '        try await presentedCallback.wait(upTo: .milliseconds(8))\n')]
REQUIRED = {
    SIGNAL: ['final class MetalPresentationCallbackSignal: @unchecked Sendable',
        'guard seconds.isFinite, seconds > 0 else { return }',
        'if self.seconds == nil { self.seconds = seconds }',
        'func recordedValue() -> Double? { lock.withLock { seconds } }',
        'guard self.outcome == nil else { return nil as CheckedContinuation<Void, any Error>? }',
        'self.continuation = nil',
        'if let outcome { resume(continuation, outcome: outcome) }',
        'case .cancelled: continuation.resume(throwing: CancellationError())',
        'try await waitForCallbackOrFallback { try await Task.sleep(for: interval) }',
        'guard recordedValue() == nil else { return }',
        'try await withThrowingTaskGroup(of: Void.self) { group in',
        'group.addTask { try await self.waitForCallback() }',
        'group.addTask { try await fallback() }',
        'defer { group.cancelAll() }', 'try await group.next()',
        'lock.withLock { if waiter === waiting { waiter = nil } }',
        'if seconds != nil { return false }',
        'guard waiter == nil else { return nil as Bool? }',
        'if admitted == false { waiting.signal() }',
        'if admitted == nil { waiting.cancel() }',
        'waiting.install(continuation)',
        '} onCancel: {\n      waiting.cancel()\n    }\n    try Task.checkCancellation()']
}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside presentation-callback inventory']


def unchanged_executor_errors(before, after):
    for old, new in SUBSTITUTIONS:
        if before.count(old) != 1:
            return ['presentation callback substitution boundary differs']
        before = before.replace(old, new, 1)
    return [] if before == after else [
        'executor differs beyond callback signal and eight-millisecond fallback substitution']


def contract_errors(sources):
    errors = source_errors(sources)
    for path, tokens in REQUIRED.items():
        errors += ['missing callback invariant: ' + path + ': ' + token for token in tokens
                   if compact(token) not in compact(sources[path])]
    return errors


def record_errors(record):
    hashes = record.get('sourceSHA256')
    valid = record.get('baseCommit') == BASE and isinstance(hashes, dict) and set(hashes) == BOUND
    for key in ['timingOnly', 'requiresPositiveTimestamp', 'retryCountUnchanged', 'clockJoined',
                'callbackWake', 'fallbackEightMilliseconds', 'waiterBounded', 'childrenJoined']:
        valid = valid and record.get(key) is True
    for key in ['domainMeaning', 'productAdopted', 'qualificationClaim', 'latencyAcceptanceClaim']:
        valid = valid and record.get(key) is False
    return [] if valid else ['presentation-callback claims differ']


def ledger_errors(prior, current):
    items = current.get('items', [])
    valid = (len(items) == len(prior['items']) + 1 and items[:-1] == prior['items']
        and items[-1].get('id') == 'C57-presentation-callback'
        and dict(current, items=prior['items']) == prior)
    return [] if valid else ['reuse history differs']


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
    errors += contract_errors({path: (root / path).read_text() for path in [EXECUTOR, SIGNAL]})
    errors += unchanged_executor_errors(git('show', BASE + ':' + EXECUTOR), (root / EXECUTOR).read_text())
    errors += ledger_errors(json.loads(git('show', BASE + ':' + LEDGER)),
        json.loads((root / LEDGER).read_text()))
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('presentation_opportunity_check',
            'presentation_callback_check')
        if (root / path).read_text() != expected:
            errors.append('verification routing differs')
    if replay:
        with tempfile.TemporaryDirectory(prefix='voxelia-callback-predecessor-', dir='/tmp') as directory:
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
    print(json.dumps({'gate': 'core-presentation-callback', 'errors': errors}))
    sys.exit(bool(errors))
