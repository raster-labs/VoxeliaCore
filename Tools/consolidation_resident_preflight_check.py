#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Existing-residency preflight; shared validation and exact predecessor replay."""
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
BASE = '9e4c2cf37ecb4dd88e1323a1eedf0d4ac0f4acf2'
RECORD = 'Governance/CONSOLIDATION_RESIDENT_PRESENTATION_PREFLIGHT.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
SESSION = 'Sources/VoxeliaMetal/MetalRenderSession.swift'
RESIDENCY = 'Sources/VoxeliaMetal/MetalVolumeResidency.swift'
VALUE = 'Sources/VoxeliaMetal/MetalResidentPresentationPreflight.swift'
CLIENT = 'Tools/Fixtures/ResidentPresentationClient.swift'
PRODUCTION = {SESSION, RESIDENCY, VALUE}
BOUND = PRODUCTION | {'Tests/VoxeliaCoreFoundationTests/ResidentPresentationPreflightTests.swift', CLIENT}
ALLOWED = BOUND | {RECORD, LEDGER, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh',
    'Tools/consolidation_resident_preflight_check.py', 'Tools/Tests/test_consolidation_resident_preflight_check.py'}


def compact(source):
    return re.sub(r'\s+', '', re.sub(r'/\*.*?\*/|//[^\n]*', '', source, flags=re.S))


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside resident-preflight inventory']


def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == BOUND
    valid = valid and all(record.get(k) is True for k in ['existingResidentPreflight', 'sharedResourceValidation',
        'noAllocationReservationOrUse', 'transientOnlyPointInTime', 'shaderArtifactsUnchanged'])
    valid = valid and all(record.get(k) is False for k in ['sourceCopiedFromLegacy', 'sourceSamplesChanged',
        'rendererAdded', 'productAdopted', 'acceptanceClaim', 'releaseClaim', 'performanceQualification'])
    return [] if valid else ['resident-preflight ownership or qualification claim differs']


def session_errors(current, previous):
    start = current.index('  /// Validates the current resident binding')
    end = current.index('  public func clearResidentVolume()', start)
    body = compact(current[start:end])
    restored = current[:start] + current[end:]
    hook = '  #if DEBUG\n    package var residentPreflightValidated: (@MainActor @Sendable () async -> Void)?\n  #endif\n'
    errors = [] if restored.replace(hook, '', 1) == previous else ['existing session implementation changed']
    required = ['trybeginOperation()', 'defer{finishOperation()}', 'letresident=currentResidentVolume',
        'letrequest=trypresentationRequest(scene:scene,mode:mode)',
        'executor.modeledResidentPresentationRequestedBytes(request:request,',
        'ledger.preflight(requestedBytes:[requestedBytes])', 'residentVolumeBudgetExceeded',
        'return.init(requestIdentity:request.contentIdentity,transientFrame:footprint)']
    if any(token not in body for token in required): errors.append('preflight shared admission differs')
    for token in ['residency.validateResidentPresentationResources(', 'currentResidentVolume==resident',
                  'presentationRequest(scene:scene,mode:mode).contentIdentity==request.contentIdentity',
                  'tryTask.checkCancellation()', 'tryrequireOpen()']:
        if body.count(token) != 2: errors.append('preflight completion revalidation differs: ' + token)
    if any(token in body for token in ['.submit(', '.reserve(', '.acquire(', '.publish(', '.resize(', '.reset(', 'makeBuffer(']):
        errors.append('preflight changes execution or resource state')
    return errors


def residency_errors(current, previous):
    old_start = previous.index('    guard !isClosed else', previous.index('  private func acquireResource('))
    old_end = previous.index('    let (nextUse, overflow)', old_start)
    guards = previous[old_start:old_end]
    helper_start = current.index('  private func validatedResource(')
    helper_end = current.index('  func borrow(_ useToken: MetalResidentVolumeUseToken)', helper_start)
    helper_body = current[current.index('    guard !isClosed else', helper_start):helper_end]
    expected_body = guards.replace('guard var current = entries[handle.slot]', 'guard let current = entries[handle.slot]')
    expected_body += '    return current\n  }\n\n'
    errors = [] if helper_body == expected_body else ['shared resource guards changed']
    start = current.index('  /// Point-in-time validation only:')
    retained = current[:start] + current[helper_end:]
    delegate = ('    var current = try validatedResource(handle, expectedInputIdentity: expectedInputIdentity,\n'
        '      expectedDeviceRegistryID: expectedDeviceRegistryID, expectedLedgerIdentity: expectedLedgerIdentity)\n')
    if retained.replace(delegate, guards, 1) != previous: errors.append('existing residency implementation changed')
    body = compact(current[start:helper_start])
    required = ['tryTask.checkCancellation()', 'validatedResource(volume.resourceIdentity,',
        'expectedInputIdentity:request.scene.volume.contentIdentity',
        'resident.gradientFieldFilter==volume.gradientFieldFilter',
        'filter==.none||volume.gradientFieldFilter==filter', 'ifletmasking=request.scene.masking',
        'guardletmaskelse', 'validatedResource(mask.resourceIdentity,expectedInputIdentity:masking.data.contentIdentity',
        'elseifmask!=nil', 'residentVolumeContentMismatch']
    if any(token not in body for token in required): errors.append('resident binding validation differs')
    if any(token in body for token in ['acquire(', 'activeUses', 'useSequence', 'lifetimeReuseCount', 'makeBuffer(']):
        errors.append('resource validation acquires ownership')
    return errors


def source_errors(sources):
    errors = []
    for path, source in sources.items():
        if not source.startswith('// SPDX-License-Identifier: MIT') or '#if !arch(arm64)' not in source:
            errors.append('source license or platform guard missing: ' + path)
        code = compact(source)
        for token in ['importVoxeliaMedical', 'importDICOMAdapter', 'importOneRender', 'fatalError(', 'try!']:
            if token in code: errors.append('domain or safety boundary differs: ' + path)
    return errors


def client_errors(source):
    code = compact(source)
    return [] if ('session.preflightResidentPresentation(scene:scene,mode:.settled,residentMaskData:mask)' in code
        and '@testable' not in code and 'package' not in code
        and set(re.findall(r'^import (\w+)', source, flags=re.M)) == {'VoxeliaMetal', 'VoxeliaRendering'}) else ['public client differs']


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
    errors += source_errors({p: (root / p).read_text() for p in PRODUCTION})
    errors += session_errors((root / SESSION).read_text(), git('show', BASE + ':' + SESSION))
    errors += residency_errors((root / RESIDENCY).read_text(), git('show', BASE + ':' + RESIDENCY))
    errors += client_errors((root / CLIENT).read_text())
    previous = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    items = ledger.get('items', [])
    if len(items) != len(previous['items']) + 1 or items[:-1] != previous['items'] or (
        dict(ledger, items=previous['items']) != previous) or items[-1].get('id') != 'C38-resident-presentation-preflight':
        errors.append('conceptual reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_public_world_selection_check', 'consolidation_resident_preflight_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs: ' + path)
    if replay:
        with tempfile.TemporaryDirectory(prefix='voxelia-resident-preflight-predecessor-', dir='/tmp') as directory:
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
    print(json.dumps({'gate': 'core-resident-preflight', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
