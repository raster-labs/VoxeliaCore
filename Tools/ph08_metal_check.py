#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Static PH-08 Metal execution checks for VoxeliaCore."""

from __future__ import annotations

import hashlib
import json
import re
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parents[1]
SOURCE_SHA256 = "8c1fca0742aa6b233c2e2f81ae78839f8476121ba30ebf0b9d6d8922d94ea7b4"
IMPLEMENTATION_COMMIT = "fdb50e713987d5cec3d465cf0dd3b31278cd9295"
IMPLEMENTATION_TREE = "eeaa1359d5898b9c940c97964e1a6e2294f19e19"
ARTIFACTS = {
    "macos": ("air64-apple-macos15.0", "388be3d92200962e7c6cad95a18e44a208845cdf647faf4ac915878f4c06b08c"),
    "ios": ("air64-apple-ios18.0", "90123f2a4be6af128a1b1c5adf72ecc8ece22ed08ab71f4b5a514c61dde2c4e8"),
    "tvos": ("air64-apple-tvos18.0", "6bca32a1e34fa6a8cf6347964473c2019404bf388762ae14715b7cf8bc00f9e3"),
    "visionos": ("air64-apple-xros2.0", "6d9fff08770e928c21fbe01139389ae1612828f190ec933e26e05b071e87e152"),
}
PUBLIC_TYPES = {
    "MetalContractError", "MetalRefusalRegistry", "MetalShaderArtifactManifest",
    "MetalShaderAuthority", "MetalExecutionObservation", "MetalVolumeExecutor",
}
PRODUCTION_TARGETS = {
    "VoxeliaSpatial": [],
    "VoxeliaCore": ["VoxeliaSpatial"],
    "VoxeliaStorage": ["VoxeliaCore"],
    "VoxeliaExecution": ["VoxeliaStorage", "VoxeliaCore"],
    "VoxeliaImaging": ["VoxeliaExecution", "VoxeliaStorage", "VoxeliaCore", "VoxeliaSpatial"],
    "VoxeliaCompression": ["VoxeliaCore"],
    "VoxeliaGeometry": ["VoxeliaCore", "VoxeliaSpatial"],
    "VoxeliaRendering": ["VoxeliaImaging", "VoxeliaGeometry", "VoxeliaStorage", "VoxeliaCore", "VoxeliaSpatial", "VoxeliaExecution"],
    "VoxeliaInteraction": ["VoxeliaRendering"],
    "VoxeliaCPU": ["VoxeliaImaging", "VoxeliaGeometry", "VoxeliaExecution", "VoxeliaCore", "VoxeliaSpatial"],
    "VoxeliaMetal": ["VoxeliaCore", "VoxeliaStorage", "VoxeliaExecution", "VoxeliaImaging", "VoxeliaRendering", "VoxeliaSpatial"],
    "VoxeliaPhotorealistic": ["VoxeliaCore", "VoxeliaRendering"],
}
EXPECTED_REQUIREMENTS = {f"REQ-CORE-PH08M-{number:03d}" for number in range(1, 9)}
EXPECTED_TESTS = {f"PH08M-T{number:03d}" for number in range(1, 11)}
EXPECTED_REFUSALS = {f"VOX-MTL-{number:03d}" for number in range(1, 16)}
PUBLIC_PATTERN = re.compile(
    r"(?m)^public\s+(?:struct|enum|class|actor|protocol|typealias)\s+([A-Za-z_][A-Za-z0-9_]*)"
)


def load_json(relative: str) -> Any:
    return json.loads((ROOT / relative).read_text(encoding="utf-8"))


def sha256(item: Path) -> str:
    return hashlib.sha256(item.read_bytes()).hexdigest()


def conformance_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    source = root / "Shaders/VoxeliaVolume.metal"
    if not source.is_file() or sha256(source) != SOURCE_SHA256:
        errors.append("PH-08 Metal shader source digest differs")
    else:
        shader = source.read_text(encoding="utf-8")
        for fragment in (
            "index < float3(-0.5f)", "upper + float3(0.5f)", "trilinear(",
            "classify(", "pow(1.0f - classified.w", "accumulated.xyz +=",
            "kernel void voxeliaVolumeRaycast",
        ):
            if fragment not in shader:
                errors.append(f"PH-08 Metal shader is missing governed semantic: {fragment}")
    resources = root / "Sources/VoxeliaMetal/Resources/Metal"
    for platform, (target, digest) in ARTIFACTS.items():
        library = resources / f"VoxeliaVolume-{platform}.metallib"
        manifest_path = resources / f"VoxeliaVolume-{platform}.manifest.json"
        if not library.is_file() or sha256(library) != digest:
            errors.append(f"PH-08 {platform} metallib digest differs")
        if not manifest_path.is_file():
            errors.append(f"PH-08 {platform} metallib manifest is absent")
            continue
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        expected = {
            "schemaVersion": "1.0.0",
            "sourceSha256": SOURCE_SHA256,
            "metallibSha256": digest,
            "compiler": "Apple metal 32023.864 (Metal Toolchain 17C7003j)",
            "target": target,
            "entryPoints": ["voxeliaVolumeRaycast"],
        }
        if manifest != expected:
            errors.append(f"PH-08 {platform} metallib manifest differs")
    swift_sources = sorted((root / "Sources/VoxeliaMetal").glob("*.swift"))
    public_types: set[str] = set()
    for item in swift_sources:
        text = item.read_text(encoding="utf-8")
        if not text.startswith("// SPDX-License-Identifier: MIT\n"):
            errors.append(f"{item.name}: missing MIT SPDX identifier")
        if "#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))" not in text:
            errors.append(f"{item.name}: missing Apple OS guard")
        if "#if !arch(arm64)" not in text:
            errors.append(f"{item.name}: missing ARM64 guard")
        if re.search(r"\b(?:try\s*!|fatalError\s*\(|preconditionFailure\s*\()|(?:&\+|&-|&\*)", text):
            errors.append(f"{item.name}: contains trapping or wrapping operation")
        public_types.update(PUBLIC_PATTERN.findall(text))
    if public_types != PUBLIC_TYPES:
        errors.append("PH-08 Metal public type set differs")
    combined = "\n".join(item.read_text(encoding="utf-8") for item in swift_sources)
    for prohibited in ("makeLibrary(source:", "compileOptions", "performanceVerdict", "DeviceProvenance"):
        if prohibited in combined:
            errors.append(f"PH-08 Metal source contains prohibited construct: {prohibited}")
    for required in (
        "MetalShaderAuthority.stagedArtifact()", "BoundedResourceLedger",
        "heapBufferSizeAndAlign", "actualAllocatedBytes", "try? await ledger.release(permit)",
        "unsupportedOutputProfile", "unsupportedOutputIntent", "Task.checkCancellation()",
    ):
        if required not in combined:
            errors.append(f"PH-08 Metal source is missing governed contract: {required}")
    if list((root / "Sources").rglob("*.metal")):
        errors.append("Metal shader source must remain outside the runtime resource bundle")
    package = (root / "Package.swift").read_text(encoding="utf-8")
    if 'resources: [.copy("Resources/Metal")]' not in package:
        errors.append("VoxeliaMetal does not copy its governed artifact directory")
    allowlist = load_json("Governance/DEPENDENCY_ALLOWLIST.json")
    if allowlist.get("productionTargets") != PRODUCTION_TARGETS:
        errors.append("PH-08 Metal production dependency graph differs")
    refusal_source = (root / "Sources/VoxeliaMetal/MetalRefusalRegistry.swift").read_text(encoding="utf-8")
    refusal_codes = {"VOX-MTL-" + value for value in re.findall(r'row\("(\d{3})"', refusal_source)}
    if refusal_codes != EXPECTED_REFUSALS:
        errors.append("PH-08 Metal refusal registry differs")
    requirements = load_json("Governance/PH08_METAL_REQUIREMENTS.json")
    requirement_ids = {str(row.get("id")) for row in requirements.get("requirements", [])}
    if requirement_ids != EXPECTED_REQUIREMENTS:
        errors.append("PH-08 Metal requirement register differs")
    traceability = load_json("Governance/PH08_METAL_TRACEABILITY.json")
    tests = traceability.get("tests", [])
    if {str(row.get("id")) for row in tests} != EXPECTED_TESTS:
        errors.append("PH-08 Metal traceability test set differs")
    if {str(row.get("requirement")) for row in tests} != EXPECTED_REQUIREMENTS:
        errors.append("PH-08 Metal traceability coverage differs")
    governance = load_json("Governance/PH08_METAL_GOVERNANCE.json")
    if governance.get("implementationCommit") != IMPLEMENTATION_COMMIT:
        errors.append("PH-08 Metal governance implementation commit differs")
    if governance.get("implementationTree") != IMPLEMENTATION_TREE:
        errors.append("PH-08 Metal governance implementation tree differs")
    if governance.get("acceptanceClaim") is not False:
        errors.append("PH-08 Metal governance makes an acceptance claim")
    if governance.get("runtimeShaderCompilationPermitted") is not False:
        errors.append("PH-08 Metal governance permits runtime shader compilation")
    if governance.get("corePublishesPerformanceVerdict") is not False:
        errors.append("PH-08 Metal governance permits a Core performance verdict")
    qualification = load_json("Governance/PH08_METAL_LOCAL_QUALIFICATION.json")
    if qualification.get("implementationCommit") != IMPLEMENTATION_COMMIT:
        errors.append("PH-08 Metal qualification implementation commit differs")
    if qualification.get("implementationTree") != IMPLEMENTATION_TREE:
        errors.append("PH-08 Metal qualification implementation tree differs")
    if qualification.get("acceptanceClaim") is not False:
        errors.append("PH-08 Metal qualification makes an acceptance claim")
    gates = qualification.get("gates", [])
    if {str(row.get("name")) for row in gates} != {
        "lint", "conformance", "build", "test", "platform-probes", "verify",
    } or any(row.get("result") != "passed" for row in gates):
        errors.append("PH-08 Metal local qualification gate set differs")
    if qualification.get("actualDevicePerformanceVerdict") != "not_evaluated_validation_owned":
        errors.append("PH-08 Metal local qualification publishes a performance verdict")
    reuse = {str(row.get("id")): row for row in load_json("Governance/REUSE_LEDGER.json").get("entries", [])}
    reuse_row = reuse.get("REUSE-CORE-PH08-METAL-001")
    if reuse_row is None or reuse_row.get("sourceCopied") is not False:
        errors.append("PH-08 Metal controlled reuse row is absent or permits source copy")
    test_source = (root / "Tests/VoxeliaCoreFoundationTests/PH08MetalDeviceTests.swift").read_text(encoding="utf-8")
    for fragment in (
        "maximumError <= 0.000_01", "for cycle in 0..<100",
        "accountedResourceBytes >= observation.actualAllocatedBytes",
        "snapshot.activeReservationCount == 0", "snapshot.residentBytes == 0",
    ):
        if fragment not in test_source:
            errors.append(f"PH-08 Metal device test is missing governed witness: {fragment}")
    return errors
