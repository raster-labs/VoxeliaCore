#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Shared CPU and native Metal raster rendering; exact predecessor verification."""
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
BASE = '29605d94734e05f4bae25628f9bbef40810debd5'
RECORD = 'Governance/CONSOLIDATION_RASTER_RENDERING.json'
LEDGER = 'Governance/CONSOLIDATION_REUSE_LEDGER.json'
PRODUCTION = {'Sources/VoxeliaRendering/ScalarRasterRenderRequest.swift', 'Sources/VoxeliaMetal/MetalPlaneNearestCoordinates.swift', 'Sources/VoxeliaMetal/MetalRenderContext.swift', 'Sources/VoxeliaCPU/ReferenceScalarPlaneRenderer.swift', 'Shaders/VoxeliaVolume.metal', 'Sources/VoxeliaMetal/MetalShaderArtifact.swift', 'Sources/VoxeliaRendering/RenderPlaneMasking.swift', 'Sources/VoxeliaMetal/MetalScalarRowCoordinates.swift', 'Sources/VoxeliaRendering/RenderExecutionTransaction.swift', 'Sources/VoxeliaMetal/MetalScalarPlaneExecutor.swift', 'Sources/VoxeliaRendering/ScalarPlaneExecutionResult.swift', 'Sources/VoxeliaRendering/ScalarPlaneRenderRequest.swift', 'Sources/VoxeliaMetal/MetalPlaneMasking.swift', 'Sources/VoxeliaMetal/MetalScalarPlanePresentation.swift', 'Sources/VoxeliaMetal/MetalRenderSession.swift'}
BOUND = {'Sources/VoxeliaRendering/ScalarRasterRenderRequest.swift', 'Tests/VoxeliaCoreFoundationTests/MetalScalarRasterPresentationTests.swift', 'Sources/VoxeliaMetal/MetalPlaneNearestCoordinates.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.manifest.json', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.manifest.json', 'Shaders/VoxeliaVolume.metal', 'Sources/VoxeliaMetal/MetalShaderArtifact.swift', 'Sources/VoxeliaMetal/MetalScalarRowCoordinates.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.metallib', 'Sources/VoxeliaRendering/ScalarPlaneExecutionResult.swift', 'Sources/VoxeliaRendering/ScalarPlaneRenderRequest.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.metallib', 'Sources/VoxeliaMetal/MetalRenderSession.swift', 'Tests/VoxeliaCoreFoundationTests/MetalScalarRasterTests.swift', 'Sources/VoxeliaMetal/MetalRenderContext.swift', 'Sources/VoxeliaCPU/ReferenceScalarPlaneRenderer.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.manifest.json', 'Tools/Tests/test_raster_presentation_probe.py', 'Tools/plane_presentation_probe.py', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.manifest.json', 'Sources/VoxeliaRendering/RenderPlaneMasking.swift', 'Tests/Probes/MetalPlanePresentation/Sources/MetalPlanePresentationProbe/Probe.swift', 'Sources/VoxeliaRendering/RenderExecutionTransaction.swift', 'Tests/Probes/MetalPlanePresentation/Sources/MetalPlanePresentationProbe/RasterPresentationProbe.swift', 'Sources/VoxeliaMetal/MetalScalarPlaneExecutor.swift', 'Sources/VoxeliaMetal/MetalPlaneMasking.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.metallib', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.metallib', 'Sources/VoxeliaMetal/MetalScalarPlanePresentation.swift', 'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.manifest.json', 'Scripts/test.sh'}
ALLOWED = BOUND | {RECORD, LEDGER, "AGENTS.md", "Scripts/lint.sh", "Scripts/conformance.sh", "Tools/consolidation_raster_rendering_check.py", "Tools/Tests/test_consolidation_raster_rendering_check.py"}


def inventory_errors(paths):
    return [] if set(paths) <= ALLOWED else ['change outside raster-rendering inventory']


def record_errors(record):
    valid = record.get('baseCommit') == BASE and set(record.get('sourceSHA256', {})) == BOUND
    valid = valid and all(record.get(k) is True for k in ['sharedRasterRequest', 'sharedCPUDisplayLoop', 'singleMetalComputeKernel', 'rowPacketsAdmitted', 'rowMaskOriginsRelative', 'sharedSourceResidency', 'nativeRowPresentation', 'shaderArtifactsRebuilt'])
    valid = valid and all(record.get(k) is False for k in ['sourceCopiedFromLegacy', 'sourceSamplesChanged', 'rendererAdded', 'inputProfileExpanded', 'productAdopted', 'medicalApplicabilityEstablished', 'acceptanceClaim', 'releaseClaim', 'performanceQualification'])
    return [] if valid else ['raster-rendering ownership or qualification claim differs']


def compact(source):
    without_comments = re.sub(r'/\*.*?\*/|//[^\n]*', '', source, flags=re.S)
    return re.sub(r'\s+', '', without_comments)


def source_errors(sources):
    errors = []
    for name, value in sources.items():
        code = re.sub(r'/\*.*?\*/|//[^\n]*', '', value, flags=re.S)
        if not value.startswith('// SPDX-License-Identifier: MIT'):
            errors.append('source license missing: ' + name)
        if name.endswith('.swift') and '#if !arch(arm64)' not in value:
            errors.append('platform guard missing: ' + name)
        imports = set(re.findall(r'^import (\w+)', code, flags=re.M))
        if imports & {'VoxeliaMedical', 'DICOMAdapter', 'OneRender', 'OneRenderV2', 'OneCPR', 'DICOMKit'}:
            errors.append('domain or legacy dependency: ' + name)
        if name.startswith('Sources/VoxeliaRendering/') and not imports <= {'VoxeliaCore','VoxeliaImaging','VoxeliaExecution'}:
            errors.append('backend or domain leaked into Rendering: ' + name)
        if name.startswith('Sources/VoxeliaMetal/') and ('VoxeliaCPU' in imports or 'ReferenceScalarRasterRenderer' in code):
            errors.append('native rendering uses CPU staging: ' + name)
        if re.search(r'\btry!(?=\s|[A-Za-z_(])', code): errors.append('forced try: ' + name)
        if 'MTLCreateSystemDefaultDevice(' in code: errors.append('additional device owner: ' + name)
    return errors


def shared_cpu_errors(before, after):
    expected = before.replace('public enum ReferenceScalarPlaneRenderer', 'public enum ReferenceScalarRasterRenderer').replace(
        '_ request: ScalarPlaneRenderRequest', '_ request: ScalarRasterRenderRequest').replace(
        'ScalarGridSampling.execute(', 'ScalarSampling.execute(').replace(
        'grid: request.sampling.grid', 'geometry: request.sampling.geometry')
    return [] if after.startswith(expected) and 'try ReferenceScalarRasterRenderer.render(request.rasterRequest, budget: budget)' in after[len(expected):] else [
        'CPU rendering loop changed beyond shared request and mask geometry dispatch']


def artifact_errors(root):
    source = (root/'Shaders/VoxeliaVolume.metal').read_bytes()
    digest = hashlib.sha256(source).hexdigest()
    errors = []
    if digest not in (root/'Sources/VoxeliaMetal/MetalShaderArtifact.swift').read_text():
        errors.append('shader authority digest differs')
    for platform in ['macos','ios','ios-simulator','tvos','visionos']:
        base = root/'Sources/VoxeliaMetal/Resources/Metal'/('VoxeliaVolume-'+platform)
        record = json.loads(base.with_suffix('.manifest.json').read_text())
        if record['sourceSha256'] != digest or record['metallibSha256'] != hashlib.sha256(base.with_suffix('.metallib').read_bytes()).hexdigest():
            errors.append('shader artifact binding differs: '+platform)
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
    errors += source_errors({p: (root / p).read_text() for p in PRODUCTION})
    cpu = 'Sources/VoxeliaCPU/ReferenceScalarPlaneRenderer.swift'
    errors += shared_cpu_errors(git('show', BASE + ':' + cpu), (root/cpu).read_text())
    errors += artifact_errors(root)
    shader = 'Shaders/VoxeliaVolume.metal'
    if re.findall(r'kernel void (\w+)', git('show', BASE + ':' + shader)) != re.findall(r'kernel void (\w+)', (root/shader).read_text()):
        errors.append('production kernel inventory changed')
    expected_test = git('show', BASE + ':Scripts/test.sh').replace(
        '    "MetalScalarPlanePresentationTests.physicalPlanePresentation"',
        '    "MetalScalarPlanePresentationTests.physicalPlanePresentation"\n    "MetalScalarRasterPresentationTests.physicalRasterPresentation"')
    if (root/'Scripts/test.sh').read_text() != expected_test:
        errors.append('native isolation inventory differs')
    previous = json.loads(git('show', BASE + ':' + LEDGER))
    ledger = json.loads((root / LEDGER).read_text())
    items = ledger.get('items', [])
    if len(items) != len(previous['items']) + 1 or items[:-1] != previous['items'] or (
        dict(ledger, items=previous['items']) != previous) or items[-1].get('id') != 'C17-raster-rendering':
        errors.append('conceptual reuse history differs')
    if not (root / 'AGENTS.md').read_text().startswith(git('show', BASE + ':AGENTS.md')):
        errors.append('historical authority rewritten')
    for path in ['Scripts/lint.sh', 'Scripts/conformance.sh']:
        expected = git('show', BASE + ':' + path).replace('consolidation_row_sampling_check', 'consolidation_raster_rendering_check')
        if (root / path).read_text() != expected: errors.append('verification routing differs: ' + path)
    if replay:
        result = command(root, sys.executable, '-m', 'unittest', 'discover', '-s', 'Tools/Tests',
            '-p', 'test_consolidation_raster_rendering_check.py')
        print(result.stdout, result.stderr, flush=True)
        if result.returncode: errors.append('raster-rendering checker mutation tests failed')
        probe_tests = command(root, sys.executable, '-m', 'unittest', 'discover', '-s', 'Tools/Tests',
            '-p', '*presentation_probe.py')
        print(probe_tests.stdout, probe_tests.stderr, flush=True)
        if probe_tests.returncode: errors.append('native probe validation tests failed')
        with tempfile.TemporaryDirectory(prefix='voxelia-raster-rendering-predecessor-', dir='/tmp') as directory:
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
    print(json.dumps({'gate': 'core-raster-rendering', 'status': 'fail' if errors else 'pass', 'errors': errors}))
    sys.exit(bool(errors))
