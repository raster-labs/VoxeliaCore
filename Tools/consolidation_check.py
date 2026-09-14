#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Successor scope gate for the first generic imaging consolidation increment."""
from __future__ import annotations

import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path

import post_ph12_wlvoi_padding_check as predecessor
import consolidation_plane_check as plane
import consolidation_metal_plane_check as metal_plane
import consolidation_field_residency_check as field_residency
import consolidation_frame_presentation_check as frame_presentation
import consolidation_plane_presentation_check as plane_presentation
import consolidation_presentation_evidence_check as actual_presentation
import consolidation_context_check as context
import consolidation_viewport_check as viewport

BASE = "6ffe80d4441744770f9b2b00bf285f953fef278d"
ROOT = Path(__file__).resolve().parents[1]
CHANGES = viewport.ADDITIONS | {
    'Sources/VoxeliaMetal/MetalRenderContext.swift',
    'Sources/VoxeliaMetal/MetalPresentationObservers.swift',
    'Tests/VoxeliaCoreFoundationTests/MetalRenderContextTests.swift',
    'Tests/VoxeliaCoreFoundationTests/MetalPresentationObserverTests.swift',
    'Tests/Probes/MetalPlanePresentation/Sources/MetalPlanePresentationProbe/SharedContextProbe.swift',
    'Tools/consolidation_context_check.py',
    'Tools/Tests/test_consolidation_context_check.py',
    'Tools/Tests/test_shared_context_probe.py',
    'Governance/CONSOLIDATION_RENDER_CONTEXT.json',

    "Sources/VoxeliaMetal/MetalLayerPresentationTarget.swift",
    "Sources/VoxeliaMetal/MetalRenderSession.swift",
    "Sources/VoxeliaRendering/RenderPresentation.swift",
    "Tests/VoxeliaCoreFoundationTests/PA04MetalRenderSessionTests.swift",
    'Governance/CONSOLIDATION_PRESENTATION_EVIDENCE.json',
    'Tools/consolidation_presentation_evidence_check.py',
    'Tools/Tests/test_consolidation_presentation_evidence_check.py',
    'Tools/Tests/test_volume_presentation_probe.py',
    'Tests/VoxeliaCoreFoundationTests/MetalPresentationEvidenceTests.swift',
    'Tests/VoxeliaCoreFoundationTests/MetalTransientPresentationEvidenceTests.swift',
    'Tests/Probes/MetalPlanePresentation/Sources/MetalPlanePresentationProbe/VolumeSessionProbe.swift',

    "Scripts/test.sh",
    'Sources/VoxeliaMetal/MetalScalarPlanePresentation.swift',
    'Tests/VoxeliaCoreFoundationTests/MetalScalarPlanePresentationTests.swift',
    'Tests/Probes/MetalPlanePresentation/Package.swift',
    'Tests/Probes/MetalPlanePresentation/Sources/MetalPlanePresentationProbe/Probe.swift',
    'Tools/plane_presentation_probe.py',
    'Tools/Tests/test_plane_presentation_probe.py',
    'Tools/consolidation_plane_presentation_check.py',
    'Tools/Tests/test_consolidation_plane_presentation_check.py',
    'Governance/CONSOLIDATION_PLANE_PRESENTATION.json',

    'Sources/VoxeliaMetal/MetalFramePresentation.swift',
    'Tests/VoxeliaCoreFoundationTests/MetalFramePresentationTests.swift',
    'Tools/consolidation_frame_presentation_check.py',
    'Tools/Tests/test_consolidation_frame_presentation_check.py',
    'Governance/CONSOLIDATION_FRAME_PRESENTATION.json',
    'Sources/VoxeliaMetal/MetalScalarFieldSource.swift',
    'Sources/VoxeliaMetal/MetalResidentScalarField.swift',
    'Tests/VoxeliaCoreFoundationTests/MetalScalarFieldResidencyTests.swift',
    'Tools/consolidation_field_residency_check.py',
    'Tools/Tests/test_consolidation_field_residency_check.py',
    'Governance/CONSOLIDATION_FIELD_RESIDENCY.json',

    'Sources/VoxeliaMetal/MetalScalarPlaneExecutor.swift',
    'Tests/VoxeliaCoreFoundationTests/MetalScalarPlaneTests.swift',
    'Tools/consolidation_metal_plane_check.py',
    'Tools/Tests/test_consolidation_metal_plane_check.py',
    'Governance/CONSOLIDATION_METAL_PLANE.json',
    'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.manifest.json',
    'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.metallib',
    'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.manifest.json',
    'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios.metallib',
    'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.manifest.json',
    'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.metallib',
    'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.manifest.json',
    'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-tvos.metallib',
    'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.manifest.json',
    'Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-visionos.metallib',
    'Shaders/VoxeliaVolume.metal',
    'Sources/VoxeliaMetal/MetalShaderArtifact.swift',

    'Sources/VoxeliaRendering/RenderExecutionTransaction.swift',
    'Sources/VoxeliaRendering/RenderExecutionResult.swift',
    'Sources/VoxeliaRendering/ScalarPlaneExecutionResult.swift',
    'Tests/VoxeliaCoreFoundationTests/RenderWorkloadExecutionTests.swift',
    'Governance/CONSOLIDATION_RENDER_WORKLOAD.json',

    "Sources/VoxeliaRendering/ScalarPlaneColorMapping.swift",
    "Governance/CONSOLIDATION_PLANE_COLOR.json",
    "Sources/VoxeliaRendering/ScalarDisplayPipeline.swift",
    "Governance/CONSOLIDATION_DISPLAY_PIPELINE.json",
    "Sources/VoxeliaRendering/RenderTransaction.swift",
    "Sources/VoxeliaCPU/ReferenceCompositing.swift",
    "Governance/CONSOLIDATION_PLANE_QUANTIZATION.json",
    "Package.swift",
    'Sources/VoxeliaRendering/ScalarPlaneRenderRequest.swift',
    'Sources/VoxeliaCPU/ReferenceScalarPlaneRenderer.swift',
    'Tests/VoxeliaCoreFoundationTests/ScalarPlaneReferenceTests.swift',
    'Governance/CONSOLIDATION_PLANE_REFERENCE.json',
    'Tools/consolidation_plane_check.py',
    'Tools/Tests/test_consolidation_plane_check.py',

    "Governance/CONSOLIDATION_NATIVE32_CONTRACTS.json",
    "Sources/VoxeliaImaging/NativeScalarVolume.swift",
    "Sources/VoxeliaImaging/ScalarVolumeBoxReduction.swift",
    "Sources/VoxeliaImaging/ScalarVolumeSupportExclusion.swift",
    "Sources/VoxeliaImaging/VolumeLayout.swift",
    "Sources/VoxeliaMetal/MetalContractError.swift",
    "Sources/VoxeliaMetal/MetalRefusalRegistry.swift",
    "Sources/VoxeliaMetal/MetalVolumeExecutor.swift",
    "Sources/VoxeliaMetal/MetalVolumeResidency.swift",
    "Sources/VoxeliaMetal/MetalWideScalarConversion.swift",
    "Tests/VoxeliaCoreFoundationTests/NativeScalar32Tests.swift",
    "Tests/VoxeliaCoreFoundationTests/PH08MetalDeviceTests.swift",

    'Sources/VoxeliaImaging/ScalarSamplingGrid.swift',
    'Sources/VoxeliaImaging/ScalarGridSampling.swift',
    'Tests/VoxeliaCoreFoundationTests/ScalarGridSamplingTests.swift',
    'Governance/CONSOLIDATION_GRID_CONTRACTS.json',

    "Sources/VoxeliaCPU/TrilinearVolumeSampler.swift",
    'Sources/VoxeliaImaging/ScalarVolumeSampler.swift',
    'Tests/VoxeliaCoreFoundationTests/ScalarVolumeSamplerTests.swift',
    'Governance/CONSOLIDATION_SAMPLING_CONTRACTS.json',

    "Sources/VoxeliaImaging/ScalarImageField.swift",
    "Sources/VoxeliaImaging/ScalarImageSequence.swift",
    "Tests/VoxeliaCoreFoundationTests/ScalarImageContractTests.swift",
    "Governance/CONSOLIDATION_IMAGE_CONTRACTS.json",

    "AGENTS.md",
    "Scripts/lint.sh",
    "Scripts/conformance.sh",
    "Sources/VoxeliaImaging/ImagingContractError.swift",
    "Sources/VoxeliaImaging/ImagingRefusalRegistry.swift",
    "Sources/VoxeliaImaging/ScalarVolumeAreaReduction.swift",
    "Tests/VoxeliaCoreFoundationTests/PH02RefusalRegistryTests.swift",
    "Tests/VoxeliaCoreFoundationTests/PH09ConsolidatedAcceptanceTests.swift",
    "Tests/VoxeliaCoreFoundationTests/PA04InteractionTransactionTests.swift",
    "Tests/VoxeliaCoreFoundationTests/ScalarVolumeExclusionSentinelTests.swift",
    "Tests/VoxeliaCoreFoundationTests/ScalarVolumeSupportExclusionTests.swift",
    "Tests/VoxeliaCoreFoundationTests/ScalarVolumeAreaReductionTests.swift",
    "Governance/CONSOLIDATION_REUSE_LEDGER.json",
    "Tools/consolidation_check.py",
    "Tools/Tests/test_consolidation_check.py",
}
NEW_FILES = viewport.ADDITIONS | {
    'Sources/VoxeliaMetal/MetalRenderContext.swift',
    'Sources/VoxeliaMetal/MetalPresentationObservers.swift',
    'Tests/VoxeliaCoreFoundationTests/MetalRenderContextTests.swift',
    'Tests/VoxeliaCoreFoundationTests/MetalPresentationObserverTests.swift',
    'Tests/Probes/MetalPlanePresentation/Sources/MetalPlanePresentationProbe/SharedContextProbe.swift',
    'Tools/consolidation_context_check.py',
    'Tools/Tests/test_consolidation_context_check.py',
    'Tools/Tests/test_shared_context_probe.py',
    'Governance/CONSOLIDATION_RENDER_CONTEXT.json',

    'Governance/CONSOLIDATION_PRESENTATION_EVIDENCE.json',
    'Tools/consolidation_presentation_evidence_check.py',
    'Tools/Tests/test_consolidation_presentation_evidence_check.py',
    'Tools/Tests/test_volume_presentation_probe.py',
    'Tests/VoxeliaCoreFoundationTests/MetalPresentationEvidenceTests.swift',
    'Tests/VoxeliaCoreFoundationTests/MetalTransientPresentationEvidenceTests.swift',
    'Tests/Probes/MetalPlanePresentation/Sources/MetalPlanePresentationProbe/VolumeSessionProbe.swift',

    'Sources/VoxeliaMetal/MetalScalarPlanePresentation.swift',
    'Tests/VoxeliaCoreFoundationTests/MetalScalarPlanePresentationTests.swift',
    'Tests/Probes/MetalPlanePresentation/Package.swift',
    'Tests/Probes/MetalPlanePresentation/Sources/MetalPlanePresentationProbe/Probe.swift',
    'Tools/plane_presentation_probe.py',
    'Tools/Tests/test_plane_presentation_probe.py',
    'Tools/consolidation_plane_presentation_check.py',
    'Tools/Tests/test_consolidation_plane_presentation_check.py',
    'Governance/CONSOLIDATION_PLANE_PRESENTATION.json',

    'Sources/VoxeliaMetal/MetalFramePresentation.swift',
    'Tests/VoxeliaCoreFoundationTests/MetalFramePresentationTests.swift',
    'Tools/consolidation_frame_presentation_check.py',
    'Tools/Tests/test_consolidation_frame_presentation_check.py',
    'Governance/CONSOLIDATION_FRAME_PRESENTATION.json',
    'Sources/VoxeliaMetal/MetalScalarFieldSource.swift',
    'Sources/VoxeliaMetal/MetalResidentScalarField.swift',
    'Tests/VoxeliaCoreFoundationTests/MetalScalarFieldResidencyTests.swift',
    'Tools/consolidation_field_residency_check.py',
    'Tools/Tests/test_consolidation_field_residency_check.py',
    'Governance/CONSOLIDATION_FIELD_RESIDENCY.json',

    'Sources/VoxeliaMetal/MetalScalarPlaneExecutor.swift',
    'Tests/VoxeliaCoreFoundationTests/MetalScalarPlaneTests.swift',
    'Tools/consolidation_metal_plane_check.py',
    'Tools/Tests/test_consolidation_metal_plane_check.py',
    'Governance/CONSOLIDATION_METAL_PLANE.json',

    'Sources/VoxeliaRendering/RenderExecutionResult.swift',
    'Sources/VoxeliaRendering/ScalarPlaneExecutionResult.swift',
    'Tests/VoxeliaCoreFoundationTests/RenderWorkloadExecutionTests.swift',
    'Governance/CONSOLIDATION_RENDER_WORKLOAD.json',

    "Sources/VoxeliaRendering/ScalarPlaneColorMapping.swift",
    "Governance/CONSOLIDATION_PLANE_COLOR.json",
    "Sources/VoxeliaRendering/ScalarDisplayPipeline.swift",
    "Governance/CONSOLIDATION_DISPLAY_PIPELINE.json",
    "Governance/CONSOLIDATION_PLANE_QUANTIZATION.json",
    'Sources/VoxeliaRendering/ScalarPlaneRenderRequest.swift',
    'Sources/VoxeliaCPU/ReferenceScalarPlaneRenderer.swift',
    'Tests/VoxeliaCoreFoundationTests/ScalarPlaneReferenceTests.swift',
    'Governance/CONSOLIDATION_PLANE_REFERENCE.json',
    'Tools/consolidation_plane_check.py',
    'Tools/Tests/test_consolidation_plane_check.py',

    "Sources/VoxeliaMetal/MetalWideScalarConversion.swift",
    "Tests/VoxeliaCoreFoundationTests/NativeScalar32Tests.swift",
    "Governance/CONSOLIDATION_NATIVE32_CONTRACTS.json",

    'Sources/VoxeliaImaging/ScalarSamplingGrid.swift',
    'Sources/VoxeliaImaging/ScalarGridSampling.swift',
    'Tests/VoxeliaCoreFoundationTests/ScalarGridSamplingTests.swift',
    'Governance/CONSOLIDATION_GRID_CONTRACTS.json',

    'Sources/VoxeliaImaging/ScalarVolumeSampler.swift',
    'Tests/VoxeliaCoreFoundationTests/ScalarVolumeSamplerTests.swift',
    'Governance/CONSOLIDATION_SAMPLING_CONTRACTS.json',

    "Sources/VoxeliaImaging/ScalarImageField.swift",
    "Sources/VoxeliaImaging/ScalarImageSequence.swift",
    "Tests/VoxeliaCoreFoundationTests/ScalarImageContractTests.swift",
    "Governance/CONSOLIDATION_IMAGE_CONTRACTS.json",

    "Sources/VoxeliaImaging/ScalarVolumeAreaReduction.swift",
    "Tests/VoxeliaCoreFoundationTests/ScalarVolumeAreaReductionTests.swift",
    "Governance/CONSOLIDATION_REUSE_LEDGER.json",
    "Tools/consolidation_check.py",
    "Tools/Tests/test_consolidation_check.py",
}


def run(root: Path, *command: str) -> subprocess.CompletedProcess:
    return subprocess.run(command, cwd=root, capture_output=True, text=True, timeout=300)


def inventory_errors(root: Path) -> list[str]:
    delta = run(root, "git", "diff", "--name-status", BASE)
    untracked = run(root, "git", "ls-files", "--others", "--exclude-standard")
    if delta.returncode or untracked.returncode:
        return ["successor inventory unavailable"]
    errors = []
    found = set(untracked.stdout.splitlines())
    for line in delta.stdout.splitlines():
        parts = line.split("\t")
        if len(parts) != 2 or parts[0] not in {"A", "M"}:
            errors.append("unsupported successor deletion or rename")
        else:
            found.add(parts[1])
    if found - CHANGES:
        errors.append("change outside admitted successor inventory")
    if NEW_FILES - found:
        errors.append("missing required successor file")
    return errors


def operator_errors(text: str) -> list[str]:
    errors = []
    imports = re.findall(r"(?m)^\s*import\s+(\w+)", text)
    if set(imports) != {"VoxeliaCore", "VoxeliaSpatial", "VoxeliaStorage"}:
        errors.append("area operator imports violate generic owner boundary")
    for token in ("#if !arch(arm64)", "// SPDX-License-Identifier: MIT",
                  "public enum ScalarVolumeAreaReduction", "Task.checkCancellation()",
                  "multipliedReportingOverflow", "areaReductionIncludedMeanExcluded"):
        if token not in text:
            errors.append("missing area operator contract: " + token)
    return errors


def image_contract_errors(root: Path) -> list[str]:
    errors = []
    contracts = {
        "ScalarImageField.swift": ({"VoxeliaCore"}, (
            "public struct ScalarImageField", "public func requireSourceVolume()",
            "guard case .source = provenance", "throw ImagingContractError.sourceFieldRequired",
            "provenance: .derived(parentField: fieldIdentity, operation: operation)")),
        "ScalarImageSequence.swift": ({"VoxeliaCore", "VoxeliaSpatial"}, (
            "public struct NativeScalarPlane", "public struct ScalarImageFrame",
            "public struct ScalarImageSequence", "frames.count <= maximumFrameCount",
            "identities.insert(frame.identity).inserted", "!timeOffsetSeconds.isFinite")),
    }
    record = json.loads((root / "Governance/CONSOLIDATION_IMAGE_CONTRACTS.json").read_text())
    if (record.get("sourceCopied") is not False
            or record.get("qualificationClaim") is not False
            or record.get("entryCoreRevision") != "cf79fea7ec4a244d069f7ef8fc274c5662c020e0"
            or record.get("capability") != "C01"):
        errors.append("image-contract successor record differs")
    for name, (allowed, required) in contracts.items():
        path = root / "Sources/VoxeliaImaging" / name
        if not path.is_file():
            errors.append("missing image contract: " + name)
            continue
        text = path.read_text()
        if set(re.findall(r"(?m)^\s*import\s+(\w+)", text)) != allowed:
            errors.append("image contract owner boundary differs: " + name)
        for token in (*required, "#if !arch(arm64)", "// SPDX-License-Identifier: MIT"):
            if token not in text:
                errors.append("missing image contract control: " + token)
    return errors



def sampling_contract_errors(sampler: str, adapter: str) -> list[str]:
    errors = []
    if set(re.findall(r"(?m)^\s*import\s+(\w+)", sampler)) != {"VoxeliaSpatial"}:
        errors.append("sampling owner boundary differs")
    for token in ("public struct ScalarVolumeSampler", "public enum ScalarSamplingValues",
                  "case .pipeline(let pipeline): return try pipeline.apply(toStoredValue: stored)",
                  "guard !volume.storedValueExclusion.excludes(stored) else { return nil }",
                  "guard weight > 0 else { continue }", "guard includedWeight > 0 else { return nil }",
                  "guard result.isFinite", "nearest: Int(centered.rounded(.toNearestOrAwayFromZero))"):
        if token not in sampler:
            errors.append("sampling contract missing: " + token)
    if set(re.findall(r"(?m)^\s*import\s+(\w+)", adapter)) != {"VoxeliaImaging", "VoxeliaSpatial"}:
        errors.append("CPU sampling adapter owner boundary differs")
    for token in ("private let sampler: ScalarVolumeSampler", "sampler.sample(",
                  "CPUContractError.nonFiniteVoxelCoordinate", "CPUContractError.componentOutOfBounds",
                  "CPUContractError.componentInterpretationUnsupported", "CPUContractError.worldToIndexUnavailable"):
        if token not in adapter:
            errors.append("CPU sampling compatibility missing: " + token)
    if re.search(r"\b(for|while)\b|storedInteger\(|includedWeight|AxisBracket", adapter):
        # Strip comments for executable duplication checks.
        code = re.sub(r"(?m)//[^\n]*", "", adapter)
        if re.search(r"\b(for|while)\b|storedInteger\(|includedWeight|AxisBracket", code):
            errors.append("CPU adapter duplicates sampling implementation")
    return errors


def current_padding_source_errors(root: Path) -> list[str]:
    # The historical checker is unchanged. Its sampler numerical controls now
    # apply to the Imaging implementation plus the remaining CPU public types.
    # All other paths still use their current source; conformance separately
    # replays the original whole checker at BASE.
    sources = {p: (root / p).read_text() for p in predecessor.PRODUCTION_FILES if (root / p).is_file()}
    errors = []
    sampler = (root / "Sources/VoxeliaImaging/ScalarVolumeSampler.swift").read_text()
    adapter = sources.get("Sources/VoxeliaCPU/TrilinearVolumeSampler.swift", "")
    errors.extend(sampling_contract_errors(sampler, adapter))
    sources["Sources/VoxeliaCPU/TrilinearVolumeSampler.swift"] = adapter + "\n" + sampler
    errors.extend(predecessor.source_contract_errors(sources))
    if len(sources) != len(predecessor.PRODUCTION_FILES):
        errors.append("padding production inventory is incomplete")
    record = json.loads((root / "Governance/CONSOLIDATION_SAMPLING_CONTRACTS.json").read_text())
    if (record.get("capability") != "C14" or record.get("sourceCopiedFromLegacy") is not False
            or record.get("entryCoreRevision") != "aea0aff067899cf3fef190ea9e94c3c04d1f424e"
            or record.get("qualificationClaim") is not False):
        errors.append("sampling successor record differs")
    return errors



def grid_contract_errors(root: Path) -> list[str]:
    errors = []
    contracts = {
        "ScalarSamplingGrid.swift": ({"VoxeliaCore", "VoxeliaSpatial"}, (
            "public struct ScalarSamplingGrid", "public struct ScalarSamplingDepth",
            "columns.multipliedReportingOverflow(by: rows)", "(lastOffset - firstOffset).isFinite")),
        "ScalarGridSampling.swift": ({"VoxeliaCore"}, (
            "public struct ScalarGridSamplingRequest", "public enum ScalarGridSampling",
            "Task.checkCancellation()", "outputBytes <= budget.maximumOutputBytes",
            "work <= budget.maximumSampleCount", "let sampler = try ScalarVolumeSampler(",
            "sampler.sample(atWorldPoint:", "coverageSum / Double(request.depth.sampleCount)")),
    }
    for name, (allowed, required) in contracts.items():
        path = root / "Sources/VoxeliaImaging" / name
        text = path.read_text()
        if set(re.findall(r"(?m)^\s*import\s+(\w+)", text)) != allowed:
            errors.append("grid owner boundary differs: " + name)
        for token in (*required, "#if !arch(arm64)", "// SPDX-License-Identifier: MIT"):
            if token not in text:
                errors.append("grid contract missing: " + token)
    record = json.loads((root / "Governance/CONSOLIDATION_GRID_CONTRACTS.json").read_text())
    if (record.get("sourceCopiedFromLegacy") is not False or record.get("qualificationClaim") is not False
            or record.get("entryCoreRevision") != "92ebdcad2ff884feccfc9b3e419eb62d39fd88c0"):
        errors.append("grid successor record differs")
    return errors



def native32_contract_errors(root: Path) -> list[str]:
    errors = []
    record = json.loads((root / "Governance/CONSOLIDATION_NATIVE32_CONTRACTS.json").read_text())
    if (record.get("entryCoreRevision") != "376d703bc2eae3c8ddd1a6d92cc1121c8589b7a9"
            or record.get("sourceCopiedFromLegacy") is not False or record.get("qualificationClaim") is not False):
        errors.append("native32 successor record differs")
    contracts = {
        "Sources/VoxeliaImaging/VolumeLayout.swift": ({"VoxeliaCore"}, (
            "case unsignedInteger32", "case signedInteger32", "allocatedBits == 32")),
        "Sources/VoxeliaImaging/NativeScalarVolume.swift": ({"VoxeliaCore", "VoxeliaSpatial", "VoxeliaStorage"}, (
            "layout.encoding.bytesPerComponent == 4", "UInt64(1) << UInt64(significantBits.bitsStored)")),
        "Sources/VoxeliaMetal/MetalWideScalarConversion.swift": (set(), (
            "Double(converted) == original", "throw MetalContractError.deviceScalarConversionInexact")),
    }
    for name, (imports, tokens) in contracts.items():
        text = (root / name).read_text()
        if set(re.findall(r"(?m)^\s*import\s+(\w+)", text)) != imports:
            errors.append("native32 owner boundary differs: " + name)
        for token in (*tokens, "// SPDX-License-Identifier: MIT", "#if !arch(arm64)"):
            if token not in text:
                errors.append("native32 contract missing: " + token)
    for name in ("MetalVolumeResidency.swift", "MetalVolumeExecutor.swift"):
        text = (root / "Sources/VoxeliaMetal" / name).read_text()
        if "MetalWideScalarConversion.requireExact(calibrated, converted: sample)" not in text:
            errors.append("native32 device precision guard missing: " + name)
    area = (root / "Sources/VoxeliaImaging/ScalarVolumeAreaReduction.swift").read_text()
    if "multipliedReportingOverflow(by: maximumMagnitude)" not in area:
        errors.append("native32 area arithmetic magnitude is not bounded")
    box = (root / "Sources/VoxeliaImaging/ScalarVolumeBoxReduction.swift").read_text()
    if "public static let maximumFactor = 8" not in box:
        errors.append("native32 box accumulation bound needs a successor proof")
    return errors


def current_base_and_predecessor_errors(root: Path) -> list[str]:
    # The new reference executor consumes existing Rendering/Storage contracts.
    # Admit exactly those two acyclic edges; every other historical file, tree,
    # ancestry and graph declaration remains checked. Replay the original gate
    # at its original revision below instead of changing that frozen checker.
    before = run(root, "git", "show", plane.ENTRY + ":Package.swift")
    if before.returncode:
        return ["plane predecessor manifest unavailable"]
    graph_errors = plane.manifest_errors(before.stdout, (root / "Package.swift").read_text())
    historical = predecessor.base_and_predecessor_errors(root)
    return graph_errors + [error for error in historical if error != "padding package graph differs"]


def evaluate(root: Path, replay: bool = False) -> list[str]:
    errors = inventory_errors(root) + image_contract_errors(root) + grid_contract_errors(root) + native32_contract_errors(root) + plane.contract_errors(root) + plane.quantization_errors(root) + plane.pipeline_errors(root) + plane.color_errors(root) + plane.execution_errors(root) + context.evaluate(root) + viewport.evaluate(root)
    # These continue to check current preserved owner, shader and source facts.
    # The predecessor's historical diff inventory/script entrypoints are
    # replayed at its exact baseline, never weakened to accept this successor.
    for gate in (predecessor.governance_errors, current_base_and_predecessor_errors,
                 current_padding_source_errors, predecessor.artifact_errors,
                 predecessor.witness_errors):
        errors.extend(gate(root))
    path = root / "Sources/VoxeliaImaging/ScalarVolumeAreaReduction.swift"
    if path.exists():
        errors.extend(operator_errors(path.read_text()))
    else:
        errors.append("area operator missing")
    record = json.loads((root / "Governance/CONSOLIDATION_REUSE_LEDGER.json").read_text())
    if record.get("sourceCopied") is not False or record.get("baseCommit") != BASE:
        errors.append("invalid conceptual reuse record")
    if replay:
        with tempfile.TemporaryDirectory(prefix="voxelia-consolidation-predecessor-") as scratch:
            clone = Path(scratch) / "source"
            result = run(root, "git", "clone", "--quiet", "--no-local", "--no-checkout", str(root), str(clone))
            if result.returncode:
                errors.append("predecessor clone unavailable")
            elif run(clone, "git", "checkout", "--quiet", "--detach", BASE).returncode:
                errors.append("predecessor revision unavailable")
            else:
                result = run(clone, sys.executable, "Tools/post_ph12_wlvoi_padding_check.py", "conformance")
                if result.returncode:
                    errors.append("exact predecessor conformance did not pass")
                tests = run(
                    clone, sys.executable, "-m", "unittest", "discover",
                    "-s", "Tools/Tests", "-p", "test_post_ph12_wlvoi_padding_check.py")
                if tests.returncode:
                    errors.append("exact predecessor checker tests did not pass")
        with tempfile.TemporaryDirectory(prefix="voxelia-consolidation-contracts-predecessor-") as scratch:
            clone = Path(scratch) / "source"
            result = run(root, "git", "clone", "--quiet", "--no-local", "--no-checkout", str(root), str(clone))
            if result.returncode or run(clone, "git", "checkout", "--quiet", "--detach",
                                       "bbe71d791970a506c326f259c6afcb2efe439e2c").returncode:
                errors.append("shared-contract predecessor revision unavailable")
            else:
                if run(clone, sys.executable, "Tools/consolidation_check.py", "conformance").returncode:
                    errors.append("exact shared-contract predecessor conformance did not pass")
                if run(clone, sys.executable, "-m", "unittest", "discover", "-s", "Tools/Tests",
                       "-p", "test_consolidation_check.py").returncode:
                    errors.append("exact shared-contract predecessor checker tests did not pass")
                if run(clone, "git", "checkout", "--quiet", "--detach", frame_presentation.ENTRY).returncode:
                    errors.append("field residency predecessor revision unavailable")
                else:
                    replay_field = "import sys; sys.path.insert(0, 'Tools'); import consolidation_field_residency_check as f; errors=f.evaluate(f.ROOT); print(errors); sys.exit(bool(errors))"
                    if run(clone, sys.executable, "-c", replay_field).returncode:
                        errors.append("exact field residency predecessor checker did not pass")
                if run(clone, "git", "checkout", "--quiet", "--detach", plane_presentation.ENTRY).returncode:
                    errors.append("common frame predecessor revision unavailable")
                else:
                    replay_frame = "import sys; sys.path.insert(0, 'Tools'); import consolidation_frame_presentation_check as f; errors=f.evaluate(f.ROOT); print(errors); sys.exit(bool(errors))"
                    if run(clone, sys.executable, "-c", replay_frame).returncode:
                        errors.append("exact common frame predecessor checker did not pass")
                    if run(clone, sys.executable, "-m", "unittest", "discover", "-s", "Tools/Tests",
                           "-p", "test_consolidation_frame_presentation_check.py").returncode:
                        errors.append("exact common frame predecessor mutations did not pass")
                if run(clone, "git", "checkout", "--quiet", "--detach", actual_presentation.ENTRY).returncode:
                    errors.append("plane display predecessor revision unavailable")
                else:
                    replay_plane = "import sys; sys.path.insert(0, 'Tools'); import consolidation_plane_presentation_check as p; errors=p.evaluate(p.ROOT); print(errors); sys.exit(bool(errors))"
                    if run(clone, sys.executable, "-c", replay_plane).returncode:
                        errors.append("exact plane display predecessor checker did not pass")
                    if run(clone, sys.executable, "-m", "unittest", "discover", "-s", "Tools/Tests",
                           "-p", "test_consolidation_plane_presentation_check.py").returncode:
                        errors.append("exact plane display predecessor mutations did not pass")
                if run(clone, "git", "checkout", "--quiet", "--detach", context.ENTRY).returncode:
                    errors.append("actual presentation predecessor revision unavailable")
                else:
                    replay_actual = "import sys; sys.path.insert(0, 'Tools'); import consolidation_presentation_evidence_check as p; errors=p.evaluate(p.ROOT); print(errors); sys.exit(bool(errors))"
                    if run(clone, sys.executable, "-c", replay_actual).returncode:
                        errors.append("exact actual presentation predecessor checker did not pass")
                    if run(clone, sys.executable, "-m", "unittest", "discover", "-s", "Tools/Tests",
                           "-p", "test_consolidation_presentation_evidence_check.py").returncode:
                        errors.append("exact actual presentation predecessor mutations did not pass")
                if run(clone, "git", "checkout", "--quiet", "--detach", viewport.ENTRY).returncode:
                    errors.append("viewport predecessor revision unavailable")
                else:
                    replay_context = "import sys; sys.path.insert(0, 'Tools'); import consolidation_context_check as c; errors=c.evaluate(c.ROOT); print(errors); sys.exit(bool(errors))"
                    if run(clone, sys.executable, "-c", replay_context).returncode:
                        errors.append("exact shared context predecessor checker did not pass")
                    if run(clone, sys.executable, "-m", "unittest", "discover", "-s", "Tools/Tests",
                           "-p", "test_consolidation_context_check.py").returncode:
                        errors.append("exact shared context predecessor mutations did not pass")
    return errors


def main() -> int:
    if sys.argv[1:] not in (["lint"], ["conformance"]):
        return 2
    try:
        errors = evaluate(ROOT, replay=sys.argv[1] == "conformance")
    except (OSError, ValueError, subprocess.TimeoutExpired) as error:
        print(json.dumps({"status": "blocked", "reason": type(error).__name__}))
        return 2
    print(json.dumps({"gate": "consolidation-core-001", "status": "fail" if errors else "pass", "errors": errors}))
    return 1 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
