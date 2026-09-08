#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Current scalar-plane compute boundary; predecessor volume source stays sealed."""
from __future__ import annotations
import hashlib
import json
import re
import subprocess
from pathlib import Path

ENTRY = '349a8b2a9256327040404daf0ea15c97203c4658'
EXECUTOR = 'Sources/VoxeliaMetal/MetalScalarPlaneExecutor.swift'
RECORD = 'Governance/CONSOLIDATION_METAL_PLANE.json'
MARKER = '// Generic plane pass. Source samples already carry their explicit corner-value'


def source_errors(source: str) -> list[str]:
    errors = []
    imports = set(re.findall(r'(?m)^\s*(?:@unsafe @preconcurrency )?import (\w+)', source))
    if imports != {'Dispatch', 'Foundation', 'Metal', 'VoxeliaExecution', 'VoxeliaImaging',
                   'VoxeliaRendering', 'VoxeliaSpatial', 'VoxeliaStorage'}:
        errors.append('plane compute owner boundary differs')
    for token in ['extension MetalVolumeExecutor', 'executeScalarPlaneFloat32(',
                  'request.outputIntent == .offscreenReadback',
                  'request.outputProfile == .linearPremultipliedRGBA64',
                  'work <= maximumSampleCount', 'length <= device.maxBufferLength',
                  'ledger.reserve(reservationIdentity, requestedBytes: requested)',
                  'try await ledger.release(permit)', 'try? await ledger.release(permit)',
                  'actual <= permit.footprint.accountedBytes', 'Task.checkCancellation()',
                  'source = device.makeBuffer(', 'pipeline.apply(toStoredValue: stored)',
                  'volume.storedValueExclusion.excludes(stored)',
                  'MetalWideScalarConversion.requireExact(value, converted: converted)',
                  'commandQueue.makeCommandBuffer()', 'encoder.setComputePipelineState(scalarPlanePipeline)',
                  '.offscreenReadback(readback)', 'accountedSamples: plan.samples',
                  'converted.isFinite', 'scalar <= previous', 'Self.finite(Double(scalar) - Double(previous))', '#if !arch(arm64)',
                  '#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))']:
        if token not in source:
            errors.append('plane compute control missing: ' + token)
    executable = re.sub(r'(?m)//[^\n]*', '', source)
    for token in ['MTLCreateSystemDefaultDevice', 'makeCommandQueue(', 'RenderPresentationAuthority(',
                  'LatestWinsExecutionGate(', 'BoundedResourceLedger(', 'MetalRenderSession(',
                  'ReferenceScalarPlaneRenderer', 'ScalarGridSampling.execute', 'CGImage',
                  'Task.detached', 'presentationCompleted', '[Float](repeating:']:
        if token in executable:
            errors.append('independent execution or display path: ' + token)
    return errors


def shader_errors(before: str, current: str) -> list[str]:
    expected = before
    for axis in 'xyz':
        expected = expected.replace(f'dimensions.{axis} - 2)', f'dimensions.{axis} - min(dimensions.{axis}, 2u))', 1)
    if current.split(MARKER)[0].rstrip() != expected.rstrip() or current.count(MARKER) != 1:
        return ['existing volume shader changed beyond single-axis bracket support']
    plane = current.split(MARKER)[1]
    return ['plane shader control missing: ' + token for token in [
        'kernel void voxeliaScalarPlane(', 'trilinear(samples, dimensions, position)',
        'isExcludedSample(value)', 'sample.value * vectors[4].z + vectors[4].w',
        'value * (sample.coverage / weight)', 'coverageSum / float(counts[1].z)',
        'planeDisplayStage(mapped,', 'planeLinearRGB(color)',
        'color * alpha + vectors[5].xyz * backgroundWeight',
        'header.x == 4', 'uint(floor(bounded + 0.5f))', 'if (!isfinite(coordinate)) return NAN;'
    ] if token not in plane]


def executor_errors(before: str, current: str) -> list[str]:
    expected = before
    for name in ['device: any MTLDevice', 'commandQueue: any MTLCommandQueue', 'shaderManifest: MetalShaderArtifactManifest']:
        expected = expected.replace('private let ' + name, 'let ' + name)
    expected = expected.replace('  private let pipeline: any MTLComputePipelineState',
                                '  let scalarPlanePipeline: any MTLComputePipelineState\n  private let pipeline: any MTLComputePipelineState')
    expected = expected.replace('    let presentationDescriptor = MTLRenderPipelineDescriptor()', '''    guard let planeFunction = library.makeFunction(name: MetalShaderAuthority.scalarPlaneEntryPoint) else {
      throw MetalContractError.shaderEntryPointMissing
    }
    do {
      scalarPlanePipeline = try device.makeComputePipelineState(function: planeFunction)
    } catch {
      throw MetalContractError.shaderEntryPointMissing
    }
    let presentationDescriptor = MTLRenderPipelineDescriptor()''')
    for name in ['makeBuffer', 'outputPixels', 'binary64Bytes', 'allocatedBytes', 'gpuDuration']:
        expected = expected.replace('private func ' + name + '(', 'func ' + name + '(').replace('private func ' + name + '<', 'func ' + name + '<')
    expected = expected.replace('private static func roundedAllocationBytes', 'static func roundedAllocationBytes')
    return [] if current == expected else ['existing executor changed beyond shared plane pipeline and helpers']


def artifact_errors(root: Path) -> list[str]:
    errors = []
    digest = hashlib.sha256((root / 'Shaders/VoxeliaVolume.metal').read_bytes()).hexdigest()
    authority = (root / 'Sources/VoxeliaMetal/MetalShaderArtifact.swift').read_text()
    if digest not in authority or 'scalarPlaneEntryPoint = "voxeliaScalarPlane"' not in authority:
        errors.append('scalar plane shader authority differs')
    entries = ['voxeliaVolumeRaycast', 'voxeliaPresentationVertex', 'voxeliaPresentationFragment',
               'voxeliaDisplayFragment', 'voxeliaScalarPlane']
    for platform, target in [('macos', 'air64-apple-macos15.0'), ('ios', 'air64-apple-ios18.0'),
                             ('ios-simulator', 'air64-apple-ios18.0-simulator'),
                             ('tvos', 'air64-apple-tvos18.0'), ('visionos', 'air64-apple-xros2.0')]:
        base = root / 'Sources/VoxeliaMetal/Resources/Metal' / ('VoxeliaVolume-' + platform)
        manifest = json.loads(Path(str(base) + '.manifest.json').read_text())
        lib = Path(str(base) + '.metallib').read_bytes()
        if (manifest.get('sourceSha256') != digest or manifest.get('entryPoints') != entries
                or manifest.get('target') != target or manifest.get('schemaVersion') != '1.0.0'
                or manifest.get('compiler') != 'Apple metal 32023.864 (Metal Toolchain 17C7003j)'
                or manifest.get('metallibSha256') != hashlib.sha256(lib).hexdigest()):
            errors.append('plane staged artifact differs: ' + platform)
    return errors


def evaluate(root: Path) -> list[str]:
    errors = source_errors((root / EXECUTOR).read_text()) + artifact_errors(root)
    for path, checker in [('Shaders/VoxeliaVolume.metal', shader_errors),
                          ('Sources/VoxeliaMetal/MetalVolumeExecutor.swift', executor_errors)]:
        before = subprocess.check_output(['git', 'show', ENTRY + ':' + path], cwd=root, text=True)
        errors.extend(checker(before, (root / path).read_text()))
    record = json.loads((root / RECORD).read_text())
    if (record.get('entryCoreRevision') != ENTRY or record.get('sourceCopiedFromLegacy') is not False
            or record.get('qualificationClaim') is not False
            or record.get('legacyDecommissioningClaim') is not False
            or record.get('surfacePresentationClaim') is not False):
        errors.append('plane compute scope record differs')
    return errors
