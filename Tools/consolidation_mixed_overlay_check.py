#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Mixed overlay successor: exact source binding and immutable predecessor replay."""
import hashlib
import json
from pathlib import Path
import sys
import tempfile
from consolidation_coordinates_check import command
from consolidation_resident_preflight_check import compact, source_errors

ROOT = Path(__file__).resolve().parents[1]
BASE = 'bc1a546ba261b94313748e3416c2d443524aa4b2'
RECORD = 'Governance/CONSOLIDATION_MIXED_OVERLAY.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
ORDER = 'Sources/VoxeliaRendering/RenderPlaneOverlayOrder.swift'
RASTER = 'Sources/VoxeliaRendering/ScalarRasterRenderRequest.swift'
PLANE = 'Sources/VoxeliaRendering/ScalarPlaneRenderRequest.swift'
MASK = 'Sources/VoxeliaRendering/RenderPlaneMasking.swift'
CPU = 'Sources/VoxeliaCPU/ReferenceScalarPlaneRenderer.swift'
METAL = 'Sources/VoxeliaMetal/MetalScalarPlaneExecutor.swift'
SHADER = 'Shaders/VoxeliaVolume.metal'
AUTHORITY = 'Sources/VoxeliaMetal/MetalShaderArtifact.swift'
PLATFORMS = ['macos', 'ios', 'ios-simulator', 'tvos', 'visionos']
BOUND = {ORDER, RASTER, PLANE, MASK, CPU, METAL, SHADER, AUTHORITY,
    'Tests/VoxeliaCoreFoundationTests/PlaneOverlayOrderTests.swift',
    'Tests/VoxeliaCoreFoundationTests/MixedPlaneOverlayReferenceTests.swift'} | {
    f'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-{p}.{suffix}'
    for p in PLATFORMS for suffix in ['metallib', 'manifest.json']}
ALLOWED = BOUND | {RECORD, LEDGER, 'AGENTS.md', 'Scripts/lint.sh', 'Scripts/conformance.sh',
    'Tools/consolidation_mixed_overlay_check.py', 'Tools/Tests/test_consolidation_mixed_overlay_check.py'}
REQUIRED = {
    ORDER: ['maskAppearanceCount.addingReportingOverflow(scalarLayerCount)', '!count.overflow',
        'count.partialValue <= maximumLayers', 'entries.count == count.partialValue',
        'index >= 0, index < limit, seen.insert(entry).inserted', 'try Task.checkCancellation()',
        'encoder.append(kind); encoder.append(UInt64(index))'],
    RASTER: ['overlayOrder.maskAppearanceCount == (masking?.selection.appearances.count ?? 0)',
        'overlayOrder.scalarLayerCount == (scalarOverlays?.layers.count ?? 0)',
        'encoder.append(overlayOrder.contentIdentity)'],
    PLANE: ['overlayOrder: overlayOrder', 'self.overlayOrder = rasterRequest.overlayOrder'],
    MASK: ['masking.selection.appearances.indices.contains(index)',
        'membership(index: appearance.maskIndex, column: column, row: row, outside: false)'],
    CPU: ['if alpha > 0, let order = request.overlayOrder',
        'masking?.appearance(at: index, column: column, row: row)',
        'overlays[index].sample(atWorldPoint: point)', 'request.overlayOrder == nil'],
    METAL: ['controls[2].w |= 0x1000', 'Self.count(order.entries.count)',
        'case .maskAppearance(let index): controls.append(SIMD4(0, try Self.count(index)',
        'case .scalarLayer(let index): controls.append(SIMD4(1, try Self.count(index)',
        'Self.product(controls.count, 16)', 'completeWork <= maximumSampleCount'],
    SHADER: ['else if (!ordered)', 'alpha > 0.0f && ((counts[2].w & 0x800u) != 0u || ordered)',
        'ordered ? counts[orderIndex + 1u + position].xy : uint2(1u, position)',
        'voxeliaPlaneMaskMembership(maskBytes, maskRows, grid, maskControl, maskPixel',
        '(assessment & (1u << (address % 8u))) == 0u', 'if (isExcludedSample(value)) continue'],
}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside mixed overlay inventory']


def contract_errors(sources):
    errors = source_errors({p: s.replace('try !masking.allows', 'try masking.allows')
        for p, s in sources.items() if p.endswith('.swift')})
    for path, tokens in REQUIRED.items():
        errors += ['missing mixed invariant: ' + path + ': ' + token for token in tokens
                   if compact(token) not in compact(sources[path])]
    return errors


def record_errors(record):
    hashes = record.get('sourceSHA256')
    valid = record.get('baseCommit') == BASE and isinstance(hashes, dict) and set(hashes) == BOUND
    valid = valid and record.get('explicitOrder') is True and record.get('legacyOrderPreserved') is True
    valid = valid and record.get('cpuMetalIntegrated') is True and record.get('productAdopted') is False
    valid = valid and record.get('qualificationClaim') is False
    return [] if valid else ['mixed overlay claims differ']


def evaluate(root, replay=False):
    def git(*args):
        result = command(root, 'git', *args)
        if result.returncode:
            raise ValueError('Git input unavailable')
        return result.stdout
    git('merge-base', '--is-ancestor', BASE, 'HEAD')
    errors = inventory_errors(git('diff', '--name-only', BASE, '--').splitlines()
        + git('ls-files', '--others', '--exclude-standard').splitlines())
    if any(not (root / p).is_file() or (root / p).is_symlink() for p in ALLOWED):
        return errors + ['required regular file missing']
    record = json.loads((root / RECORD).read_text())
    errors += record_errors(record)
    for path in BOUND:
        if hashlib.sha256((root / path).read_bytes()).hexdigest() != record.get('sourceSHA256', {}).get(path):
            errors.append('reviewed source digest differs: ' + path)
    errors += contract_errors({p: (root / p).read_text() for p in REQUIRED})
    shader = hashlib.sha256((root / SHADER).read_bytes()).hexdigest()
    if shader not in (root / AUTHORITY).read_text():
        errors.append('shader runtime binding differs')
    for platform in PLATFORMS:
        stem = root / f'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-{platform}'
        manifest = json.loads(Path(str(stem) + '.manifest.json').read_text())
        if (manifest['sourceSha256'] != shader or manifest['metallibSha256'] !=
                hashlib.sha256(Path(str(stem) + '.metallib').read_bytes()).hexdigest()):
            errors.append('shader artifact binding differs: ' + platform)
    prior = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    if (ledger['items'][:-1] != prior['items'] or ledger['items'][-1].get('id') != 'C49-mixed-overlay'
            or dict(ledger, items=prior['items']) != prior):
        errors.append('reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_scalar_overlay_check',
            'consolidation_mixed_overlay_check')
        if (root / path).read_text() != expected:
            errors.append('verification routing differs')
    if replay:
        with tempfile.TemporaryDirectory(prefix='voxelia-mixed-predecessor-', dir='/tmp') as directory:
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
    print(json.dumps({'gate': 'core-mixed-overlay', 'errors': errors}))
    sys.exit(bool(errors))
