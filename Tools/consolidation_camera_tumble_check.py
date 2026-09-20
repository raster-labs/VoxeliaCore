#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Additive simultaneous camera rotation; preserve and replay the exact owner baseline."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from consolidation_coordinates_check import command
from consolidation_resident_preflight_check import compact, source_errors

ROOT = Path(__file__).resolve().parents[1]
BASE = 'd180b72d588fa8344c9631a781da14e492d2041a'
SOURCE = 'Sources/VoxeliaRendering/ParallelCameraTumble.swift'
TEST = 'Tests/VoxeliaCoreFoundationTests/ParallelCameraTumbleTests.swift'
RECORD = 'Governance/CONSOLIDATION_CAMERA_TUMBLE.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
BOUND = {SOURCE, TEST, 'Scripts/d87-reproducer-swift.sh',
         'Tools/Tests/test_camera_tumble_toolchain_driver.py'}
ALLOWED = BOUND | {RECORD, LEDGER, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh',
    'Tools/consolidation_camera_tumble_check.py', 'Tools/Tests/test_consolidation_camera_tumble_check.py'}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside additive camera rotation inventory']


def rotation_errors(source):
    code = compact(source)
    required = ['public func tumbled(', 'hypot(azimuthRadians, elevationRadians)',
        'azimuthRadians.isFinite', 'elevationRadians.isFinite', 'angle.isFinite',
        'if angle == 0 { return self }', 'azimuthRadians / angle', 'elevationRadians / angle',
        'viewDirection.vector.rotated(around: axis, angleRadians: angle)',
        'columnDirection.vector.rotated(around: axis, angleRadians: angle)',
        'forward.vector.cross(across).normalized()', 'down.vector.cross(forward.vector).normalized()',
        'nearPlaneCenter(in: viewport)', 'viewDirection.vector.scaled(by: depth / 2)',
        'forward.vector.scaled(by: -depth / 2)', 'Double(viewport.columns - 1) / 2',
        'Double(viewport.rows - 1) / 2',
        'columnSpacing: columnSpacing, rowSpacing: rowSpacing, depth: depth',
        'throw RenderingContractError.cameraArithmeticOverflow']
    return ['camera rotation contract missing: ' + token for token in required
            if compact(token) not in code] + source_errors({SOURCE: source})


def evaluate(root, replay=False):
    def git(*args):
        result = command(root, 'git', *args)
        if result.returncode:
            raise ValueError('Git reference unavailable')
        return result.stdout
    git('merge-base', '--is-ancestor', BASE, 'HEAD')
    errors = inventory_errors(git('diff', '--name-only', BASE, '--').splitlines()
                              + git('ls-files', '--others', '--exclude-standard').splitlines())
    if any(not (root / path).is_file() or (root / path).is_symlink() for path in ALLOWED):
        errors.append('required regular file missing')
    record = json.loads((root / RECORD).read_text())
    if record.get('baseCommit') != BASE or set(record.get('sourceSHA256', {})) != BOUND:
        errors.append('baseline binding differs')
    expected = dict(additiveAPI=True, orderedOrbitUnchanged=True, productPolicyIncluded=False,
                    shaderArtifactsUnchanged=True, qualificationClaim=False)
    if any(type(record.get(key)) is not type(value) or record.get(key) != value
           for key, value in expected.items()):
        errors.append('contract claims differ')
    for path in BOUND:
        if hashlib.sha256((root / path).read_bytes()).hexdigest() != record['sourceSHA256'].get(path):
            errors.append('reviewed source digest differs: ' + path)
    errors += rotation_errors((root / SOURCE).read_text())
    driver_path = 'Scripts/d87-reproducer-swift.sh'
    previous_driver = git('show', BASE + ':' + driver_path)
    driver = (root / driver_path).read_text()
    insertion = previous_driver.index('reproducer_frameworks=')
    if not (driver.startswith(previous_driver[:insertion]) and driver.endswith(previous_driver[insertion:])):
        errors.append('historical compiler selection or framework layout changed')
    prior = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    if (ledger['items'][:-1] != prior['items']
            or ledger['items'][-1].get('id') != 'C44-simultaneous-camera-rotation'
            or dict(ledger, items=prior['items']) != prior):
        errors.append('reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected_script = git('show', BASE + ':' + path).replace(
            'consolidation_scalar_preparation_check', 'consolidation_camera_tumble_check')
        if path == 'Scripts/conformance.sh':
            expected_script = expected_script.replace(
                'for test_pattern in test_consolidation_camera_tumble_check.py; do',
                'for test_pattern in test_consolidation_camera_tumble_check.py test_camera_tumble_toolchain_driver.py; do')
        if (root / path).read_text() != expected_script:
            errors.append('verification routing differs')
    if replay:
        with tempfile.TemporaryDirectory(prefix='voxelia-tumble-predecessor-', dir='/tmp') as directory:
            clone = Path(directory) / 'source'
            if command(root, 'git', 'clone', '--quiet', '--shared', '--no-checkout', str(root), str(clone)).returncode:
                return errors + ['reference clone failed']
            if command(clone, 'git', 'checkout', '--quiet', '--detach', BASE).returncode:
                return errors + ['reference checkout failed']
            for script in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
                result = command(clone, 'bash', script)
                print(json.dumps({'reference': BASE, 'gate': script, 'exitCode': result.returncode}), flush=True)
                if result.returncode:
                    errors.append('reference check failed: ' + script)
    return errors


if __name__ == '__main__':
    if sys.argv[1:] not in (['lint'], ['conformance']):
        sys.exit(2)
    try:
        errors = evaluate(ROOT, replay=sys.argv[1] == 'conformance')
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(json.dumps({'status': 'failed', 'reason': str(error)}))
        sys.exit(2)
    print(json.dumps({'gate': 'core-camera-tumble', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
