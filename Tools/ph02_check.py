#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Static PH-02 storage and imaging volume contract checks for VoxeliaCore."""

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
    "VoxeliaCPU": ["VoxeliaImaging", "VoxeliaGeometry", "VoxeliaExecution"],
    "VoxeliaMetal": ["VoxeliaExecution", "VoxeliaRendering"],
    "VoxeliaPhotorealistic": ["VoxeliaCore", "VoxeliaRendering"],
}
ACTIVE_TARGETS = {"VoxeliaSpatial", "VoxeliaCore", "VoxeliaStorage", "VoxeliaImaging"}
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
        "ImagingRefusalRegistry.swift", "NativeScalarVolume.swift",
        "VolumeLayout.swift",
    },
}
ALLOWED_IMPORTS = {
    "VoxeliaSpatial": set(),
    "VoxeliaCore": {"CryptoKit", "Foundation", "VoxeliaSpatial"},
    "VoxeliaStorage": {"VoxeliaCore"},
    "VoxeliaImaging": {"VoxeliaCore", "VoxeliaSpatial", "VoxeliaStorage"},
}
REQUIRED_PUBLIC_NAMES = {
    "FinitePoint3D", "FiniteVector3D", "UnitVector3D", "AffineTransform3D",
    "CartesianFrame3D", "SpatialField", "FrameHandedness", "SpatialContractError",
    "VoxeliaDigest", "VoxeliaDigestDomain", "CanonicalDigestEncoder",
    "VoxeliaOpaqueIdentity", "VoxeliaCheckedArithmetic", "CoreContractError",
    "VoxeliaRefusalSeverity", "VoxeliaRefusalIdentity", "VoxeliaRefusalRegistry",
    "StorageContractError", "ByteStorageBudget", "ImmutableByteStorage",
    "StorageRefusalRegistry", "VolumeAxis", "VolumeArithmeticField",
    "ImagingContractError", "VolumeDimensions", "NativeScalarEncoding",
    "VoxelByteOrder", "VolumeComponentInterpretation", "VolumeComponentMetadata",
    "SignificantBitLayout", "ContiguousVolumeLayout", "LinearCalibration",
    "ScalarPolarity", "VoxelSpacing3D", "VoxelCenterGeometry", "NativeScalarVolume",
    "ImagingRefusalRegistry",
}
EXPECTED_REQUIREMENTS = {f"REQ-CORE-PH02-{number:03d}" for number in range(1, 12)}
EXPECTED_TESTS = {f"PH02-T{number:03d}" for number in range(1, 22)}
EXPECTED_ENTRY_GATE = {
    "ph01ReleaseTrainId": "PH01-2026-08-27-core-values-001",
    "acceptedRecordSha256": "27b5863b67cf44acdff038e74b381365e2a4223a9ab02868302e93dc54d570ce",
    "sealedManifestSha256": "68af052dbd87e2bc22a87fe340c354a453e78e54ccf445429e7fca139b6b1e72",
}
EXPECTED_IMPLEMENTATION_COMMIT = "237044dc4bc9d7b325dc1dd218cd8b6f536bb8d6"
EXPECTED_IMPLEMENTATION_TREE = "49edcc686507f83768c8d9a0ab5e641a4c802a84"
EXPECTED_LOCAL_GATES = {"lint", "conformance", "build", "test", "platform-probes", "verify"}
EXPECTED_REUSE = {
    "REUSE-CORE-PH02-001": {
        "sourceCommit": "cbb8eaf2b866f75288c89c795dc871a17fa6b94e",
        "sourceBlobSha256": [
            "bd12595cc44bdef0a82c05448d7b893540f29c9a3acc6a2721daa4fbd2c92231",
            "80df65be90dc26aaa6fea3e571e367c52b2a943a199e4bd48e135430dae9b608",
            "9ff498ebc067529a0d985790f95b0011440b9500ab7ab52b415c1a1cff4a3d44",
        ],
    },
    "REUSE-CORE-PH02-002": {
        "sourceCommit": "bfeaf35e8d0a042753f38b5445f1b4f469530946",
        "sourceBlobSha256": [
            "ee9ac2c3da50c694d59d707ea4eebe64671e2868557e3e6a10a2433f40bbd2c1",
            "9931f0a12c6fedadff0f9ad6a6a7014e8846c74783e35705b863e4000f5c727f",
            "bfc7f93b5495000847897dec7cf1b94635df951fd5d38100105ded263648e904",
        ],
    },
}
EXPECTED_REFUSALS = {
    "VOX-STO-001": ("StorageContractError", "invalidBudget", "operational"),
    "VOX-STO-002": ("StorageContractError", "budgetExceeded", "operational"),
    "VOX-STO-003": ("StorageContractError", "indexOutOfBounds", "operational"),
    "VOX-IMG-001": ("ImagingContractError", "invalidDimension", "operational"),
    "VOX-IMG-002": ("ImagingContractError", "invalidComponentCount", "operational"),
    "VOX-IMG-003": ("ImagingContractError", "arithmeticOverflow", "operational"),
    "VOX-IMG-004": ("ImagingContractError", "invalidSignificantBits", "safety"),
    "VOX-IMG-005": ("ImagingContractError", "significantBitsAllocatedMismatch", "safety"),
    "VOX-IMG-006": ("ImagingContractError", "nonFiniteCalibration", "safety"),
    "VOX-IMG-007": ("ImagingContractError", "zeroCalibrationSlope", "safety"),
    "VOX-IMG-008": ("ImagingContractError", "nonFiniteCalibratedValue", "safety"),
    "VOX-IMG-009": ("ImagingContractError", "nonPositiveSpacing", "safety"),
    "VOX-IMG-010": ("ImagingContractError", "geometryDimensionMismatch", "safety"),
    "VOX-IMG-011": ("ImagingContractError", "storageByteCountMismatch", "safety"),
    "VOX-IMG-012": ("ImagingContractError", "indexOutOfBounds", "operational"),
}
IMPORT_PATTERN = re.compile(r"(?m)^\s*import\s+([A-Za-z_][A-Za-z0-9_]*)")
PUBLIC_NAME_PATTERN = re.compile(
    r"(?m)^public\s+(?:struct|enum|class|actor|protocol|typealias)\s+([A-Za-z_][A-Za-z0-9_]*)"
)
PROHIBITED_SOURCE_TERM = re.compile(
    r"\b(?:DICOM|Medical|Patient|Anatomical|PACS|VTK|OneRenderV2?|OneVoxeliaRender|"
    r"SwiftUI|UIKit|AppKit|renderer|legacy|Validation)\b",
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
    if not isinstance(entry, dict):
        return repr(entry)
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
        errors.append("PH02-T014 production target set differs")
    for target in sorted(set(graph) | set(EXPECTED_GRAPH)):
        actual = sorted(graph.get(target, []))
        expected = sorted(EXPECTED_GRAPH.get(target, []))
        if actual != expected:
            errors.append(
                f"PH02-T014 target {target} dependencies differ: expected {expected}, found {actual}"
            )
    return errors


def manifest_errors(root: Path) -> list[str]:
    errors: list[str] = []
    text = (root / "Package.swift").read_text(encoding="utf-8")
    if not text.startswith("// swift-tools-version: 6.2\n"):
        errors.append("Package.swift must declare swift-tools-version 6.2")
    if "swiftLanguageModes: [.v6]" not in text or text.count(".strictMemorySafety()") != 13:
        errors.append("Swift 6 strict memory safety declarations differ")
    if ".package(" in text or "url:" in text or "dependencies: []" not in text:
        errors.append("PH02-T014 external package dependency declaration found")
    completed = subprocess.run(
        ["swift", "package", "dump-package"], cwd=root,
        text=True, capture_output=True, check=False,
    )
    if completed.returncode != 0:
        return errors + [f"swift package dump-package failed: {completed.stderr.strip()}"]
    package = json.loads(completed.stdout)
    if package.get("dependencies"):
        errors.append("PH02-T014 resolved external dependencies are not empty")
    products = {row.get("name"): list(row.get("targets", [])) for row in package.get("products", [])}
    expected_products = {name: [name] for name in EXPECTED_GRAPH}
    if products != expected_products:
        errors.append("PH02-T014 product map differs")
    graph: dict[str, list[str]] = {}
    test_targets: dict[str, list[str]] = {}
    for target in package.get("targets", []):
        dependencies = [dependency_name(item) for item in target.get("dependencies", [])]
        if target.get("type") == "test":
            test_targets[str(target.get("name"))] = dependencies
        else:
            graph[str(target.get("name"))] = dependencies
    errors.extend(graph_policy_errors(graph))
    if test_targets != {"VoxeliaCoreFoundationTests": list(EXPECTED_GRAPH)}:
        errors.append("local test target dependency map differs")
    platforms = {
        str(row.get("platformName", "")).lower(): str(row.get("version", ""))
        for row in package.get("platforms", [])
    }
    errors.extend(ph00_check.platform_policy_errors(platforms, arm64_required=True))
    return errors


def source_errors(root: Path) -> list[str]:
    errors: list[str] = []
    names: set[str] = set()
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
                errors.append(f"{relative}: imports outside PH-02 allowlist: {sorted(unexpected)}")
            if re.search(r"\btry\s*!|\bfatalError\s*\(|\bpreconditionFailure\s*\(", text):
                errors.append(f"{relative}: prohibited trapping operation")
            if PROHIBITED_SOURCE_TERM.search(text):
                errors.append(f"{relative}: contains domain or renderer identity outside PH-02")
            names.update(PUBLIC_NAME_PATTERN.findall(text))
            if re.search(r"\b(?:unsafe|Unsafe[A-Za-z0-9_]*|withUnsafe[A-Za-z0-9_]*)\b", text):
                unsafe_locations.append(relative)
    if names != REQUIRED_PUBLIC_NAMES:
        errors.append(
            f"PH-02 public type set differs: expected {sorted(REQUIRED_PUBLIC_NAMES)}, found {sorted(names)}"
        )
    expected_unsafe = ["Sources/VoxeliaStorage/ImmutableByteStorage.swift"]
    if unsafe_locations != expected_unsafe:
        errors.append(f"unsafe source boundary differs: expected {expected_unsafe}, found {unsafe_locations}")
    storage = (root / expected_unsafe[0]).read_text(encoding="utf-8")
    for token in ("@unsafe", "public borrowing func withUnsafeBytes", "try unsafe ownedBytes.withUnsafeBufferPointer"):
        if token not in storage:
            errors.append(f"audited storage boundary lacks {token}")
    if list((root / "Sources").rglob("*.metal")):
        errors.append("PH-02 must not contain Metal shader source")
    return errors


def registry_errors(root: Path) -> list[str]:
    errors: list[str] = []
    requirements = load_json("Governance/PH02_REQUIREMENTS.json")
    requirement_rows = requirements.get("requirements", [])
    requirement_ids = [str(row.get("id", "")) for row in requirement_rows]
    errors.extend(exact_identifier_errors(requirement_ids, EXPECTED_REQUIREMENTS, "PH-02 requirement"))
    entry = requirements.get("entryGate", {})
    for key, value in EXPECTED_ENTRY_GATE.items():
        if entry.get(key) != value:
            errors.append(f"PH-02 entry gate {key} differs")
    if entry.get("status") != "verified":
        errors.append("PH-02 entry gate is not verified")
    trace = load_json("Governance/PH02_TRACEABILITY.json")
    test_rows = trace.get("tests", [])
    test_ids = [str(row.get("id", "")) for row in test_rows]
    errors.extend(exact_identifier_errors(test_ids, EXPECTED_TESTS, "PH-02 test"))
    if {str(row.get("requirement", "")) for row in test_rows} != EXPECTED_REQUIREMENTS:
        errors.append("PH-02 traceability does not cover every requirement")
    registry = load_json("Governance/PH02_REFUSAL_REGISTRY.json")
    entries = registry.get("entries", [])
    actual = {
        str(row.get("code")): (str(row.get("type")), str(row.get("case")), str(row.get("severity")))
        for row in entries
    }
    if len(actual) != len(entries) or actual != EXPECTED_REFUSALS:
        errors.append("PH-02 refusal registry differs from its exact allocation")
    storage_source = (root / "Sources/VoxeliaStorage/StorageRefusalRegistry.swift").read_text(
        encoding="utf-8"
    )
    imaging_source = (root / "Sources/VoxeliaImaging/ImagingRefusalRegistry.swift").read_text(
        encoding="utf-8"
    )
    source_codes = set(re.findall(r'"(VOX-STO-\d{3})"', storage_source))
    source_codes.update(
        f"VOX-IMG-{suffix}" for suffix in re.findall(r'row\("(\d{3})"', imaging_source)
    )
    if source_codes != set(EXPECTED_REFUSALS):
        errors.append("source refusal codes differ from governance")
    if registry.get("legacyCodeReused") is not False or registry.get("reflectionUsed") is not False:
        errors.append("PH-02 refusal registry must prove fresh codes and no reflection")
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
            errors.append(f"{identifier} does not record sourceCopied false")
        for key, value in expected.items():
            if row.get(key) != value:
                errors.append(f"{identifier} {key} differs")
    governance = load_json("Governance/PH02_GOVERNANCE.json")
    if governance.get("phase") != "PH-02" or governance.get("acceptanceClaim") is not False:
        errors.append("PH-02 governance phase or acceptance claim differs")
    base = governance.get("baseAcceptedState", {})
    if base.get("commit") != "54a8d6885d01383d84bb282c149753fe27e135a9" or base.get("status") != "verified":
        errors.append("PH-02 accepted base state differs")
    if governance.get("implementationCommit") != EXPECTED_IMPLEMENTATION_COMMIT:
        errors.append("PH-02 governance implementation commit differs")
    qualification = load_json("Governance/PH02_LOCAL_QUALIFICATION.json")
    if qualification.get("implementationCommit") != EXPECTED_IMPLEMENTATION_COMMIT:
        errors.append("PH-02 local qualification implementation commit differs")
    if qualification.get("implementationTree") != EXPECTED_IMPLEMENTATION_TREE:
        errors.append("PH-02 local qualification implementation tree differs")
    gate_rows = qualification.get("gates", [])
    if {str(row.get("name")) for row in gate_rows} != EXPECTED_LOCAL_GATES:
        errors.append("PH-02 local qualification gate set differs")
    if any(row.get("result") != "passed" for row in gate_rows):
        errors.append("PH-02 local qualification contains a failed gate")
    if qualification.get("sourceStateClean") is not True or qualification.get("acceptanceClaim") is not False:
        errors.append("PH-02 local qualification truth claim differs")
    allowlist = load_json("Governance/DEPENDENCY_ALLOWLIST.json")
    if allowlist.get("phase") != "PH-02" or allowlist.get("externalPackages") != []:
        errors.append("PH-02 dependency allowlist phase or external package list differs")
    errors.extend(graph_policy_errors(allowlist.get("productionTargets", {})))
    ownership = load_json("Governance/API_OWNERSHIP.json")
    implemented_names = {
        name for row in ownership.get("candidateContracts", [])
        if row.get("implemented") is True
        for name in row.get("publicTypes", [])
    }
    if ownership.get("phase") != "PH-02" or implemented_names != REQUIRED_PUBLIC_NAMES:
        errors.append("PH-02 API ownership differs from public declarations")
    controlled = load_json("Docs/CONTROLLED_INPUT.json")
    if controlled.get("phase") != "PH-02" or controlled.get("ph01EntryGate", {}).get("status") != "verified":
        errors.append("controlled input does not bind the accepted PH-01 entry")
    disposition = load_json("Governance/RENDERER_KNOWLEDGE_DISPOSITION.json")
    if disposition.get("phase") != "PH-02" or disposition.get("implementationAuthorised") is not True:
        errors.append("renderer knowledge disposition does not authorise PH-02 scope")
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
    required_scripts = {
        "build.sh", "test.sh", "lint.sh", "conformance.sh",
        "platform-probes.sh", "verify.sh",
    }
    for name in required_scripts:
        path = root / "Scripts" / name
        if not path.is_file() or not path.stat().st_mode & 0o111:
            errors.append(f"required executable script missing: Scripts/{name}")
    return errors


def main() -> int:
    mode = sys.argv[1] if len(sys.argv) > 1 else "conformance"
    if mode == "lint":
        errors = ph00_check.lint_errors(ROOT)
    elif mode == "conformance":
        errors = conformance_errors(ROOT)
    else:
        print(f"unknown mode: {mode}", file=sys.stderr)
        return 2
    print(json.dumps({
        "schemaVersion": "1.0.0",
        "recordType": "ph02_static_check",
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
