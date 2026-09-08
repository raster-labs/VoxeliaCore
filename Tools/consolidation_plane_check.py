#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Scalar-plane successor controls; the historical package graph is replayed separately."""
from __future__ import annotations

import json
import re
from pathlib import Path

ENTRY = "47d0acf5e3d12fcd57cd845b7f451893343341eb"
REQUEST = "Sources/VoxeliaRendering/ScalarPlaneRenderRequest.swift"
EXECUTOR = "Sources/VoxeliaCPU/ReferenceScalarPlaneRenderer.swift"
RECORD = "Governance/CONSOLIDATION_PLANE_REFERENCE.json"


def manifest_errors(before: str, after: str) -> list[str]:
    old = 'name: "VoxeliaCPU",\n            dependencies: [\n                "VoxeliaImaging",'
    new = old + '\n                "VoxeliaRendering",\n                "VoxeliaStorage",'
    if before.count(old) != 1 or after != before.replace(old, new):
        return ["plane reference graph must add only CPU-to-Rendering and CPU-to-Storage"]
    return []


def source_errors(request: str, executor: str) -> list[str]:
    errors = []
    contracts = [
        (request, {"VoxeliaCore", "VoxeliaImaging"}, (
            "guard range == .normalized", "encoder.append(sampling.contentIdentity)",
            "encoder.append(mapping.contentIdentity)", "encoder.append(mappingColorEncoding.rawValue)",
            "encoder.append(coverage.rawValue)", "guard request.outputIntent == .offscreenReadback",
            "guard pixels <= budget.maximumPixelCount", "guard samples <= budget.maximumSampleCount",
            "guard working <= budget.maximumWorkingBytes", "sampleBytes.addingReportingOverflow(bytes)",
            "guard !workOverflow, !sampleOverflow, !byteOverflow, !workingOverflow")),
        (executor, {"Foundation", "VoxeliaImaging", "VoxeliaRendering", "VoxeliaStorage"}, (
            "ScalarPlaneReferenceAdmission(request: request, budget: budget)",
            "ScalarGridSampling.execute(", "request.mapping.apply(to: sample.value)",
            "maximumOutputBytes: admission.samplePayloadBytes", "maximumSampleCount: admission.sampleCount",
            "[UInt8](repeating: 0, count: admission.outputBytes)", "Task.checkCancellation()",
            "guard mapped.red.isFinite, mapped.green.isFinite, mapped.blue.isFinite,", "ReferenceDisplayEncoding.sRGB(fromLinear:",
            "RenderReadback(", "ImmutableByteStorage(", "maximumBytes: admission.outputBytes")),
    ]
    for source, imports, tokens in contracts:
        if set(re.findall(r"(?m)^\s*import\s+(\w+)", source)) != imports:
            errors.append("scalar-plane owner imports differ")
        for token in (*tokens, "// SPDX-License-Identifier: MIT", "#if !arch(arm64)"):
            if token not in source:
                errors.append("scalar-plane control missing: " + token)
    code = re.sub(r"(?m)//[^\n]*", "", executor)
    for token in ("storedInteger(", "ScalarVolumeSampler", "WindowMapping(", "ScalarLookupTable(",
                  "case .sigmoid", "MTLDevice", "RenderSession", "Task.detached"):
        if token in code:
            errors.append("scalar-plane reference duplicates owner or presentation authority: " + token)
    return errors


def contract_errors(root: Path) -> list[str]:
    errors = source_errors((root / REQUEST).read_text(), (root / EXECUTOR).read_text())
    record = json.loads((root / RECORD).read_text())
    if (record.get("entryCoreRevision") != ENTRY or record.get("sourceCopiedFromLegacy") is not False
            or record.get("qualificationClaim") is not False or record.get("legacyDecommissioningClaim") is not False
            or record.get("dependencyDecision", {}).get("addedAcyclicEdges") != [
                "VoxeliaCPU -> VoxeliaRendering", "VoxeliaCPU -> VoxeliaStorage"]):
        errors.append("scalar-plane successor record differs")
    return errors


def quantization_errors(root: Path) -> list[str]:
    errors = []
    record = json.loads((root / "Governance/CONSOLIDATION_PLANE_QUANTIZATION.json").read_text())
    if (record.get("entryCoreRevision") != "23890f3bd49377217010c8e6f8a95ca426b289f3"
            or record.get("sourceCopiedFromLegacy") is not False or record.get("qualificationClaim") is not False):
        errors.append("plane quantization successor record differs")
    contracts = {
        "Sources/VoxeliaRendering/RenderTransaction.swift": (
            "case normalizedUInt16LittleEndian", "case .normalizedUInt16LittleEndian: 2",
            "public static let displayPremultipliedRGBA16"),
        REQUEST: ("public enum ScalarPlaneOutputRounding", "encoder.append(rounding.rawValue)",
                  "voxelia.rendering.scalar-plane-request.v2", "request.outputProfile == .displayPremultipliedRGBA16"),
        EXECUTOR: ("componentBytes == 1 ? 255.0 : 65535.0", ".rounded(rule)",
                   "request.rounding == .nearestEven", "opaqueDisplayRGB?.red ?? ReferenceDisplayEncoding.sRGB(",
                   "if componentBytes == 2", "quantized >> 8"),
        "Sources/VoxeliaCPU/ReferenceCompositing.swift": (
            "let encoded = sRGB(fromLinear: component)", ".rounded(.toNearestOrEven)",
            "static func sRGB(fromLinear component: Double) -> Double"),
    }
    for path, tokens in contracts.items():
        source = (root / path).read_text()
        for token in tokens:
            if token not in source:
                errors.append("plane quantization control missing: " + token)
    return errors


def pipeline_errors(root: Path) -> list[str]:
    errors = []
    record = json.loads((root / "Governance/CONSOLIDATION_DISPLAY_PIPELINE.json").read_text())
    if (record.get("entryCoreRevision") != "de52efa6a443acc0dcb194eca08126bea93d8aaf"
            or record.get("sourceCopiedFromLegacy") is not False or record.get("qualificationClaim") is not False):
        errors.append("display pipeline successor record differs")
    source = (root / "Sources/VoxeliaRendering/ScalarDisplayPipeline.swift").read_text()
    if set(re.findall(r"(?m)^\s*import\s+(\w+)", source)) != {"VoxeliaCore"}:
        errors.append("display pipeline imports differ")
    for token in ("#if !arch(arm64)", "// SPDX-License-Identifier: MIT",
                  "encoder.append(mapping.contentIdentity)", "encoder.append(postLookup.contentIdentity)",
                  "contentIdentity = mapping.contentIdentity", "outputRange = postLookup.outputRange",
                  "let mapped = try mapping.apply(to: input)", "postLookup?.apply(to: mapped)"):
        if token not in source:
            errors.append("display pipeline control missing: " + token)
    request = (root / REQUEST).read_text()
    for token in ("public let mapping: ScalarPlaneMapping",
                  "let range = mapping.outputRange", "encoder.append(mapping.contentIdentity)"):
        if token not in request:
            errors.append("display pipeline request control missing: " + token)
    return errors


def color_errors(root: Path) -> list[str]:
    errors = []
    record = json.loads((root / "Governance/CONSOLIDATION_PLANE_COLOR.json").read_text())
    if (record.get("entryCoreRevision") != "1e3b5a0bc0be20946c218e2f4578c449c45f66d3"
            or record.get("sourceCopiedFromLegacy") is not False or record.get("qualificationClaim") is not False):
        errors.append("scalar color successor record differs")
    source = (root / "Sources/VoxeliaRendering/ScalarPlaneColorMapping.swift").read_text()
    if set(re.findall(r"(?m)^\s*import\s+(\w+)", source)) != {"VoxeliaCore"}:
        errors.append("scalar color owner imports differ")
    for token in ("#if !arch(arm64)", "// SPDX-License-Identifier: MIT",
                  "guard red.outputRange == .normalized, green.outputRange == .normalized,",
                  "blue.outputRange == .normalized", "encoder.append(red.contentIdentity)",
                  "encoder.append(green.contentIdentity)", "encoder.append(blue.contentIdentity)",
                  "case .intensity(let pipeline): pipeline.contentIdentity",
                  "mapping.red.apply(to: input)", "mapping.green.apply(to: input)", "mapping.blue.apply(to: input)"):
        if token not in source:
            errors.append("scalar color control missing: " + token)
    executor = (root / EXECUTOR).read_text()
    if executor.count("ScalarGridSampling.execute(") != 1:
        errors.append("scalar color must share one sampling evaluation")
    for token in ("(0...1).contains(mapped.red)", "(0...1).contains(mapped.green)", "(0...1).contains(mapped.blue)",
                  "opaqueDisplayRGB?.green", "opaqueDisplayRGB?.blue", "color.red * alpha", "color.green * alpha", "color.blue * alpha"):
        if token not in executor:
            errors.append("scalar color execution control missing: " + token)
    return errors


def execution_source_errors(transaction: str, results: str, plane: str, volume: str, reference: str) -> list[str]:
    errors = []
    contracts = [
        (transaction, {"VoxeliaCore", "VoxeliaExecution"}, (
            "public protocol RenderWorkloadRequest: Sendable", "public typealias ScheduledRenderRequest = ScheduledRenderWorkload<RenderRequest>",
            "public struct ScheduledRenderWorkload<Request: RenderWorkloadRequest>",
            "ticket.validate(workloadIdentity: request.contentIdentity)",
            "public let result: RenderExecutionResult", "permit.ticket.workloadIdentity == result.requestIdentity",
            "encoder.append(permit.contentIdentity)", "encoder.append(result.contentIdentity)")),
        (results, {"VoxeliaCore"}, ("public enum RenderExecutionResult", "case volume(RenderResult)",
            "case scalarPlane(ScalarPlaneExecutionResult)", "public var output: RenderOutput")),
        (plane, {"VoxeliaCore", "VoxeliaImaging"}, ("public struct ScalarPlaneExecutionResult",
            "guard !overflow", "multipliedReportingOverflow", "RenderResult.validateOutput(",
            "request.sampling.field.fieldIdentity", "request.sampling.contentIdentity", "request.mapping.contentIdentity",
            "RenderResult.encodeOutput(output, into: &encoder)")),
    ]
    for source, imports, tokens in contracts:
        if set(re.findall(r"(?m)^\s*import\s+(\w+)", source)) != imports:
            errors.append("render workload owner imports differ")
        for token in (*tokens, "#if !arch(arm64)", "// SPDX-License-Identifier: MIT"):
            if token not in source:
                errors.append("render workload control missing: " + token)
    for token in ("try Self.validateOutput(", "guard accountedSamples <= maximumSamples",
                  "switch (intent, output)", "readback.viewport == viewport", "readback.profile == profile",
                  "Self.encodeOutput(output, into: &encoder)", "voxelia.rendering.result.v1"):
        if token not in volume:
            errors.append("shared result control missing: " + token)
    for token in ("public let executionResult: ScalarPlaneExecutionResult",
                  "output: .offscreenReadback(readback)", "UInt64(admission.sampleCount)"):
        if token not in reference:
            errors.append("reference completion binding missing: " + token)
    for source in (transaction, results, plane):
        code = re.sub(r"(?m)//[^\n]*", "", source)
        for token in ("LatestWinsExecutionGate(", "RenderPresentationAuthority(", "MetalRenderSession(",
                      "BoundedResourceLedger(", "Task.detached", "RenderScene("):
            if token in code:
                errors.append("workload binding creates another authority or a fabricated scene: " + token)
    return errors


def execution_errors(root: Path) -> list[str]:
    paths = ["Sources/VoxeliaRendering/RenderExecutionTransaction.swift",
             "Sources/VoxeliaRendering/RenderExecutionResult.swift",
             "Sources/VoxeliaRendering/ScalarPlaneExecutionResult.swift",
             "Sources/VoxeliaRendering/RenderTransaction.swift", REQUEST]
    errors = execution_source_errors(*[(root / path).read_text() for path in paths])
    record = json.loads((root / "Governance/CONSOLIDATION_RENDER_WORKLOAD.json").read_text())
    if (record.get("entryCoreRevision") != "9fdf19d2e481992b831933681fd69d72508678da"
            or record.get("sourceCopiedFromLegacy") is not False or record.get("qualificationClaim") is not False
            or record.get("legacyDecommissioningClaim") is not False):
        errors.append("render workload successor record differs")
    return errors
