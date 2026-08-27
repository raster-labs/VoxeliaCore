#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Static PH-05 generation and cancellation checks for VoxeliaCore."""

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
    "VoxeliaExecution": ["VoxeliaStorage", "VoxeliaCore"],
    "VoxeliaImaging": ["VoxeliaExecution", "VoxeliaStorage", "VoxeliaCore", "VoxeliaSpatial"],
    "VoxeliaCompression": ["VoxeliaCore"],
    "VoxeliaGeometry": ["VoxeliaCore", "VoxeliaSpatial"],
    "VoxeliaRendering": ["VoxeliaImaging", "VoxeliaGeometry", "VoxeliaStorage", "VoxeliaCore", "VoxeliaSpatial", "VoxeliaExecution"],
    "VoxeliaInteraction": ["VoxeliaRendering"],
    "VoxeliaCPU": ["VoxeliaImaging", "VoxeliaGeometry", "VoxeliaExecution", "VoxeliaCore", "VoxeliaSpatial"],
    "VoxeliaMetal": ["VoxeliaExecution", "VoxeliaRendering"],
    "VoxeliaPhotorealistic": ["VoxeliaCore", "VoxeliaRendering"],
}
EXECUTION_FILES = {
    "ExecutionContractError.swift", "ExecutionIdentity.swift",
    "ExecutionRefusalRegistry.swift", "LatestWinsExecutionGate.swift",
}
EXECUTION_PUBLIC_TYPES = {
    "ExecutionContractError", "ExecutionRefusalRegistry", "ExecutionSessionIdentity",
    "ExecutionGeneration", "ExecutionTicket", "ExecutionCompletionPermit",
    "ExecutionSuppressionReason", "ExecutionAdmissionDecision",
    "ExecutionCompletionDecision", "ExecutionOutputDecision", "ExecutionCancellation",
    "LatestWinsExecutionSnapshot", "LatestWinsExecutionGate",
}
PH05_RENDERING_TYPES = {"ScheduledRenderRequest", "CompletedRenderExecution"}
EXPECTED_REQUIREMENTS = {f"REQ-CORE-PH05-{number:03d}" for number in range(1, 10)}
EXPECTED_TESTS = {f"PH05-T{number:03d}" for number in range(1, 17)}
EXPECTED_REFUSALS = {
    *(f"VOX-EXE-{number:03d}" for number in range(1, 8)),
    "VOX-REN-021", "VOX-REN-022",
}
EXPECTED_IMPLEMENTATION_COMMIT = "9a2d6a813a552734b1536a7a1a60fc4b4e622a76"
EXPECTED_IMPLEMENTATION_TREE = "f9e74a1a4b147e7eb0686d05d796fdff3c5552eb"
EXPECTED_ENTRY_COMMIT = "67f402c920e052d8eb29ec58cb190ccc2fbb83bd"
EXPECTED_REUSE_HASHES = [
    "76d8a79f1021de9b2c5aa09189d477bff3b58e05e3f5f086e1993984c6c99e88",
    "2855db86f5b562415f65aa249277fd4a5bb5f50875f31883ddd01359027a4a44",
    "5f8fd152d691b4bf163dfabe071329f5b3dd449e1e84a4dae15f67bda5299148",
    "002cee035a339567f486ee5408a45d9dc893e82a75cdc8ca7c9451ebef12e89c",
    "5d80a50ec0dc732dd65ec8b014939b439c9d969ffe2b7fd0d2465e277df95b73",
    "88bc6e7db64a079f1b2cbcee349e310ca84ca001dd88f50049a44e46cee89d18",
    "b115367a9a6f194547738b689c8bcf40fa9111f6e6fd272b74d742326b10faaf",
]
PUBLIC_NAME_PATTERN = re.compile(
    r"(?m)^public\s+(?:struct|enum|class|actor|protocol|typealias)\s+([A-Za-z_][A-Za-z0-9_]*)"
)
IMPORT_PATTERN = re.compile(r"(?m)^\s*import\s+([A-Za-z_][A-Za-z0-9_]*)")
PROHIBITED_EXECUTION_TERM = re.compile(
    r"\b(?:Task|AsyncStream|Clock|sleep|timer|gesture|presenter|Metal|shader|backend|"
    r"DICOM|Medical|Patient|PACS|VTK|OneRenderV2?|Validation|SwiftUI|UIKit|AppKit)\b",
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


def graph_policy_errors(
    graph: dict[str, list[str]],
    expected_graph: dict[str, list[str]] | None = None,
) -> list[str]:
    errors: list[str] = []
    expected = EXPECTED_GRAPH if expected_graph is None else expected_graph
    if set(graph) != set(expected):
        errors.append("PH05-T015 production target set differs")
    for target in sorted(set(graph) | set(expected)):
        if sorted(graph.get(target, [])) != sorted(expected.get(target, [])):
            errors.append(f"PH05-T015 target {target} dependencies differ")
    return errors


def manifest_errors(
    root: Path,
    expected_graph: dict[str, list[str]] | None = None,
) -> list[str]:
    errors: list[str] = []
    text = (root / "Package.swift").read_text(encoding="utf-8")
    if ".package(" in text or "url:" in text or "dependencies: []" not in text:
        errors.append("PH05-T015 external package dependency found")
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
    expected = EXPECTED_GRAPH if expected_graph is None else expected_graph
    errors.extend(graph_policy_errors(graph, expected))
    if set(tests.get("VoxeliaCoreFoundationTests", [])) != set(expected):
        errors.append("local test target dependency set differs")
    platforms = {
        str(row.get("platformName", "")).lower(): str(row.get("version", ""))
        for row in package.get("platforms", [])
    }
    errors.extend(ph00_check.platform_policy_errors(platforms, arm64_required=True))
    return errors


def source_errors(root: Path) -> list[str]:
    errors: list[str] = []
    execution = root / "Sources/VoxeliaExecution"
    execution_paths = sorted(execution.glob("*.swift"))
    if {path.name for path in execution_paths} != EXECUTION_FILES:
        errors.append("VoxeliaExecution source file set differs")
    execution_public: set[str] = set()
    for path in execution_paths:
        text = path.read_text(encoding="utf-8")
        relative = str(path.relative_to(root))
        if not text.startswith("// SPDX-License-Identifier: MIT\n"):
            errors.append(f"{relative}: missing MIT SPDX identifier")
        if "#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))" not in text:
            errors.append(f"{relative}: missing Apple OS guard")
        if "#if !arch(arm64)" not in text:
            errors.append(f"{relative}: missing ARM64 guard")
        if set(IMPORT_PATTERN.findall(text)) - {"VoxeliaCore"}:
            errors.append(f"{relative}: imports outside generic execution boundary")
        if PROHIBITED_EXECUTION_TERM.search(text):
            errors.append(f"{relative}: contains deferred runtime or domain identity")
        if re.search(r"\b(?:&\+|&-|&\*)\b|\btry\s*!|fatalError\s*\(|preconditionFailure\s*\(", text):
            errors.append(f"{relative}: contains wrapping or trapping operation")
        execution_public.update(PUBLIC_NAME_PATTERN.findall(text))
    if execution_public != EXECUTION_PUBLIC_TYPES:
        errors.append("PH-05 execution public type set differs")
    rendering_path = root / "Sources/VoxeliaRendering/RenderExecutionTransaction.swift"
    rendering_text = rendering_path.read_text(encoding="utf-8")
    if set(PUBLIC_NAME_PATTERN.findall(rendering_text)) != PH05_RENDERING_TYPES:
        errors.append("PH-05 rendering binding public type set differs")
    if set(IMPORT_PATTERN.findall(rendering_text)) != {"VoxeliaCore", "VoxeliaExecution"}:
        errors.append("PH-05 rendering binding imports differ")
    if list((root / "Sources").rglob("*.metal")):
        errors.append("PH-05 must not contain Metal shader source")
    return errors


def registry_errors(root: Path) -> list[str]:
    errors: list[str] = []
    requirements = load_json("Governance/PH05_REQUIREMENTS.json")
    if requirements.get("entryGate", {}).get("coreCommit") != EXPECTED_ENTRY_COMMIT:
        errors.append("PH-05 accepted entry commit differs")
    requirement_ids = [str(row.get("id", "")) for row in requirements.get("requirements", [])]
    errors.extend(exact_identifier_errors(requirement_ids, EXPECTED_REQUIREMENTS, "PH-05 requirement"))
    trace = load_json("Governance/PH05_TRACEABILITY.json")
    rows = trace.get("tests", [])
    errors.extend(exact_identifier_errors([str(row.get("id", "")) for row in rows], EXPECTED_TESTS, "PH-05 test"))
    if {str(row.get("requirement", "")) for row in rows} != EXPECTED_REQUIREMENTS:
        errors.append("PH-05 traceability does not cover every requirement")
    refusal = load_json("Governance/PH05_REFUSAL_REGISTRY.json")
    codes = [str(row.get("code", "")) for row in refusal.get("entries", [])]
    errors.extend(exact_identifier_errors(codes, EXPECTED_REFUSALS, "PH-05 refusal"))
    execution_source = (root / "Sources/VoxeliaExecution/ExecutionRefusalRegistry.swift").read_text(encoding="utf-8")
    execution_codes = {"VOX-EXE-" + suffix for suffix in re.findall(r'row\("(\d{3})"', execution_source)}
    if execution_codes != {code for code in EXPECTED_REFUSALS if code.startswith("VOX-EXE-")}:
        errors.append("execution source refusal codes differ")
    rendering_source = (root / "Sources/VoxeliaRendering/RenderingRefusalRegistry.swift").read_text(encoding="utf-8")
    rendering_codes = {"VOX-REN-" + suffix for suffix in re.findall(r'row\("(\d{3})"', rendering_source)}
    if not {"VOX-REN-021", "VOX-REN-022"}.issubset(rendering_codes):
        errors.append("rendering binding source refusal codes differ")
    reuse = {str(row.get("id")): row for row in load_json("Governance/REUSE_LEDGER.json").get("entries", [])}
    reuse_row = reuse.get("REUSE-CORE-PH05-001")
    if reuse_row is None or reuse_row.get("sourceCopied") is not False or reuse_row.get("sourceBlobSha256") != EXPECTED_REUSE_HASHES:
        errors.append("controlled PH-05 reuse row differs")
    governance = load_json("Governance/PH05_GOVERNANCE.json")
    if governance.get("implementationCommit") != EXPECTED_IMPLEMENTATION_COMMIT:
        errors.append("PH-05 governance implementation commit differs")
    if governance.get("implementationTree") != EXPECTED_IMPLEMENTATION_TREE:
        errors.append("PH-05 governance implementation tree differs")
    if governance.get("acceptanceClaim") is not False:
        errors.append("PH-05 governance makes an acceptance claim")
    qualification = load_json("Governance/PH05_LOCAL_QUALIFICATION.json")
    if qualification.get("implementationCommit") != EXPECTED_IMPLEMENTATION_COMMIT or qualification.get("implementationTree") != EXPECTED_IMPLEMENTATION_TREE:
        errors.append("PH-05 qualification implementation identity differs")
    if qualification.get("acceptanceClaim") is not False:
        errors.append("PH-05 qualification makes an acceptance claim")
    if governance.get("localQualificationComplete") is True:
        gate_rows = qualification.get("gates", [])
        expected_gates = {"lint", "conformance", "build", "test", "platform-probes", "verify"}
        if {str(row.get("name")) for row in gate_rows} != expected_gates:
            errors.append("PH-05 local qualification gate set differs")
        if any(row.get("result") != "passed" for row in gate_rows):
            errors.append("PH-05 local qualification contains a failed gate")
        platform_rows = qualification.get("platforms", [])
        if {str(row.get("name")) for row in platform_rows} != {"macOS", "iOS", "tvOS", "visionOS"}:
            errors.append("PH-05 local qualification platform set differs")
        if any(row.get("result") != "passed" for row in platform_rows):
            errors.append("PH-05 local qualification contains a failed platform")
        if qualification.get("sourceStateClean") is not True:
            errors.append("PH-05 local qualification source state was not clean")
    allowlist = load_json("Governance/DEPENDENCY_ALLOWLIST.json")
    if allowlist.get("phase") != "PH-05" or allowlist.get("externalPackages") != []:
        errors.append("PH-05 dependency allowlist differs")
    errors.extend(graph_policy_errors(allowlist.get("productionTargets", {})))
    ownership = load_json("Governance/API_OWNERSHIP.json")
    owned = {
        name for row in ownership.get("candidateContracts", [])
        if row.get("implementationPhase") == "PH-05" and row.get("implemented") is True
        for name in row.get("publicTypes", [])
    }
    if ownership.get("phase") != "PH-05" or owned != EXECUTION_PUBLIC_TYPES | PH05_RENDERING_TYPES:
        errors.append("PH-05 API ownership differs")
    controlled = load_json("Docs/CONTROLLED_INPUT.json")
    if controlled.get("phase") != "PH-05" or controlled.get("ph04EntryGate", {}).get("status") != "verified":
        errors.append("controlled input does not bind accepted PH-04")
    disposition = load_json("Governance/RENDERER_KNOWLEDGE_DISPOSITION.json")
    if disposition.get("phase") != "PH-05" or disposition.get("implementationAuthorised") is not True:
        errors.append("knowledge disposition does not authorise PH-05")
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
    if mode not in {"lint", "conformance"}:
        print(f"unknown mode: {mode}", file=sys.stderr)
        return 2
    errors = ph00_check.lint_errors(ROOT) if mode == "lint" else conformance_errors(ROOT)
    print(json.dumps({
        "schemaVersion": "1.0.0", "recordType": "ph05_static_check",
        "repository": "Raster-Lab/VoxeliaCore", "check": mode,
        "result": "passed" if not errors else "failed", "errorCount": len(errors),
    }, sort_keys=True))
    for error in errors:
        print(error, file=sys.stderr)
    return 0 if not errors else 1


if __name__ == "__main__":
    raise SystemExit(main())
