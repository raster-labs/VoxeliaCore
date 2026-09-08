#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Fail-closed checks for the WLVOI-03 stored-value exclusion successor."""

from __future__ import annotations

import hashlib
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parents[1]
BASE_COMMIT = "1caeaef93dc637aa6727004b1c67df9da9661ddb"
BASE_TREE = "25e0e1aa422d680ef2148b99154bcd3f242ab3de"
CONTROL_ID = "WLVOI-2026-09-01-ownership-001"
RECORD_ID = "POST-PH12-WLVOI-CORE-PADDING-001"
ARCHITECTURE_SHA256 = "643ae389ea0541b12cf5a6eadea58b233fe7d8e6bf47ccfd051a511cc1df7511"
SENTINEL_HEX = "7FC005ED"

GOVERNANCE_FILES = {
    "Governance/POST_PH12_WLVOI_PADDING_GOVERNANCE.json": (
        "61b207e9f3e93cc41f80b660249d506b47fcb80046bc797c055fc4467dbd259a"
    ),
    "Governance/POST_PH12_WLVOI_PADDING_REQUIREMENTS.json": (
        "daff33dfc60401d075ae0763d818e09933e89a4ea07afa83fb5b1194d9db2d37"
    ),
    "Governance/POST_PH12_WLVOI_PADDING_TRACEABILITY.json": (
        "340db3d23fe7cdd20aa721be2f3a3ce18f1c19c13b50e458e5b1a7c6ff2f1b09"
    ),
}
PRODUCTION_FILES = {
    "Shaders/VoxeliaVolume.metal",
    "Sources/VoxeliaCPU/ReferenceVolumeRenderer.swift",
    "Sources/VoxeliaCPU/TrilinearVolumeSampler.swift",
    "Sources/VoxeliaImaging/NativeScalarVolume.swift",
    "Sources/VoxeliaMetal/MetalScalarSampleEncoding.swift",
    "Sources/VoxeliaMetal/MetalShaderArtifact.swift",
    "Sources/VoxeliaMetal/MetalVolumeExecutor.swift",
    "Sources/VoxeliaMetal/MetalVolumeResidency.swift",
    # Resident block-range skipping successor (AGENTS.md, 2026-09-07): the
    # session-owned range buffer is linted with the resident production set.
    "Sources/VoxeliaMetal/MetalResidentBlockRanges.swift",
    "Sources/VoxeliaMetal/MetalGradientField.swift",
}
TEST_FILES = {
    "Tests/VoxeliaCoreFoundationTests/D83MetalVolumeResidencyOptimizationTests.swift",
    "Tests/VoxeliaCoreFoundationTests/PH02GeometryAndVolumeTests.swift",
    "Tests/VoxeliaCoreFoundationTests/PH03Fixture.swift",
    "Tests/VoxeliaCoreFoundationTests/PH03ReferenceRendererTests.swift",
    "Tests/VoxeliaCoreFoundationTests/PH03SamplingTests.swift",
    "Tests/VoxeliaCoreFoundationTests/PH08MetalDeviceTests.swift",
}
METAL_RESOURCE_FILES = {
    f"Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-{platform}.{extension}"
    for platform in ("macos", "ios", "tvos", "visionos")
    for extension in ("manifest.json", "metallib")
}
PRESERVED_PREDECESSOR_FILES = {
    "Governance/POST_PH12_WLVOI_CORE_API_OWNERSHIP.json",
    "Governance/POST_PH12_WLVOI_CORE_GOVERNANCE.json",
    "Governance/POST_PH12_WLVOI_CORE_REFUSAL_REGISTRY.json",
    "Governance/POST_PH12_WLVOI_CORE_REQUIREMENTS.json",
    "Governance/POST_PH12_WLVOI_CORE_TRACEABILITY.json",
    "Tools/post_ph12_wlvoi_core_check.py",
    "Tools/Tests/test_post_ph12_wlvoi_core_check.py",
}
EXPECTED_INVENTORY = {
    ("M", "AGENTS.md"),
    ("M", "Scripts/conformance.sh"),
    ("M", "Scripts/lint.sh"),
    *(('A', path) for path in GOVERNANCE_FILES),
    *(
        ('M', path)
        for path in PRODUCTION_FILES
        if not path.endswith(("MetalScalarSampleEncoding.swift", "MetalResidentBlockRanges.swift", "MetalGradientField.swift"))
    ),
    ("A", "Sources/VoxeliaMetal/MetalScalarSampleEncoding.swift"),
    *(('M', path) for path in TEST_FILES),
    *(('M', path) for path in METAL_RESOURCE_FILES),
    ("A", "Tools/post_ph12_wlvoi_padding_check.py"),
    ("A", "Tools/Tests/test_post_ph12_wlvoi_padding_check.py"),
    # Successor 20cb272a ("Separate interactive and settled render quality")
    # landed without extending this inventory — repaired here rather than
    # silently regenerated (its files are shipped main history).
    ("M", "Sources/VoxeliaRendering/RenderPolicy.swift"),
    ("M", "Sources/VoxeliaMetal/MetalRenderSession.swift"),
    ("M", "Tests/VoxeliaCoreFoundationTests/PH06RenderPolicyTests.swift"),
    # iOS Simulator development-surface successor (AGENTS.md, 2026-09-02):
    # one simulator artifact pair, the artifact-selection/API guards, and
    # the matching replay + probe legs.
    ("A", "Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.metallib"),
    ("A", "Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-ios-simulator.manifest.json"),
    ("M", "Sources/VoxeliaMetal/MetalLayerPresentationTarget.swift"),
    ("M", "Scripts/metal-artifact-replay.sh"),
    ("M", "Scripts/platform-probes.sh"),
    # RasterOneImage high-volume successor: an owned-buffer adoption API keeps
    # immutable Array CoW semantics while avoiding a second full-volume copy.
    ("M", "Sources/VoxeliaStorage/ImmutableByteStorage.swift"),
    ("M", "Tests/VoxeliaCoreFoundationTests/PH02StorageAndLayoutTests.swift"),
    # Gradient-confidence headlight successor (AGENTS.md, 2026-09-04): the
    # physical-gradient headlight takes a consumer-supplied confidence ramp and
    # stencil radius through a tenth vector row; lit output gains a CPU oracle
    # and a deterministic synthetic grain witness; five metallibs rebuilt.
    ("M", "Sources/VoxeliaRendering/RenderScene.swift"),
    ("M", "Sources/VoxeliaRendering/RenderingContractError.swift"),
    ("M", "Sources/VoxeliaRendering/RenderingRefusalRegistry.swift"),
    ("M", "Sources/VoxeliaRendering/ScalarPresentationMapping.swift"),
    ("M", "Sources/VoxeliaCPU/CPUContractError.swift"),
    ("M", "Sources/VoxeliaCPU/CPURefusalRegistry.swift"),
    ("M", "Tests/VoxeliaCoreFoundationTests/D92PhysicalGradientLightingTests.swift"),
    ("M", "Tests/VoxeliaCoreFoundationTests/PH08ResourcePerformanceTests.swift"),
    ("M", "Tests/VoxeliaCoreFoundationTests/PostPH12PresentationTargetTests.swift"),
    ("M", "Tests/VoxeliaCoreFoundationTests/PH03RefusalRegistryTests.swift"),
    ("M", "Tests/VoxeliaCoreFoundationTests/PH09ConsolidatedAcceptanceTests.swift"),
    ("M", "Tests/VoxeliaCoreFoundationTests/PA04InteractionTransactionTests.swift"),
    ("A", "Tests/VoxeliaCoreFoundationTests/GradientConfidenceHeadlightTests.swift"),
    ("A", "Governance/POST_PH12_GRADIENT_CONFIDENCE_HEADLIGHT_GOVERNANCE.json"),
    ("A", "Governance/POST_PH12_GRADIENT_CONFIDENCE_HEADLIGHT_REQUIREMENTS.json"),
    ("A", "Governance/POST_PH12_GRADIENT_CONFIDENCE_HEADLIGHT_TRACEABILITY.json"),
    # Explicit preview stencil successor: existing shader arithmetic and
    # resource shape, with independently committed policy/quality selection.
    ("A", "Governance/POST_PH12_PREVIEW_HEADLIGHT_GOVERNANCE.json"),
    ("A", "Governance/POST_PH12_PREVIEW_HEADLIGHT_TRACEABILITY.json"),
    # Explicit current-frame cubic B-spline successor, same presentation taps.
    ("A", "Governance/POST_PH12_CURRENT_FRAME_RECONSTRUCTION.json"),
    ("A", "Governance/POST_PH12_CURRENT_FRAME_COST.json"),
    # Display-only quantization and exact unit-opacity completion successor.
    ("A", "Sources/VoxeliaMetal/MetalPresentationQuantization.swift"),
    ("A", "Tests/VoxeliaCoreFoundationTests/DisplayQuantizationAndOpaqueRayTests.swift"),
    ("A", "Governance/POST_PH12_DISPLAY_QUANTIZATION.json"),
    ("A", "Governance/POST_PH12_INTERIOR_GRADIENT_EXECUTION.json"),
    ("A", "Governance/POST_PH12_GRADIENT_FIELD_FILTERING.json"),
    ("A", "Governance/POST_PH12_EDGE_PRESERVING_RECONSTRUCTION.json"),
    ("A", "Sources/VoxeliaMetal/MetalGradientField.swift"),
    ("A", "Tests/VoxeliaCoreFoundationTests/GradientFieldFilteringTests.swift"),
    # Presentation reconstruction successor (AGENTS.md, 2026-09-06): a quality
    # commitment may carry an edge-clamped box-average radius that the
    # presentation fragment applies while mapping the ray raster onto the
    # drawable; readback intents refuse it; five metallibs rebuilt.
    ("M", "Sources/VoxeliaRendering/RenderTransaction.swift"),
    ("M", "Sources/VoxeliaRendering/RenderPolicy.swift"),
    ("A", "Tests/VoxeliaCoreFoundationTests/PresentationReconstructionTests.swift"),
    ("A", "Governance/POST_PH12_PRESENTATION_RECONSTRUCTION_GOVERNANCE.json"),
    ("A", "Governance/POST_PH12_PRESENTATION_RECONSTRUCTION_REQUIREMENTS.json"),
    ("A", "Governance/POST_PH12_PRESENTATION_RECONSTRUCTION_TRACEABILITY.json"),
    # Temporal successor of the presentation reconstruction (AGENTS.md,
    # 2026-09-06): a session-owned, ledger-accounted history raster blended by
    # the presentation fragment; refusal VOX-MET-038.
    ("A", "Sources/VoxeliaMetal/MetalPresentationHistory.swift"),
    ("M", "Sources/VoxeliaMetal/MetalContractError.swift"),
    ("M", "Sources/VoxeliaMetal/MetalRefusalRegistry.swift"),
    ("M", "Tests/VoxeliaCoreFoundationTests/PH08MetalDeviceTests.swift"),
    # Presentation-field successor (AGENTS.md, 2026-09-06): integer box
    # reduction of a scalar volume per axis, exclusion-aware, identity-bearing;
    # four imaging refusals VOX-IMG-013...016.
    ("A", "Sources/VoxeliaImaging/ScalarVolumeBoxReduction.swift"),
    ("M", "Sources/VoxeliaImaging/ImagingContractError.swift"),
    ("M", "Sources/VoxeliaImaging/ImagingRefusalRegistry.swift"),
    ("M", "Tests/VoxeliaCoreFoundationTests/PH02RefusalRegistryTests.swift"),
    ("A", "Tests/VoxeliaCoreFoundationTests/ScalarVolumeBoxReductionTests.swift"),
    ("A", "Governance/POST_PH12_VOLUME_BOX_REDUCTION_GOVERNANCE.json"),
    ("A", "Governance/POST_PH12_VOLUME_BOX_REDUCTION_REQUIREMENTS.json"),
    ("A", "Governance/POST_PH12_VOLUME_BOX_REDUCTION_TRACEABILITY.json"),
    # Scheduled presentation evidence successor (AGENTS.md, 2026-09-07): an
    # interactive frame may return once its drawable is handed to the
    # compositor; the on-glass instant follows through the session.
    ("M", "Sources/VoxeliaRendering/RenderPresentation.swift"),
    ("M", "Sources/VoxeliaRendering/RenderPolicy.swift"),
    ("M", "Sources/VoxeliaMetal/MetalRenderSession.swift"),
    ("M", "Tests/VoxeliaCoreFoundationTests/PA04MetalRenderSessionTests.swift"),
    ("M", "Scripts/test.sh"),
    ("A", "Governance/POST_PH12_SCHEDULED_PRESENTATION_EVIDENCE_GOVERNANCE.json"),
    ("A", "Governance/POST_PH12_SCHEDULED_PRESENTATION_EVIDENCE_REQUIREMENTS.json"),
    ("A", "Governance/POST_PH12_SCHEDULED_PRESENTATION_EVIDENCE_TRACEABILITY.json"),
    ("A", "Governance/POST_PH12_PRESENTATION_RASTER_MAPPING_GOVERNANCE.json"),
    ("A", "Governance/POST_PH12_PRESENTATION_RASTER_MAPPING_REQUIREMENTS.json"),
    ("A", "Governance/POST_PH12_PRESENTATION_RASTER_MAPPING_TRACEABILITY.json"),
    ("A", "Sources/VoxeliaImaging/ScalarVolumeSupportExclusion.swift"),
    ("A", "Tests/VoxeliaCoreFoundationTests/ScalarVolumeSupportExclusionTests.swift"),
    ("A", "Sources/VoxeliaImaging/ScalarVolumeExclusionSentinel.swift"),
    ("A", "Tests/VoxeliaCoreFoundationTests/ScalarVolumeExclusionSentinelTests.swift"),
    ("A", "Governance/POST_PH12_PRESENTATION_FIELD_SUPPORT_EXCLUSION_GOVERNANCE.json"),
    ("A", "Governance/POST_PH12_PRESENTATION_FIELD_SUPPORT_EXCLUSION_REQUIREMENTS.json"),
    ("A", "Governance/POST_PH12_PRESENTATION_FIELD_SUPPORT_EXCLUSION_TRACEABILITY.json"),
    # Resident block-range skipping successor (AGENTS.md, 2026-09-07): a
    # session-owned, ledger-reserved (minimum, maximum) per eight-voxel block
    # of the resident samples lets the resident march step over blocks that
    # cannot classify to any opacity with byte-identical output; refusal
    # VOX-MTL-040; five metallibs rebuilt. The shader, executor and session
    # files are already inventoried as modified.
    ("A", "Sources/VoxeliaMetal/MetalResidentBlockRanges.swift"),
    ("A", "Tests/VoxeliaCoreFoundationTests/ResidentBlockRangeSkippingTests.swift"),
    ("M", "Tests/VoxeliaCoreFoundationTests/D87MetalResidentReleaseLifetimeTests.swift"),
    ("M", "Tests/VoxeliaCoreFoundationTests/PA04CombinedInteractionRenderSessionTests.swift"),
    ("A", "Governance/POST_PH12_RESIDENT_BLOCK_RANGE_SKIPPING_GOVERNANCE.json"),
    ("A", "Governance/POST_PH12_RESIDENT_BLOCK_RANGE_SKIPPING_REQUIREMENTS.json"),
    ("A", "Governance/POST_PH12_RESIDENT_BLOCK_RANGE_SKIPPING_TRACEABILITY.json"),
    # Review corrections: cache pressure must not refuse an admitted frame,
    # and history motion must compare positions in a common ray raster.
    ("A", "Tests/VoxeliaCoreFoundationTests/ResidentBlockRangeAdmissionTests.swift"),
    ("A", "Tests/VoxeliaCoreFoundationTests/PresentationHistoryRasterMotionTests.swift"),
    ("A", "Governance/POST_PH12_PRESENTATION_HISTORY_RASTER_CORRECTION_GOVERNANCE.json"),
    ("A", "Governance/POST_PH12_PRESENTATION_HISTORY_RASTER_CORRECTION_REQUIREMENTS.json"),
    ("A", "Governance/POST_PH12_PRESENTATION_HISTORY_RASTER_CORRECTION_TRACEABILITY.json"),
    # Constant-field reconstruction successor (AGENTS.md, 2026-09-07):
    # exact equal included contributors cannot acquire a rounded gradient.
    # The governed shader and its artifacts are already inventoried above.
    ("A", "Tests/VoxeliaCoreFoundationTests/ConstantFieldHeadlightTests.swift"),
    ("A", "Governance/POST_PH12_CONSTANT_FIELD_RECONSTRUCTION_GOVERNANCE.json"),
    ("A", "Governance/POST_PH12_CONSTANT_FIELD_RECONSTRUCTION_REQUIREMENTS.json"),
    ("A", "Governance/POST_PH12_CONSTANT_FIELD_RECONSTRUCTION_TRACEABILITY.json"),
}
REQUIREMENTS = {f"REQ-CORE-WLVOI-PAD-{number:03d}" for number in range(1, 6)}
TESTS = {f"WLVOI-PAD-T{number:03d}" for number in range(1, 8)}


def command(root: Path, *arguments: str) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run(arguments, cwd=root, capture_output=True, check=False)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def load_json(relative: str, root: Path = ROOT) -> Any:
    return json.loads((root / relative).read_text(encoding="utf-8"))


def revision_bytes(root: Path, revision: str, relative: str) -> bytes | None:
    result = command(root, "git", "show", f"{revision}:{relative}")
    return None if result.returncode else result.stdout


def governance_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    for relative, expected_hash in GOVERNANCE_FILES.items():
        path = root / relative
        if not path.is_file():
            errors.append(f"padding governance record is missing: {relative}")
            continue
        if sha256(path.read_bytes()) != expected_hash:
            errors.append(f"padding governance record differs: {relative}")
            continue
        try:
            payload = load_json(relative, root)
        except json.JSONDecodeError:
            errors.append(f"padding governance record is invalid JSON: {relative}")
            continue
        if payload.get("programmeControlId") != CONTROL_ID:
            errors.append(f"padding control identifier differs: {relative}")
        if payload.get("recordId") != RECORD_ID:
            errors.append(f"padding record identifier differs: {relative}")
        for key in ("acceptanceClaim", "releaseClaim"):
            if payload.get(key) is not False:
                errors.append(f"padding {relative} {key} differs")

    governance = load_json(
        "Governance/POST_PH12_WLVOI_PADDING_GOVERNANCE.json", root
    )
    if governance.get("entryBase") != {
        "commit": BASE_COMMIT,
        "tree": BASE_TREE,
    }:
        errors.append("padding entry base differs")
    architecture = governance.get("architecture", {})
    if architecture.get("adoptedSha256") != ARCHITECTURE_SHA256:
        errors.append("padding adopted architecture digest differs")
    scope = governance.get("scope", {})
    if scope.get("exactInternalSentinelBitPattern") != f"0x{SENTINEL_HEX}":
        errors.append("padding governed sentinel differs")
    if scope.get("secondMaskAllocationAdded") is not False:
        errors.append("padding second-mask claim differs")

    requirements = load_json(
        "Governance/POST_PH12_WLVOI_PADDING_REQUIREMENTS.json", root
    ).get("requirements", [])
    traceability = load_json(
        "Governance/POST_PH12_WLVOI_PADDING_TRACEABILITY.json", root
    ).get("tests", [])
    observed_requirements = {str(row.get("id", "")) for row in requirements}
    observed_tests = {str(row.get("id", "")) for row in traceability}
    if observed_requirements != REQUIREMENTS:
        errors.append("padding requirement identifiers differ")
    if observed_tests != TESTS:
        errors.append("padding traceability identifiers differ")
    for row in requirements:
        if not set(row.get("verification", [])).issubset(TESTS):
            errors.append(f"padding requirement verification differs: {row.get('id')}")
    for row in traceability:
        if not set(row.get("requirements", [])).issubset(REQUIREMENTS):
            errors.append(f"padding test requirement link differs: {row.get('id')}")
    return errors


def base_and_predecessor_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    tree = command(root, "git", "show", "-s", "--format=%T", BASE_COMMIT)
    if tree.returncode or tree.stdout.decode().strip() != BASE_TREE:
        errors.append("padding predecessor commit or tree differs")
    ancestor = command(root, "git", "merge-base", "--is-ancestor", BASE_COMMIT, "HEAD")
    if ancestor.returncode:
        errors.append("padding predecessor is not an ancestor of HEAD")
    if revision_bytes(root, BASE_COMMIT, "Package.swift") != (root / "Package.swift").read_bytes():
        errors.append("padding package graph differs")
    for relative in PRESERVED_PREDECESSOR_FILES:
        expected = revision_bytes(root, BASE_COMMIT, relative)
        path = root / relative
        if expected is None or not path.is_file() or path.read_bytes() != expected:
            errors.append(f"padding predecessor file differs: {relative}")
    return errors


def source_contract_errors(sources: dict[str, str]) -> list[str]:
    errors: list[str] = []
    required_tokens = {
        "Sources/VoxeliaImaging/NativeScalarVolume.swift": (
            "public let storedValueExclusion: ScalarStoredValueExclusion",
            "storedValueExclusion: ScalarStoredValueExclusion = .none",
            "public func calibratedIncludedValue(",
            "guard !storedValueExclusion.excludes(stored) else { return nil }",
            '"voxelia.imaging.native-scalar-volume.v2"',
            '"voxelia.imaging.native-scalar-volume.v1"',
        ),
        "Sources/VoxeliaCPU/TrilinearVolumeSampler.swift": (
            "public struct TrilinearScalarSample",
            "guard weight > 0 else { continue }",
            "volume.storedValueExclusion.excludes(stored)",
            "guard includedWeight > 0 else { return nil }",
            "value: sum / includedWeight",
            "coverage: min(max(includedWeight, 0), 1)",
        ),
        "Sources/VoxeliaCPU/ReferenceVolumeRenderer.swift": (
            "opacity: classified.opacity * sample.coverage",
            "coverageAdjusted",
            "sampleLength: sampleLength",
        ),
        "Sources/VoxeliaMetal/MetalScalarSampleEncoding.swift": (
            f"excludedBitPattern: UInt32 = 0x{SENTINEL_HEX[:4]}_{SENTINEL_HEX[4:]}",
            "static let excluded = Float(bitPattern: excludedBitPattern)",
        ),
        "Sources/VoxeliaMetal/MetalVolumeExecutor.swift": (
            "calibratedIncludedValue(x: x, y: y, z: z)",
            "MetalScalarSampleEncoding.excluded",
            "volume.storedValueExclusion.lowerBound == nil ? 0 : 1",
            # Gradient-confidence headlight successor: tenth policy row.
            "static let vectorRowCount = 10",
            "Self.headlightPolicyRow(request.scene.headlightPolicy, quality: request.quality)",
            "guard let policy else { return SIMD4(0, 1, 0, 0) }",
            # Presentation reconstruction successor: fourth count of row two.
            "SIMD4(columns, rows, sampleCount, reconstructionRadius)",
            "exactly: request.quality.presentationReconstructionRadius",
            # Temporal successor: tenth row z/w and the history binding.
            "policyRow.z = Float(quality.presentationHistoryWeight)",
            "encoder.setFragmentBuffer(history ?? frame.outputBuffer, offset: 0, index: 3)",
            # Resident block-range skipping successor: transparent spans.
            "zeroOpacitySpans(of:",
        ),
        "Sources/VoxeliaMetal/MetalResidentBlockRanges.swift": (
            # Resident block-range skipping successor: block edge and owner.
            "static let blockEdge = 8",
            "MetalResidentBlockRanges",
        ),
        "Sources/VoxeliaMetal/MetalVolumeResidency.swift": (
            "volume.storedValueExclusion.excludes(stored)",
            "MetalScalarSampleEncoding.excluded",
            "MemoryLayout<Float>.stride",
        ),
        "Shaders/VoxeliaVolume.metal": (
            f"0x{SENTINEL_HEX}u",
            "as_type<uint>(value) == voxeliaExcludedSampleBitPattern",
            "if (weight <= 0.0f)",
            "accumulated / includedWeight",
            "classified.w *= scalar.coverage",
            "hasStoredValueExclusion",
            "gradientAvailable && gradientMagnitude > 0.0001f",
            # Gradient-confidence headlight successor.
            "const float gradientConfidenceRamp = vectors[9].x;",
            "const float gradientStencilRadius = max(vectors[9].y, 1.0f);",
            "if (gradientConfidenceRamp > 0.0f) {",
            "classified.xyz = mix(classified.xyz, shaded, confidence);",
            # Presentation reconstruction successor.
            "const uint reconstructionRadius = counts[1].w;",
            "if (reconstructionRadius == 0u) {",
            "const int radius = int(min(reconstructionRadius, 4u));",
            "accumulated / neighbourCount",
            # Temporal successor.
            "const float historyWeight = vectors[9].z;",
            "reconstructed = mix(reconstructed, history[index], historyWeight);",
            "history[index] = reconstructed;",
            # Resident block-range skipping successor.
            "const device float2 *blockRanges [[buffer(5)]]",
            "const uint blockEdge = counts[2].w;",
            "range.x > range.y || range.y <= zeroBelow || range.x >= zeroAbove",
            # Constant-field reconstruction successor: equality is exact and
            # heterogeneous footprints retain their weighted arithmetic.
            "bool constantIncludedValue = true;",
            "else if (sample != firstIncludedValue)",
            "constantIncludedValue = false;",
            "constantIncludedValue ? firstIncludedValue : accumulated, 1.0f, true",
            "constantIncludedValue ? firstIncludedValue : accumulated / includedWeight",
        ),
    }
    for relative, tokens in required_tokens.items():
        source = sources.get(relative, "")
        for token in tokens:
            if token not in source:
                errors.append(f"padding source token is missing: {relative}: {token}")

    residency = sources.get("Sources/VoxeliaMetal/MetalVolumeResidency.swift", "")
    start = residency.find("private func makeResidentBuffer(")
    end = residency.find("private func encodeResidentSamples(", start)
    resident_factory = residency[start:end] if start >= 0 and end > start else ""
    if resident_factory.count("device.makeBuffer(") != 1:
        errors.append("padding resident allocation topology differs")
    new_encoding = sources.get(
        "Sources/VoxeliaMetal/MetalScalarSampleEncoding.swift", ""
    ).lower()
    for forbidden in ("maskbuffer", "validitybuffer", "coveragebuffer", "mtlbuffer"):
        if forbidden in new_encoding:
            errors.append(f"padding second-buffer token is present: {forbidden}")

    neutral_sources = "\n".join(sources.values())
    for token in ("DICOM", "Hounsfield", "patient", "Bone", "Lung", "RasterOneImage"):
        if re.search(rf"\b{re.escape(token)}\b", neutral_sources, re.IGNORECASE):
            errors.append(f"padding domain-specific production token is present: {token}")
    return errors


def source_errors(root: Path = ROOT) -> list[str]:
    sources = {
        relative: (root / relative).read_text(encoding="utf-8")
        for relative in PRODUCTION_FILES
        if (root / relative).is_file()
    }
    errors = source_contract_errors(sources)
    if len(sources) != len(PRODUCTION_FILES):
        errors.append("padding production inventory is incomplete")
    return errors


def artifact_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    shader = root / "Shaders/VoxeliaVolume.metal"
    source_hash = sha256(shader.read_bytes())
    authority = (root / "Sources/VoxeliaMetal/MetalShaderArtifact.swift").read_text(
        encoding="utf-8"
    )
    if source_hash not in authority:
        errors.append("padding shader authority digest differs")
    expected_targets = {
        "macos": "air64-apple-macos15.0",
        "ios": "air64-apple-ios18.0",
        "tvos": "air64-apple-tvos18.0",
        "visionos": "air64-apple-xros2.0",
    }
    for platform, target in expected_targets.items():
        base = root / "Sources/VoxeliaMetal/Resources/Metal" / f"VoxeliaVolume-{platform}"
        manifest_path = Path(f"{base}.manifest.json")
        metallib_path = Path(f"{base}.metallib")
        try:
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            errors.append(f"padding {platform} manifest is invalid")
            continue
        if manifest.get("sourceSha256") != source_hash:
            errors.append(f"padding {platform} source digest differs")
        if manifest.get("target") != target:
            errors.append(f"padding {platform} target differs")
        if not metallib_path.is_file() or manifest.get("metallibSha256") != sha256(
            metallib_path.read_bytes()
        ):
            errors.append(f"padding {platform} metallib digest differs")
    return errors


def witness_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    tokens = {
        "PH02GeometryAndVolumeTests.swift": (
            "stored-value exclusion is evaluated before calibration",
            "the none default remains compatible",
        ),
        "PH03SamplingTests.swift": (
            "ignores zero-weight padding",
            "wholly excluded trilinear footprint",
        ),
        "PH03ReferenceRendererTests.swift": (
            "partial coverage scales opacity",
            "halfCoveredOpaque.opacity - 0.5",
        ),
        "PH08MetalDeviceTests.swift": (
            "coverage-aware CPU oracle",
            "constantOpacity: 1",
            "allObservedComponentsAreFinite",
        ),
        "D83MetalVolumeResidencyOptimizationTests.swift": (
            "exclusion before calibration in one allocation",
            "encoding: .signedInteger16",
            "inclusiveLowerBound: -32_768",
            "MetalScalarSampleEncoding.excludedBitPattern",
            "lifetimePhysicalReleaseCount == 1",
        ),
        "ConstantFieldHeadlightTests.swift": (
            "func flatFieldMotionInvariant(",
            "func constantIncludedSupport(",
            "func finiteConstantExtrema(",
            "func genuineRampShading(",
        ),
    }
    directory = root / "Tests/VoxeliaCoreFoundationTests"
    for filename, required in tokens.items():
        path = directory / filename
        source = path.read_text(encoding="utf-8") if path.is_file() else ""
        for token in required:
            if token not in source:
                errors.append(f"padding witness token is missing: {filename}: {token}")
    return errors


def effective_inventory(root: Path = ROOT) -> tuple[set[tuple[str, str]], list[str]]:
    result = command(root, "git", "diff", "--name-status", BASE_COMMIT)
    if result.returncode:
        return set(), ["padding inventory diff failed"]
    observed: set[tuple[str, str]] = set()
    errors: list[str] = []
    for raw in result.stdout.decode().splitlines():
        fields = raw.split("\t")
        if len(fields) != 2 or fields[0] not in {"A", "M"}:
            errors.append(f"padding inventory status is unsupported: {raw}")
            continue
        observed.add((fields[0], fields[1]))
    untracked = command(root, "git", "ls-files", "--others", "--exclude-standard")
    if untracked.returncode:
        errors.append("padding untracked inventory failed")
    else:
        for relative in untracked.stdout.decode().splitlines():
            observed.add(("A", relative))
    return observed, errors


def inventory_errors(root: Path = ROOT) -> list[str]:
    observed, errors = effective_inventory(root)
    missing = sorted(EXPECTED_INVENTORY - observed)
    unexpected = sorted(observed - EXPECTED_INVENTORY)
    if missing:
        errors.append(f"padding inventory missing: {missing}")
    if unexpected:
        errors.append(f"padding inventory unexpected: {unexpected}")
    return errors


def script_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    lint = (root / "Scripts/lint.sh").read_text(encoding="utf-8")
    conformance = (root / "Scripts/conformance.sh").read_text(encoding="utf-8")
    for source, token in (
        (lint, "post_ph12_wlvoi_padding_check.py"),
        (conformance, "post_ph12_wlvoi_padding_check.py"),
        (conformance, "test_post_ph12_wlvoi_padding_check.py"),
    ):
        if token not in source:
            errors.append(f"padding script token is missing: {token}")
    return errors


def replay_predecessor(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    with tempfile.TemporaryDirectory(prefix="voxelia-wlvoi-padding-predecessor-") as directory:
        clone = Path(directory) / "repository"
        cloned = command(
            Path(directory),
            "git", "clone", "--quiet", "--no-local", "--no-checkout", str(root), str(clone),
        )
        if cloned.returncode:
            return ["padding predecessor clone failed"]
        checked_out = command(clone, "git", "checkout", "--quiet", "--detach", BASE_COMMIT)
        if checked_out.returncode:
            return ["padding predecessor checkout failed"]
        checked = command(
            clone,
            "python3", "Tools/post_ph12_wlvoi_core_check.py", "conformance",
        )
        if checked.returncode:
            errors.append("padding predecessor WLVOI conformance replay failed")
    return errors


def all_errors(root: Path = ROOT, include_replay: bool = False) -> list[str]:
    errors = [
        *governance_errors(root),
        *base_and_predecessor_errors(root),
        *source_errors(root),
        *artifact_errors(root),
        *witness_errors(root),
        *inventory_errors(root),
        *script_errors(root),
    ]
    if include_replay:
        errors.extend(replay_predecessor(root))
    return errors


def main() -> int:
    mode = sys.argv[1] if len(sys.argv) > 1 else "lint"
    if mode not in {"lint", "conformance"}:
        print("error: expected lint or conformance", file=sys.stderr)
        return 2
    errors = all_errors(include_replay=mode == "conformance")
    for error in errors:
        print(f"error: {error}", file=sys.stderr)
    if errors:
        return 1
    print(f"WLVOI-03 padding {mode} passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
