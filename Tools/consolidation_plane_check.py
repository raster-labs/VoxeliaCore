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
            "encoder.append(displayMapping.contentIdentity)", "encoder.append(mappingColorEncoding.rawValue)",
            "encoder.append(coverage.rawValue)", "guard request.outputIntent == .offscreenReadback",
            "guard pixels <= budget.maximumPixelCount", "guard samples <= budget.maximumSampleCount",
            "guard working <= budget.maximumWorkingBytes", "sampleBytes.addingReportingOverflow(bytes)",
            "guard !workOverflow, !sampleOverflow, !byteOverflow, !workingOverflow")),
        (executor, {"Foundation", "VoxeliaImaging", "VoxeliaRendering", "VoxeliaStorage"}, (
            "ScalarPlaneReferenceAdmission(request: request, budget: budget)",
            "ScalarGridSampling.execute(", "request.displayMapping.apply(to: sample.value)",
            "maximumOutputBytes: admission.samplePayloadBytes", "maximumSampleCount: admission.sampleCount",
            "[UInt8](repeating: 0, count: admission.outputBytes)", "Task.checkCancellation()",
            "guard mapped.isFinite, (0...1).contains(mapped)", "ReferenceDisplayEncoding.sRGB8(fromLinear:",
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
