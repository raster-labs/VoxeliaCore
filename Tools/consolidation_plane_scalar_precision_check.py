#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Relative plane scalar arithmetic with finite-range fallback and exact predecessor verification."""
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
BASE = '0c68749cb87a2d38447b9ab4fc39bbd1de024b91'
RECORD = 'Governance/CONSOLIDATION_PLANE_SCALAR_PRECISION.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
PRODUCTION = {'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.metallib', 'Shaders/VoxeliaVolume.metal', 'Sources/VoxeliaMetal/MetalShaderArtifact.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.manifest.json'}
BOUND = {'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.metallib', 'Tests/VoxeliaCoreFoundationTests/MetalPlaneScalarPrecisionTests.swift', 'Shaders/VoxeliaVolume.metal', 'Sources/VoxeliaMetal/MetalShaderArtifact.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.manifest.json'}
ALLOWED = BOUND | {RECORD, LEDGER, "AGENTS.md", "Scripts/lint.sh", "Scripts/conformance.sh", "Tools/consolidation_plane_scalar_precision_check.py", "Tools/Tests/test_consolidation_plane_scalar_precision_check.py"}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside plane-scalar-precision inventory']


def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == BOUND
    valid = valid and all(record.get(k) is True for k in ['relativePlaneInterpolation', 'stablePlaneMean', 'finiteDifferenceFallback', 'retainsVolumeSampling', 'preservesSourceSamples', 'preservesCoverage', 'preservesResourceLayout', 'scaledLargeWindowRatio'])
    valid = valid and all(record.get(k) is False for k in ['sourceCopiedFromLegacy', 'sourceSamplesChanged',
        'rendererAdded', 'inputProfileExpanded', 'productAdopted', 'acceptanceClaim', 'releaseClaim'])
    return [] if valid else ['plane-scalar-precision ownership or qualification claim differs']


def compact(source):
    without_comments = re.sub(r'/\*.*?\*/|//[^\n]*', '', source, flags=re.S)
    return re.sub(r'\s+', '', without_comments)


def source_errors(sources):
    source = {name: compact(value) for name, value in sources.items()}
    required = {
        'VoxeliaVolume.metal': ['boolrelativeValues=false', 'if(width>0x1p126f)',
            'constfloatscale=0x1p-64f', '(input*scale-centre*scale)/(width*scale)',
            'planeWindowRatio(input,centre-offset,span)', '4.0f*planeWindowRatio(input,centre,width)',
            'if(relativeValues)relativeSum+=weight*(sample-firstIncludedValue)',
            'relativeValues&&!constantIncludedValue&&isfinite(relativeSum)',
            'encounteredExcludedCorner?relativeSum/includedWeight:relativeSum',
            'if(isfinite(centered))',
            'returntrilinearCell(samples,dimensions,base,fraction,true)',
            'constfloatdifference=value-reduced',
            'constfloatcentered=reduced+difference*(sample.coverage/weight)',
            'isfinite(difference)&&isfinite(centered)?centered',
            'reduced*(coverageSum/weight)+value*(sample.coverage/weight)']}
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
        dict(ledger, items=previous['items']) != previous) or items[-1].get('id') != 'C14-plane-scalar-precision':
        errors.append('conceptual reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_output_mapping_check', 'consolidation_plane_scalar_precision_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs: ' + path)
    shader = root / 'Shaders/VoxeliaVolume.metal'
    shader_hash = hashlib.sha256(shader.read_bytes()).hexdigest()
    if shader_hash not in (root / 'Sources/VoxeliaMetal/MetalShaderArtifact.swift').read_text():
        errors.append('shader authority differs')
    for platform in ['macos', 'ios', 'ios-simulator', 'tvos', 'visionos']:
        prefix = root / 'Sources/VoxeliaMetal/Resources/Metal' / ('VoxeliaVolume-' + platform)
        manifest = json.loads(prefix.with_suffix('.manifest.json').read_text())
        if manifest.get('sourceSha256') != shader_hash or manifest.get('metallibSha256') != hashlib.sha256(prefix.with_suffix('.metallib').read_bytes()).hexdigest():
            errors.append('shader artifact binding differs: ' + platform)
    # Restrict numerical changes to the shared cell helper's opt-in plane
    # branch and plane mean. Volume call sites and all other shader code remain exact.
    before = git('show', BASE + ':Shaders/VoxeliaVolume.metal')
    after = shader.read_text()
    start = before.index('static VoxeliaTrilinearSample trilinearCell(')
    end = before.index('static VoxeliaTrilinearSample trilinear(', start)
    new_start = after.index('static VoxeliaTrilinearSample trilinearCell(')
    new_end = after.index('static VoxeliaTrilinearSample trilinear(', new_start)
    expected = before[:start] + after[new_start:new_end] + before[end:]
    plane = expected.index('static VoxeliaTrilinearSample planePreciseSample(')
    expected = expected[:plane] + expected[plane:].replace(
        'return trilinearCell(samples, dimensions, base, fraction);',
        'return trilinearCell(samples, dimensions, base, fraction, true);', 1)
    original_mean = '        else reduced = reduced * (coverageSum / weight) + value * (sample.coverage / weight);'
    mean_start = after.index('        else {\n            // Relative interpolation')
    mean_end = after.index('        coverageSum = weight;', mean_start)
    expected = expected.replace(original_mean + '\n', after[mean_start:mean_end], 1)
    ratio_start = after.index('// A large normal denominator')
    ratio_end = after.index('static float planeDisplayStage(', ratio_start)
    expected = expected.replace('static float planeDisplayStage(',
        after[ratio_start:ratio_end] + 'static float planeDisplayStage(', 1)
    expected = expected.replace('(input - (centre - offset)) / span + 0.5f',
        'planeWindowRatio(input, centre - offset, span) + 0.5f', 1)
    expected = expected.replace('4.0f * (input - centre) / width',
        '4.0f * planeWindowRatio(input, centre, width)', 1)
    if after != expected: errors.append('shader changed outside plane scalar arithmetic')
    original_return = before[before.index('    if (!encounteredExcludedCorner) {'):end]
    if original_return not in after[new_start:new_end]:
        errors.append('original volume cell result changed')
    if replay:
        result = command(root, sys.executable, '-m', 'unittest', 'discover', '-s', 'Tools/Tests',
            '-p', 'test_consolidation_plane_scalar_precision_check.py')
        print(result.stdout, result.stderr, flush=True)
        if result.returncode: errors.append('plane-scalar-precision checker mutation tests failed')
        with tempfile.TemporaryDirectory(prefix='voxelia-plane-scalar-precision-predecessor-', dir='/tmp') as directory:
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
    print(json.dumps({'gate': 'core-plane-scalar-precision', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
