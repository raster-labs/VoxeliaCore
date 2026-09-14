#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Generic post-projection visibility complement; source and exact predecessor verification."""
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
BASE = '7c645e4f230bc606feb83893074db79e17b9154a'
RECORD = 'Governance/CONSOLIDATION_VISIBILITY_COMPLEMENT.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
PRODUCTION = {'Sources/VoxeliaRendering/RenderVolumeMasking.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.metallib', 'Sources/VoxeliaMetal/MetalShaderArtifact.swift', 'Sources/VoxeliaRendering/RenderPlaneMasking.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.metallib', 'Shaders/VoxeliaVolume.metal', 'Sources/VoxeliaMetal/MetalVolumeMasking.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.manifest.json'}
BOUND = {'Sources/VoxeliaRendering/RenderVolumeMasking.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.metallib', 'Sources/VoxeliaMetal/MetalShaderArtifact.swift', 'Sources/VoxeliaRendering/RenderPlaneMasking.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.metallib', 'Tests/VoxeliaCoreFoundationTests/MaskVisibilityComplementTests.swift', 'Shaders/VoxeliaVolume.metal', 'Sources/VoxeliaMetal/MetalVolumeMasking.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.manifest.json'}
ALLOWED = BOUND | {RECORD, LEDGER, "AGENTS.md", "Scripts/lint.sh", "Scripts/conformance.sh", "Tools/consolidation_visibility_complement_check.py", "Tools/Tests/test_consolidation_visibility_complement_check.py"}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside visibility-complement inventory']


def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == BOUND
    valid = valid and all(record.get(k) is True for k in ['complementsProjectedVisibility', 'preservesDefaultIdentity', 'preservesPackedData', 'preservesParameterFootprint', 'independentAppearance'])
    valid = valid and all(record.get(k) is False for k in ['sourceCopiedFromLegacy', 'sourceSamplesChanged',
        'rendererAdded', 'inputProfileExpanded', 'productAdopted', 'acceptanceClaim', 'releaseClaim'])
    return [] if valid else ['mask ownership or qualification claim differs']


def compact(source):
    return re.sub(r'\s+', '', re.sub(r'(?m)//[^\n]*', '', source))


def source_errors(sources):
    source = {name: compact(value) for name, value in sources.items()}
    required = {'RenderVolumeMasking.swift': ['!invertsVisibility||visibilityMaskIndex!=nil', 'invertsVisibility?"voxelia.rendering.volume-masking.inverted.v1":"voxelia.rendering.volume-masking.v1"', 'guardletincluded=trysamplers[index].contains(atWorldPoint:point)else{returnmasking.visibleOutsideMask}', 'returnmasking.invertsVisibility?!included:included', 'masking.appearances.reversed()'], 'RenderPlaneMasking.swift': ['letinverted=masking.selection.invertsVisibility', 'letoutside=inverted?!masking.selection.visibleOutsideMask:masking.selection.visibleOutsideMask', 'letincluded=trymembership(index:index,column:column,row:row,outside:outside)', 'returninverted?!included:included', 'membership(index:appearance.maskIndex,column:column,row:row,outside:false)', 'letincluded=trysamplers[index].contains(atWorldPoint:point)??outside'], 'MetalVolumeMasking.swift': ['Float(size.z),masking.invertsVisibility?1:0)', 'MetalVolumeMaskSource(data:masking.data).validateValues()'], 'VoxeliaVolume.metal': ['?(voxeliaMaskBit(maskBytes,uint(maskRows[0].x),maskStride,maskVoxel)!=(maskRows[5].w>0.5f)):maskRows[0].y>0.5f', 'constbooloutside=(maskRows[0].y>0.5f)!=inverted', 'constboolincluded=voxeliaPlaneMaskMembership(maskBytes,maskRows,grid,control,pixel,uint(maskRows[0].x),outside);visible=included!=inverted', 'uint(maskRows[offset].x),false)', 'constboolincluded=location.inside?voxeliaMaskBit(bytes,mask,location.stride,location.voxel):outside']}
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
        dict(ledger, items=previous['items']) != previous) or items[-1].get('id') != 'C32-projected-visibility-complement':
        errors.append('conceptual reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_plane_masking_check', 'consolidation_visibility_complement_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs: ' + path)
    if replay:
        result = command(root, sys.executable, '-m', 'unittest', 'discover', '-s', 'Tools/Tests',
            '-p', 'test_consolidation_visibility_complement_check.py')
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
    print(json.dumps({'gate': 'core-visibility-complement', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
