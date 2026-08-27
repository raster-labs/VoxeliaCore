#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Static PH-04 renderer-neutral scene checks for VoxeliaCore."""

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
    "VoxeliaRendering": ["VoxeliaImaging", "VoxeliaGeometry", "VoxeliaStorage", "VoxeliaCore", "VoxeliaSpatial"],
    "VoxeliaInteraction": ["VoxeliaRendering"],
    "VoxeliaCPU": ["VoxeliaImaging", "VoxeliaGeometry", "VoxeliaExecution", "VoxeliaCore", "VoxeliaSpatial"],
    "VoxeliaMetal": ["VoxeliaExecution", "VoxeliaRendering"],
    "VoxeliaPhotorealistic": ["VoxeliaCore", "VoxeliaRendering"],
}
ACTIVE_TARGETS = {
    "VoxeliaSpatial", "VoxeliaCore", "VoxeliaStorage", "VoxeliaImaging",
    "VoxeliaGeometry", "VoxeliaCPU", "VoxeliaRendering",
}
ACTIVE_FILES = {
    "VoxeliaSpatial": {"AffineTransform3D.swift", "CartesianFrame3D.swift", "FiniteSpatialValues.swift", "SpatialContractError.swift"},
    "VoxeliaCore": {"CanonicalDigest.swift", "CheckedArithmetic.swift", "CoreContractError.swift", "VoxeliaRefusalRegistry.swift"},
    "VoxeliaStorage": {"ImmutableByteStorage.swift", "StorageContractError.swift", "StorageRefusalRegistry.swift"},
    "VoxeliaImaging": {"CalibrationAndGeometry.swift", "ImagingContractError.swift", "ImagingRefusalRegistry.swift", "NativeScalarVolume.swift", "VolumeLayout.swift"},
    "VoxeliaGeometry": {"FiniteRays.swift", "GeometryContractError.swift", "GeometryRefusalRegistry.swift"},
    "VoxeliaCPU": {"CPUContractError.swift", "CPURefusalRegistry.swift", "ReferenceCompositing.swift", "ReferenceImage.swift", "ReferenceTransferFunction.swift", "ReferenceVolumeRenderer.swift", "TrilinearVolumeSampler.swift"},
    "VoxeliaRendering": {"RenderCamera.swift", "RenderScene.swift", "RenderTransaction.swift", "RenderTransferFunction.swift", "RenderingContractError.swift", "RenderingRefusalRegistry.swift"},
}
ALLOWED_RENDERING_IMPORTS = {
    "VoxeliaCore", "VoxeliaGeometry", "VoxeliaImaging", "VoxeliaSpatial", "VoxeliaStorage",
}
PH04_PUBLIC_NAMES = {
    "RenderingContractError", "RenderingRefusalRegistry", "RenderViewport",
    "ParallelRenderCamera", "RenderLinearRGBA", "RenderTransferControlPoint",
    "RenderTransferFunction", "RenderScene", "RenderQualityCommitment",
    "RenderColorEncoding", "RenderComponentEncoding", "RenderOutputProfile",
    "RenderOutputIntent", "RenderRequest", "RenderReadback", "RenderOutput",
    "RenderResult",
}
EXPECTED_REQUIREMENTS = {f"REQ-CORE-PH04-{number:03d}" for number in range(1, 11)}
EXPECTED_TESTS = {f"PH04-T{number:03d}" for number in range(1, 23)}
EXPECTED_REFUSALS = {f"VOX-REN-{number:03d}" for number in range(1, 21)}
EXPECTED_ENTRY_GATE = {
    "ph03ReleaseTrainId": "PH03-2026-08-27-cpu-truth-001",
    "acceptedRecordSha256": "4eaa6c518810da840170308652ce922039cab54eadfdce2b18bd3546708b5928",
    "sealedManifestSha256": "d2d5119363a0a9322c05fb737d28d2ab21756b699a303de23c8180b6decd5222",
    "canonicalReplaySha256": "9a05330bf136c56b7480acc19de0f2c66217eb56825101a9ab8717941b81d71f",
    "coreCommit": "0d93faed8f3971dfb6e13a8800e1f2fb20983d1b",
}
EXPECTED_IMPLEMENTATION_COMMIT = "978e8453e3b25c784ca1bbdc818918ba4a6709cc"
EXPECTED_IMPLEMENTATION_TREE = "d7756f321a176e3a4b0b195dae93f76dd120cdab"
EXPECTED_LOCAL_GATES = {"lint", "conformance", "build", "test", "platform-probes", "verify"}
EXPECTED_REUSE = {
    "REUSE-CORE-PH04-001": [
        "91f4c8d0fa8ea8d19cb2c7ac6c3e54b445f013be68c60ee1fed50c3c6d685802",
        "0d8bf427527900ead926f759302f024a5c5c37c18be4747bf2e9adbe02a54231",
        "df10e946f6c2df361b62bb7307b32877c0feb4872cb58b48f7f3c884b76f42a3",
        "6c983023ae6e65c5420eb5f619695ddb49b91d59091ba06d0f0df64b4098295c",
    ],
    "REUSE-CORE-PH04-002": [
        "803e95af424ab8428e8565179d6f96a6ba477786d93a37c86c30c451a033534f",
        "2855db86f5b562415f65aa249277fd4a5bb5f50875f31883ddd01359027a4a44",
        "cae336b450900a6dcc0745c232216fadbff5f75223d2985cc74c26777987dd6f",
    ],
}
IMPORT_PATTERN = re.compile(r"(?m)^\s*import\s+([A-Za-z_][A-Za-z0-9_]*)")
PUBLIC_NAME_PATTERN = re.compile(r"(?m)^public\s+(?:struct|enum|class|actor|protocol|typealias)\s+([A-Za-z_][A-Za-z0-9_]*)")
PROHIBITED_RENDERING_TERM = re.compile(
    r"\b(?:DICOM|Medical|Patient|Anatomical|PACS|VTK|OneRenderV2?|OneVoxeliaRender|"
    r"Metal|simd|shader|backend|SwiftUI|UIKit|AppKit|Validation)\b",
    re.IGNORECASE,
)


def load_json(relative: str) -> Any:
    return json.loads((ROOT / relative).read_text(encoding="utf-8"))


def exact_identifier_errors(actual: list[str], expected: set[str], label: str) -> list[str]:
    errors: list[str] = []
    if len(actual) != len(set(actual)):
        errors.append(f"{label} identifiers are duplicated")
    if set(actual) != expected:
        errors.append(f"{label} identifiers differ")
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
        errors.append("PH04-T021 production target set differs")
    for target in sorted(set(graph) | set(EXPECTED_GRAPH)):
        if sorted(graph.get(target, [])) != sorted(EXPECTED_GRAPH.get(target, [])):
            errors.append(f"PH04-T021 target {target} dependencies differ")
    return errors


def manifest_errors(root: Path) -> list[str]:
    errors: list[str] = []
    text = (root / "Package.swift").read_text(encoding="utf-8")
    if not text.startswith("// swift-tools-version: 6.2\n"):
        errors.append("Package.swift must declare swift-tools-version 6.2")
    if "swiftLanguageModes: [.v6]" not in text or text.count(".strictMemorySafety()") != 13:
        errors.append("Swift 6 strict memory safety declarations differ")
    if ".package(" in text or "url:" in text or "dependencies: []" not in text:
        errors.append("PH04-T021 external package dependency found")
    completed = subprocess.run(
        ["swift", "package", "dump-package"], cwd=root,
        text=True, capture_output=True, check=False,
    )
    if completed.returncode != 0:
        return errors + [f"swift package dump-package failed: {completed.stderr.strip()}"]
    package = json.loads(completed.stdout)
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
    public_names: set[str] = set()
    unsafe_locations: list[str] = []
    for target in sorted(EXPECTED_GRAPH):
        directory = root / "Sources" / target
        paths = sorted(directory.rglob("*.swift"))
        files = {str(path.relative_to(directory)) for path in paths}
        expected = ACTIVE_FILES.get(target, {"PH00Marker.swift"})
        if files != expected:
            errors.append(f"{target} source files differ")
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
            if re.search(r"\btry\s*!|\bfatalError\s*\(|\bpreconditionFailure\s*\(", text):
                errors.append(f"{relative}: prohibited trapping operation")
            if target == "VoxeliaRendering":
                imports = set(IMPORT_PATTERN.findall(text))
                if imports - ALLOWED_RENDERING_IMPORTS:
                    errors.append(f"{relative}: imports outside PH-04 allowlist")
                public_names.update(PUBLIC_NAME_PATTERN.findall(text))
                if PROHIBITED_RENDERING_TERM.search(text):
                    errors.append(f"{relative}: contains prohibited domain, backend or legacy identity")
            if re.search(r"\b(?:unsafe|Unsafe[A-Za-z0-9_]*|withUnsafe[A-Za-z0-9_]*)\b", text):
                unsafe_locations.append(relative)
    if public_names != PH04_PUBLIC_NAMES:
        errors.append("PH-04 public type set differs")
    if unsafe_locations != ["Sources/VoxeliaStorage/ImmutableByteStorage.swift"]:
        errors.append("unsafe boundary differs")
    if list((root / "Sources").rglob("*.metal")):
        errors.append("PH-04 must not contain Metal shader source")
    return errors


def registry_errors(root: Path) -> list[str]:
    errors: list[str] = []
    requirements = load_json("Governance/PH04_REQUIREMENTS.json")
    entry = requirements.get("entryGate", {})
    for key, value in EXPECTED_ENTRY_GATE.items():
        if entry.get(key) != value:
            errors.append(f"PH-04 entry gate {key} differs")
    requirement_ids = [str(row.get("id", "")) for row in requirements.get("requirements", [])]
    errors.extend(exact_identifier_errors(requirement_ids, EXPECTED_REQUIREMENTS, "PH-04 requirement"))
    trace = load_json("Governance/PH04_TRACEABILITY.json")
    rows = trace.get("tests", [])
    errors.extend(exact_identifier_errors([str(row.get("id", "")) for row in rows], EXPECTED_TESTS, "PH-04 test"))
    if {str(row.get("requirement", "")) for row in rows} != EXPECTED_REQUIREMENTS:
        errors.append("PH-04 traceability does not cover every requirement")
    refusal = load_json("Governance/PH04_REFUSAL_REGISTRY.json")
    codes = [str(row.get("code", "")) for row in refusal.get("entries", [])]
    errors.extend(exact_identifier_errors(codes, EXPECTED_REFUSALS, "PH-04 refusal"))
    source = (root / "Sources/VoxeliaRendering/RenderingRefusalRegistry.swift").read_text(encoding="utf-8")
    source_codes = {"VOX-REN-" + suffix for suffix in re.findall(r'row\("(\d{3})"', source)}
    if source_codes != EXPECTED_REFUSALS:
        errors.append("source refusal codes differ from governance")
    reuse_rows = {str(row.get("id")): row for row in load_json("Governance/REUSE_LEDGER.json").get("entries", [])}
    for identifier, hashes in EXPECTED_REUSE.items():
        row = reuse_rows.get(identifier)
        if row is None or row.get("sourceCopied") is not False or row.get("sourceBlobSha256") != hashes:
            errors.append(f"controlled reuse row {identifier} differs")
    governance = load_json("Governance/PH04_GOVERNANCE.json")
    if governance.get("phase") != "PH-04" or governance.get("acceptanceClaim") is not False:
        errors.append("PH-04 governance phase or acceptance claim differs")
    if governance.get("baseAcceptedState", {}).get("commit") != EXPECTED_ENTRY_GATE["coreCommit"]:
        errors.append("PH-04 accepted base differs")
    if governance.get("implementationCommit") != EXPECTED_IMPLEMENTATION_COMMIT:
        errors.append("PH-04 governance implementation commit differs")
    qualification = load_json("Governance/PH04_LOCAL_QUALIFICATION.json")
    if qualification.get("implementationCommit") != EXPECTED_IMPLEMENTATION_COMMIT:
        errors.append("PH-04 local qualification implementation commit differs")
    if qualification.get("implementationTree") != EXPECTED_IMPLEMENTATION_TREE:
        errors.append("PH-04 local qualification implementation tree differs")
    gate_rows = qualification.get("gates", [])
    if {str(row.get("name")) for row in gate_rows} != EXPECTED_LOCAL_GATES:
        errors.append("PH-04 local qualification gate set differs")
    if any(row.get("result") != "passed" for row in gate_rows):
        errors.append("PH-04 local qualification contains a failed gate")
    if qualification.get("sourceStateClean") is not True or qualification.get("acceptanceClaim") is not False:
        errors.append("PH-04 local qualification truth claim differs")
    allowlist = load_json("Governance/DEPENDENCY_ALLOWLIST.json")
    if allowlist.get("phase") != "PH-04" or allowlist.get("externalPackages") != []:
        errors.append("PH-04 dependency allowlist differs")
    errors.extend(graph_policy_errors(allowlist.get("productionTargets", {})))
    ownership = load_json("Governance/API_OWNERSHIP.json")
    owned = {
        name for row in ownership.get("candidateContracts", [])
        if row.get("implementationPhase") == "PH-04" and row.get("implemented") is True
        for name in row.get("publicTypes", [])
    }
    if ownership.get("phase") != "PH-04" or owned != PH04_PUBLIC_NAMES:
        errors.append("PH-04 API ownership differs")
    controlled = load_json("Docs/CONTROLLED_INPUT.json")
    if controlled.get("phase") != "PH-04" or controlled.get("ph03EntryGate", {}).get("status") != "verified":
        errors.append("controlled input does not bind accepted PH-03")
    disposition = load_json("Governance/RENDERER_KNOWLEDGE_DISPOSITION.json")
    if disposition.get("phase") != "PH-04" or disposition.get("implementationAuthorised") is not True:
        errors.append("knowledge disposition does not authorise PH-04")
    return errors


def conformance_errors(root: Path) -> list[str]:
    errors = ph00_check.lint_errors(root)
    errors.extend(manifest_errors(root))
    errors.extend(source_errors(root))
    errors.extend(registry_errors(root))
    errors.extend(ph00_check.agent_instruction_errors(
        sorted(str(path.relative_to(root)) for path in root.rglob("AGENTS.md"))
    ))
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
        "recordType": "ph04_static_check",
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
