#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Static PH-03 deterministic CPU truth checks for VoxeliaCore."""

from __future__ import annotations

import json
import re
import subprocess
import sys
from pathlib import Path
from typing import Any

import ph00_check


ROOT = Path(__file__).resolve().parents[1]
EXPECTED_GRAPH = {
    "VoxeliaSpatial": [],
    "VoxeliaCore": ["VoxeliaSpatial"],
    "VoxeliaStorage": ["VoxeliaCore"],
    "VoxeliaExecution": ["VoxeliaStorage"],
    "VoxeliaImaging": ["VoxeliaExecution", "VoxeliaStorage", "VoxeliaCore", "VoxeliaSpatial"],
    "VoxeliaCompression": ["VoxeliaCore"],
    "VoxeliaGeometry": ["VoxeliaCore", "VoxeliaSpatial"],
    "VoxeliaRendering": ["VoxeliaImaging", "VoxeliaGeometry"],
    "VoxeliaInteraction": ["VoxeliaRendering"],
    "VoxeliaCPU": ["VoxeliaImaging", "VoxeliaGeometry", "VoxeliaExecution", "VoxeliaCore", "VoxeliaSpatial"],
    "VoxeliaMetal": ["VoxeliaExecution", "VoxeliaRendering"],
    "VoxeliaPhotorealistic": ["VoxeliaCore", "VoxeliaRendering"],
}
ACTIVE_TARGETS = {
    "VoxeliaSpatial", "VoxeliaCore", "VoxeliaStorage", "VoxeliaImaging",
    "VoxeliaGeometry", "VoxeliaCPU",
}
ACTIVE_FILES = {
    "VoxeliaSpatial": {
        "AffineTransform3D.swift", "CartesianFrame3D.swift",
        "FiniteSpatialValues.swift", "SpatialContractError.swift",
    },
    "VoxeliaCore": {
        "CanonicalDigest.swift", "CheckedArithmetic.swift",
        "CoreContractError.swift", "VoxeliaRefusalRegistry.swift",
    },
    "VoxeliaStorage": {
        "ImmutableByteStorage.swift", "StorageContractError.swift",
        "StorageRefusalRegistry.swift",
    },
    "VoxeliaImaging": {
        "CalibrationAndGeometry.swift", "ImagingContractError.swift",
        "ImagingRefusalRegistry.swift", "NativeScalarVolume.swift", "VolumeLayout.swift",
    },
    "VoxeliaGeometry": {
        "FiniteRays.swift", "GeometryContractError.swift", "GeometryRefusalRegistry.swift",
    },
    "VoxeliaCPU": {
        "CPUContractError.swift", "CPURefusalRegistry.swift", "ReferenceCompositing.swift",
        "ReferenceImage.swift", "ReferenceTransferFunction.swift",
        "ReferenceVolumeRenderer.swift", "TrilinearVolumeSampler.swift",
    },
}
ALLOWED_IMPORTS = {
    "VoxeliaSpatial": set(),
    "VoxeliaCore": {"CryptoKit", "Foundation", "VoxeliaSpatial"},
    "VoxeliaStorage": {"VoxeliaCore"},
    "VoxeliaImaging": {"VoxeliaCore", "VoxeliaSpatial", "VoxeliaStorage"},
    "VoxeliaGeometry": {"VoxeliaCore", "VoxeliaSpatial"},
    "VoxeliaCPU": {"Foundation", "VoxeliaCore", "VoxeliaGeometry", "VoxeliaImaging", "VoxeliaSpatial"},
}
PH03_PUBLIC_NAMES = {
    "GeometryAxis", "GeometryContractError", "GeometryRefusalRegistry",
    "FiniteRaySegment3D", "ParallelRayBundle", "AxisAlignedBounds3D",
    "CPUContractError", "CPURefusalRegistry", "ContinuousVoxelIndex3D",
    "TrilinearVolumeSampler", "ReferenceRGBA", "ReferenceTransferControlPoint",
    "ReferenceTransferFunction", "ReferencePremultipliedRGBA",
    "ReferenceDisplayEncoding", "ReferenceImage", "ReferenceMarchPlan",
    "ReferenceVolumeRenderer",
}
EXPECTED_REQUIREMENTS = {f"REQ-CORE-PH03-{number:03d}" for number in range(1, 12)}
EXPECTED_TESTS = {f"PH03-T{number:03d}" for number in range(1, 25)}
EXPECTED_ENTRY_GATE = {
    "ph02ReleaseTrainId": "PH02-2026-08-27-imaging-volume-001",
    "acceptedRecordSha256": "b4af85f21611d581d9c3e144c41580c4c4eda3b5831a4e17c25651b03a0d559b",
    "sealedManifestSha256": "03142783f2e12454d84b8845cd267263a92c785cfe40fb67c81f76a0d5842afd",
    "canonicalReplaySha256": "a34ef1669a361dd63d77e1a2d56aafd24969fc941adf869774f4cef4156c858e",
    "coreCommit": "1b111e55d88d53882e21567375be10f046a39559",
}
EXPECTED_REFUSALS = {
    "VOX-GEO-001", "VOX-GEO-002", "VOX-GEO-003", "VOX-GEO-004", "VOX-GEO-005",
    *{f"VOX-CPU-{number:03d}" for number in range(1, 16)},
}
EXPECTED_IMPLEMENTATION_COMMIT = "91d1e7a02aa3bd22cfea1e2bc8918f788fc99ec1"
EXPECTED_IMPLEMENTATION_TREE = "43503c592db25080face82aa79ee7bd29fca5fb7"
EXPECTED_LOCAL_GATES = {"lint", "conformance", "build", "test", "platform-probes", "verify"}
EXPECTED_REUSE = {
    "REUSE-CORE-PH03-001": {
        "sourceCommit": "cbb8eaf2b866f75288c89c795dc871a17fa6b94e",
        "sourceBlobSha256": [
            "a8d31429538b860b63736579071dc2d90b9cbc52f24f8fe587f9927b9e8c85cb",
            "ea50ab127317f20b980f7b719656014bbb11cb7674282dbc84f9d8c98a9872ea",
            "5955a7787bc6b72872baa78e5c8e49527a9238588dbf9cf73e5af9bdf551db2c",
            "690a1ac02080893474a4358a036ed59e1c685be5714576e7699bd8f4200d313e",
            "bb2b6218b21194405b45bb5624ec6250514433fb273587b365ead8217620058d",
            "7260c317be8c1e4af656d66cc3fca2ddac1fb782a391bdb47c2fc3ad54760844",
        ],
    },
    "REUSE-CORE-PH03-002": {
        "sourceCommit": "bfeaf35e8d0a042753f38b5445f1b4f469530946",
        "sourceBlobSha256": [
            "21f3f8b5f3e9089505567f3c01eacad247e3efa3c2aee1c3c19d36bb609ddbb8",
            "90a66232df80bdc4e9e6ae73f96caa1070cffe1d994d07ca5988b08ee5d494e3",
            "86bf11137b8691dce4e3a95eb6ec9931518317a88a58f5534ad0dc86bcc3cbf8",
            "4729fbbadab673fa32aa0a78105a184e77c3e4e0668304e43d9f15b32b5c2c97",
            "e27a0c79ec704ff4e72960e8cbc637f8da1a739415655b608316439d30d5aebc",
        ],
    },
}
IMPORT_PATTERN = re.compile(r"(?m)^\s*import\s+([A-Za-z_][A-Za-z0-9_]*)")
PUBLIC_NAME_PATTERN = re.compile(
    r"(?m)^public\s+(?:struct|enum|class|actor|protocol|typealias)\s+([A-Za-z_][A-Za-z0-9_]*)"
)
PROHIBITED_SOURCE_TERM = re.compile(
    r"\b(?:DICOM|Medical|Patient|Anatomical|PACS|VTK|OneRenderV2?|OneVoxeliaRender|"
    r"SwiftUI|UIKit|AppKit|Validation)\b",
    re.IGNORECASE,
)


def load_json(relative: str) -> Any:
    return json.loads((ROOT / relative).read_text(encoding="utf-8"))


def exact_identifier_errors(actual: list[str], expected: set[str], label: str) -> list[str]:
    errors: list[str] = []
    if len(actual) != len(set(actual)):
        errors.append(f"{label} identifiers are duplicated")
    if set(actual) != expected:
        errors.append(f"{label} identifiers differ: expected {sorted(expected)}, found {sorted(actual)}")
    return errors


def dependency_name(entry: Any) -> str:
    if isinstance(entry, str):
        return entry
    if isinstance(entry, dict):
        for key in ("byName", "target", "product"):
            if key in entry:
                value = entry[key]
                if isinstance(value, list) and value:
                    return str(value[0])
                if isinstance(value, dict):
                    return str(value.get("name", value))
                return str(value)
    return repr(entry)


def graph_policy_errors(graph: dict[str, list[str]]) -> list[str]:
    errors: list[str] = []
    if set(graph) != set(EXPECTED_GRAPH):
        errors.append("PH03-T022 production target set differs")
    for target in sorted(set(graph) | set(EXPECTED_GRAPH)):
        if sorted(graph.get(target, [])) != sorted(EXPECTED_GRAPH.get(target, [])):
            errors.append(f"PH03-T022 target {target} dependencies differ")
    return errors


def manifest_errors(root: Path) -> list[str]:
    errors: list[str] = []
    text = (root / "Package.swift").read_text(encoding="utf-8")
    if not text.startswith("// swift-tools-version: 6.2\n"):
        errors.append("Package.swift must declare swift-tools-version 6.2")
    if "swiftLanguageModes: [.v6]" not in text or text.count(".strictMemorySafety()") != 13:
        errors.append("Swift 6 strict memory safety declarations differ")
    if ".package(" in text or "url:" in text or "dependencies: []" not in text:
        errors.append("PH03-T022 external package dependency found")
    completed = subprocess.run(
        ["swift", "package", "dump-package"], cwd=root,
        text=True, capture_output=True, check=False,
    )
    if completed.returncode != 0:
        return errors + [f"swift package dump-package failed: {completed.stderr.strip()}"]
    package = json.loads(completed.stdout)
    if package.get("dependencies"):
        errors.append("PH03-T022 resolved dependencies are not empty")
    graph: dict[str, list[str]] = {}
    tests: dict[str, list[str]] = {}
    for target in package.get("targets", []):
        dependencies = [dependency_name(item) for item in target.get("dependencies", [])]
        if target.get("type") == "test":
            tests[str(target.get("name"))] = dependencies
        else:
            graph[str(target.get("name"))] = dependencies
    errors.extend(graph_policy_errors(graph))
    if tests != {"VoxeliaCoreFoundationTests": list(EXPECTED_GRAPH)}:
        errors.append("local test target dependency map differs")
    platforms = {
        str(row.get("platformName", "")).lower(): str(row.get("version", ""))
        for row in package.get("platforms", [])
    }
    errors.extend(ph00_check.platform_policy_errors(platforms, arm64_required=True))
    return errors


def source_errors(root: Path) -> list[str]:
    errors: list[str] = []
    ph03_names: set[str] = set()
    unsafe_locations: list[str] = []
    for target in sorted(EXPECTED_GRAPH):
        directory = root / "Sources" / target
        paths = sorted(directory.rglob("*.swift"))
        files = {str(path.relative_to(directory)) for path in paths}
        expected = ACTIVE_FILES.get(target, {"PH00Marker.swift"})
        if files != expected:
            errors.append(f"{target} source files differ: expected {sorted(expected)}, found {sorted(files)}")
        for path in paths:
            text = path.read_text(encoding="utf-8")
            relative = str(path.relative_to(root))
            if not text.startswith("// SPDX-License-Identifier: MIT\n"):
                errors.append(f"{relative}: missing MIT SPDX identifier")
            if "#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))" not in text:
                errors.append(f"{relative}: missing Apple OS guard")
            if "#if !arch(arm64)" not in text:
                errors.append(f"{relative}: missing ARM64 guard")
            if target not in ACTIVE_TARGETS:
                if ph00_check.PUBLIC_DECLARATION_PATTERN.search(text):
                    errors.append(f"{relative}: deferred scaffold publishes an API")
                continue
            imports = set(IMPORT_PATTERN.findall(text))
            unexpected = imports - ALLOWED_IMPORTS[target]
            if unexpected:
                errors.append(f"{relative}: imports outside PH-03 allowlist: {sorted(unexpected)}")
            if re.search(r"\btry\s*!|\bfatalError\s*\(|\bpreconditionFailure\s*\(", text):
                errors.append(f"{relative}: prohibited trapping operation")
            if target in {"VoxeliaGeometry", "VoxeliaCPU"}:
                ph03_names.update(PUBLIC_NAME_PATTERN.findall(text))
                if PROHIBITED_SOURCE_TERM.search(text):
                    errors.append(f"{relative}: contains prohibited domain or legacy identity")
            if re.search(r"\b(?:unsafe|Unsafe[A-Za-z0-9_]*|withUnsafe[A-Za-z0-9_]*)\b", text):
                unsafe_locations.append(relative)
    if ph03_names != PH03_PUBLIC_NAMES:
        errors.append(f"PH-03 public type set differs: expected {sorted(PH03_PUBLIC_NAMES)}, found {sorted(ph03_names)}")
    expected_unsafe = ["Sources/VoxeliaStorage/ImmutableByteStorage.swift"]
    if unsafe_locations != expected_unsafe:
        errors.append(f"unsafe boundary differs: expected {expected_unsafe}, found {unsafe_locations}")
    if list((root / "Sources").rglob("*.metal")):
        errors.append("PH-03 must not contain Metal shader source")
    return errors


def registry_errors(root: Path) -> list[str]:
    errors: list[str] = []
    requirements = load_json("Governance/PH03_REQUIREMENTS.json")
    requirement_ids = [str(row.get("id", "")) for row in requirements.get("requirements", [])]
    errors.extend(exact_identifier_errors(requirement_ids, EXPECTED_REQUIREMENTS, "PH-03 requirement"))
    entry = requirements.get("entryGate", {})
    for key, value in EXPECTED_ENTRY_GATE.items():
        if entry.get(key) != value:
            errors.append(f"PH-03 entry gate {key} differs")
    if entry.get("status") != "verified":
        errors.append("PH-03 entry gate is not verified")
    trace = load_json("Governance/PH03_TRACEABILITY.json")
    test_rows = trace.get("tests", [])
    test_ids = [str(row.get("id", "")) for row in test_rows]
    errors.extend(exact_identifier_errors(test_ids, EXPECTED_TESTS, "PH-03 test"))
    if {str(row.get("requirement", "")) for row in test_rows} != EXPECTED_REQUIREMENTS:
        errors.append("PH-03 traceability does not cover every requirement")
    refusal = load_json("Governance/PH03_REFUSAL_REGISTRY.json")
    entries = refusal.get("entries", [])
    codes = [str(row.get("code", "")) for row in entries]
    errors.extend(exact_identifier_errors(codes, EXPECTED_REFUSALS, "PH-03 refusal"))
    if refusal.get("legacyCodeReused") is not False or refusal.get("reflectionUsed") is not False:
        errors.append("PH-03 refusal registry freshness claim differs")
    source_codes: set[str] = set()
    for relative, prefix in [
        ("Sources/VoxeliaGeometry/GeometryRefusalRegistry.swift", "VOX-GEO-"),
        ("Sources/VoxeliaCPU/CPURefusalRegistry.swift", "VOX-CPU-"),
    ]:
        text = (root / relative).read_text(encoding="utf-8")
        source_codes.update(prefix + suffix for suffix in re.findall(r'row\("(\d{3})"', text))
    if source_codes != EXPECTED_REFUSALS:
        errors.append("source refusal codes differ from governance")
    reuse = load_json("Governance/REUSE_LEDGER.json")
    rows = {str(row.get("id")): row for row in reuse.get("entries", [])}
    if reuse.get("sourceCopied") is not False:
        errors.append("reuse ledger claims source copying")
    for identifier, expected in EXPECTED_REUSE.items():
        row = rows.get(identifier)
        if row is None:
            errors.append(f"missing reuse adjudication {identifier}")
            continue
        if row.get("sourceCopied") is not False:
            errors.append(f"{identifier} sourceCopied differs")
        for key, value in expected.items():
            if row.get(key) != value:
                errors.append(f"{identifier} {key} differs")
    governance = load_json("Governance/PH03_GOVERNANCE.json")
    if governance.get("phase") != "PH-03" or governance.get("acceptanceClaim") is not False:
        errors.append("PH-03 governance phase or acceptance claim differs")
    base = governance.get("baseAcceptedState", {})
    if base.get("commit") != EXPECTED_ENTRY_GATE["coreCommit"] or base.get("status") != "verified":
        errors.append("PH-03 accepted base differs")
    if governance.get("implementationCommit") != EXPECTED_IMPLEMENTATION_COMMIT:
        errors.append("PH-03 governance implementation commit differs")
    qualification = load_json("Governance/PH03_LOCAL_QUALIFICATION.json")
    if qualification.get("implementationCommit") != EXPECTED_IMPLEMENTATION_COMMIT:
        errors.append("PH-03 local qualification implementation commit differs")
    if qualification.get("implementationTree") != EXPECTED_IMPLEMENTATION_TREE:
        errors.append("PH-03 local qualification implementation tree differs")
    gate_rows = qualification.get("gates", [])
    if {str(row.get("name")) for row in gate_rows} != EXPECTED_LOCAL_GATES:
        errors.append("PH-03 local qualification gate set differs")
    if any(row.get("result") != "passed" for row in gate_rows):
        errors.append("PH-03 local qualification contains a failed gate")
    if qualification.get("sourceStateClean") is not True or qualification.get("acceptanceClaim") is not False:
        errors.append("PH-03 local qualification truth claim differs")
    allowlist = load_json("Governance/DEPENDENCY_ALLOWLIST.json")
    if allowlist.get("phase") != "PH-03" or allowlist.get("externalPackages") != []:
        errors.append("PH-03 dependency allowlist differs")
    errors.extend(graph_policy_errors(allowlist.get("productionTargets", {})))
    ownership = load_json("Governance/API_OWNERSHIP.json")
    ph03_owned = {
        name for row in ownership.get("candidateContracts", [])
        if row.get("implementationPhase") == "PH-03" and row.get("implemented") is True
        for name in row.get("publicTypes", [])
    }
    if ownership.get("phase") != "PH-03" or ph03_owned != PH03_PUBLIC_NAMES:
        errors.append("PH-03 API ownership differs")
    controlled = load_json("Docs/CONTROLLED_INPUT.json")
    if controlled.get("phase") != "PH-03" or controlled.get("ph02EntryGate", {}).get("status") != "verified":
        errors.append("controlled input does not bind accepted PH-02")
    disposition = load_json("Governance/RENDERER_KNOWLEDGE_DISPOSITION.json")
    if disposition.get("phase") != "PH-03" or disposition.get("implementationAuthorised") is not True:
        errors.append("knowledge disposition does not authorise PH-03")
    return errors


def conformance_errors(root: Path) -> list[str]:
    errors = ph00_check.lint_errors(root)
    errors.extend(manifest_errors(root))
    errors.extend(source_errors(root))
    errors.extend(registry_errors(root))
    agent_paths = sorted(str(path.relative_to(root)) for path in root.rglob("AGENTS.md"))
    errors.extend(ph00_check.agent_instruction_errors(agent_paths))
    sensitive: dict[str, str] = {}
    for directory in ("Sources", "Tests"):
        for path in (root / directory).rglob("*"):
            if path.is_file():
                try:
                    sensitive[str(path.relative_to(root))] = path.read_text(encoding="utf-8")
                except UnicodeDecodeError:
                    sensitive[str(path.relative_to(root))] = ""
    errors.extend(ph00_check.sensitive_fixture_errors(sensitive))
    return errors


def main() -> int:
    mode = sys.argv[1] if len(sys.argv) > 1 else "conformance"
    errors = ph00_check.lint_errors(ROOT) if mode == "lint" else conformance_errors(ROOT)
    if mode not in {"lint", "conformance"}:
        print(f"unknown mode: {mode}", file=sys.stderr)
        return 2
    print(json.dumps({
        "schemaVersion": "1.0.0",
        "recordType": "ph03_static_check",
        "repository": "Raster-Lab/VoxeliaCore",
        "check": mode,
        "result": "passed" if not errors else "failed",
        "errorCount": len(errors),
    }, sort_keys=True))
    for error in errors:
        print(error, file=sys.stderr)
    return 0 if not errors else 1


if __name__ == "__main__":
    raise SystemExit(main())
