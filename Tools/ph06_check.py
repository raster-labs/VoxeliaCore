#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Static PH-06 renderer-neutral policy checks for VoxeliaCore."""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path
from typing import Any

import ph00_check
import ph05_check


ROOT = Path(__file__).resolve().parents[1]
POLICY_PUBLIC_TYPES = {
    "RenderPolicyDuration", "RenderPolicyMode", "ModeSeparatedRenderEstimator",
    "RenderPolicyInteractionIdentity", "RenderPolicyConfiguration",
    "RenderPolicyCommitment", "RenderPolicyObservationDecision",
    "RenderPolicyConclusionDisposition", "RenderPolicySettledObservationDecision",
    "RenderPolicyConclusion", "RenderPolicySnapshot", "RenderPolicy",
}
EXPECTED_REQUIREMENTS = {f"REQ-CORE-PH06-{number:03d}" for number in range(1, 10)}
EXPECTED_TESTS = {f"PH06-T{number:03d}" for number in range(1, 19)}
EXPECTED_REFUSALS = {f"VOX-REN-{number:03d}" for number in range(23, 32)}
EXPECTED_IMPLEMENTATION_COMMIT = "e248dc47ec8e1320a77025e81520dbdc1a860757"
EXPECTED_IMPLEMENTATION_TREE = "4009297d64c92985ad221e85445f7947c5a4c477"
EXPECTED_ENTRY_COMMIT = "edf7171515c9f6196f983b75aad7ac0994464414"
EXPECTED_REUSE_HASHES = [
    "5700289cfc7bf8c1ba7a1ab970114d06eb79ccc69960b3c6f3a75f05b732cf8e",
    "fbe031a5e1527ff81bd015fa2b20f4850afc427943021dfc4bf30844d451fde7",
    "4aff6c48c2e09a8a822d0383dd7ffc376dac8edb6a58ae1f9834c238a356844a",
]
PUBLIC_NAME_PATTERN = re.compile(
    r"(?m)^public\s+(?:struct|enum|class|actor|protocol|typealias)\s+([A-Za-z_][A-Za-z0-9_]*)"
)
IMPORT_PATTERN = re.compile(r"(?m)^\s*import\s+([A-Za-z_][A-Za-z0-9_]*)")
PROHIBITED_POLICY_TERM = re.compile(
    r"\b(?:gesture|refresh|cadence|timer|sleep|display|presenter|refinement|"
    r"Metal|shader|backend|DICOM|Medical|Patient|PACS|VTK|OneRenderV2?|"
    r"Validation|SwiftUI|UIKit|AppKit)\b",
    re.IGNORECASE,
)
PROHIBITED_POLICY_OPERATION = re.compile(
    r"\b(?:try\s*!|fatalError\s*\(|preconditionFailure\s*\()|(?:&\+|&-|&\*)"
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


def policy_source_errors(text: str) -> list[str]:
    errors: list[str] = []
    if not text.startswith("// SPDX-License-Identifier: MIT\n"):
        errors.append("RenderPolicy.swift: missing MIT SPDX identifier")
    if "#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))" not in text:
        errors.append("RenderPolicy.swift: missing Apple OS guard")
    if "#if !arch(arm64)" not in text:
        errors.append("RenderPolicy.swift: missing ARM64 guard")
    if set(IMPORT_PATTERN.findall(text)) != {"VoxeliaCore"}:
        errors.append("RenderPolicy.swift: imports outside renderer-neutral policy boundary")
    if set(PUBLIC_NAME_PATTERN.findall(text)) != POLICY_PUBLIC_TYPES:
        errors.append("PH-06 render policy public type set differs")
    if PROHIBITED_POLICY_TERM.search(text):
        errors.append("RenderPolicy.swift: contains deferred product, runtime or domain identity")
    if PROHIBITED_POLICY_OPERATION.search(text):
        errors.append("RenderPolicy.swift: contains wrapping or trapping operation")
    required_fragments = [
        "multipliedFullWidth", "promotionEvidenceCount", "frozenBudget",
        "recordInteractive", "recordSettled", "policyCommitmentMismatch",
    ]
    for fragment in required_fragments:
        if fragment not in text:
            errors.append(f"RenderPolicy.swift: missing governed contract {fragment}")
    return errors


def source_errors(root: Path) -> list[str]:
    errors = policy_source_errors(
        (root / "Sources/VoxeliaRendering/RenderPolicy.swift").read_text(encoding="utf-8")
    )
    if list((root / "Sources").rglob("*.metal")):
        errors.append("PH-06 must not contain Metal shader source")
    return errors


def registry_errors(root: Path) -> list[str]:
    errors: list[str] = []
    requirements = load_json("Governance/PH06_REQUIREMENTS.json")
    if requirements.get("entryGate", {}).get("coreCommit") != EXPECTED_ENTRY_COMMIT:
        errors.append("PH-06 accepted entry commit differs")
    requirement_ids = [str(row.get("id", "")) for row in requirements.get("requirements", [])]
    errors.extend(exact_identifier_errors(
        requirement_ids, EXPECTED_REQUIREMENTS, "PH-06 requirement"
    ))
    trace_rows = load_json("Governance/PH06_TRACEABILITY.json").get("tests", [])
    errors.extend(exact_identifier_errors(
        [str(row.get("id", "")) for row in trace_rows], EXPECTED_TESTS, "PH-06 test"
    ))
    if {str(row.get("requirement", "")) for row in trace_rows} != EXPECTED_REQUIREMENTS:
        errors.append("PH-06 traceability does not cover every requirement")
    refusal_rows = load_json("Governance/PH06_REFUSAL_REGISTRY.json").get("entries", [])
    refusal_codes = [str(row.get("code", "")) for row in refusal_rows]
    errors.extend(exact_identifier_errors(refusal_codes, EXPECTED_REFUSALS, "PH-06 refusal"))
    rendering_source = (
        root / "Sources/VoxeliaRendering/RenderingRefusalRegistry.swift"
    ).read_text(encoding="utf-8")
    source_codes = {
        "VOX-REN-" + suffix for suffix in re.findall(r'row\("(\d{3})"', rendering_source)
    }
    if not EXPECTED_REFUSALS.issubset(source_codes):
        errors.append("PH-06 rendering source refusal codes differ")
    reuse = {
        str(row.get("id")): row
        for row in load_json("Governance/REUSE_LEDGER.json").get("entries", [])
    }
    reuse_row = reuse.get("REUSE-CORE-PH06-001")
    if reuse_row is None or reuse_row.get("sourceCopied") is not False:
        errors.append("controlled PH-06 reuse row is absent or permits source copy")
    elif reuse_row.get("sourceBlobSha256") != EXPECTED_REUSE_HASHES:
        errors.append("controlled PH-06 source identities differ")
    governance = load_json("Governance/PH06_GOVERNANCE.json")
    if governance.get("implementationCommit") != EXPECTED_IMPLEMENTATION_COMMIT:
        errors.append("PH-06 governance implementation commit differs")
    if governance.get("implementationTree") != EXPECTED_IMPLEMENTATION_TREE:
        errors.append("PH-06 governance implementation tree differs")
    if governance.get("acceptanceClaim") is not False:
        errors.append("PH-06 governance makes an acceptance claim")
    qualification = load_json("Governance/PH06_LOCAL_QUALIFICATION.json")
    if qualification.get("implementationCommit") != EXPECTED_IMPLEMENTATION_COMMIT:
        errors.append("PH-06 qualification implementation commit differs")
    if qualification.get("implementationTree") != EXPECTED_IMPLEMENTATION_TREE:
        errors.append("PH-06 qualification implementation tree differs")
    if qualification.get("acceptanceClaim") is not False:
        errors.append("PH-06 qualification makes an acceptance claim")
    if governance.get("localQualificationComplete") is True:
        gates = qualification.get("gates", [])
        expected_gates = {"lint", "conformance", "build", "test", "platform-probes", "verify"}
        if {str(row.get("name")) for row in gates} != expected_gates:
            errors.append("PH-06 local qualification gate set differs")
        if any(row.get("result") != "passed" for row in gates):
            errors.append("PH-06 local qualification contains a failed gate")
        platforms = qualification.get("platforms", [])
        if {str(row.get("name")) for row in platforms} != {"macOS", "iOS", "tvOS", "visionOS"}:
            errors.append("PH-06 local qualification platform set differs")
        if any(row.get("result") != "passed" for row in platforms):
            errors.append("PH-06 local qualification contains a failed platform")
        if qualification.get("sourceStateClean") is not True:
            errors.append("PH-06 local qualification source state was not clean")
    allowlist = load_json("Governance/DEPENDENCY_ALLOWLIST.json")
    if allowlist.get("phase") != "PH-06" or allowlist.get("externalPackages") != []:
        errors.append("PH-06 dependency allowlist differs")
    errors.extend(ph05_check.graph_policy_errors(allowlist.get("productionTargets", {})))
    ownership = load_json("Governance/API_OWNERSHIP.json")
    owned = {
        name for row in ownership.get("candidateContracts", [])
        if row.get("implementationPhase") == "PH-06" and row.get("implemented") is True
        for name in row.get("publicTypes", [])
    }
    if ownership.get("phase") != "PH-06" or owned != POLICY_PUBLIC_TYPES:
        errors.append("PH-06 API ownership differs")
    controlled = load_json("Docs/CONTROLLED_INPUT.json")
    if controlled.get("phase") != "PH-06":
        errors.append("controlled input phase differs")
    if controlled.get("ph05EntryGate", {}).get("status") != "verified":
        errors.append("controlled input does not bind accepted PH-05")
    disposition = load_json("Governance/RENDERER_KNOWLEDGE_DISPOSITION.json")
    if disposition.get("phase") != "PH-06" or disposition.get("implementationAuthorised") is not True:
        errors.append("knowledge disposition does not authorise PH-06")
    cards = load_json("Governance/RENDERER_OWNERSHIP_CARDS.json")
    if cards.get("phase") != "PH-06":
        errors.append("renderer ownership cards phase differs")
    errors.extend(ph00_check.ownership_card_errors(cards.get("cards", [])))
    return errors


def conformance_errors(root: Path) -> list[str]:
    errors = ph00_check.lint_errors(root)
    errors.extend(ph05_check.manifest_errors(root))
    errors.extend(source_errors(root))
    errors.extend(registry_errors(root))
    errors.extend(ph00_check.agent_instruction_errors(
        sorted(str(item.relative_to(root)) for item in root.rglob("AGENTS.md"))
    ))
    sensitive: dict[str, str] = {}
    for directory in ("Sources", "Tests"):
        for item in (root / directory).rglob("*"):
            if item.is_file():
                try:
                    sensitive[str(item.relative_to(root))] = item.read_text(encoding="utf-8")
                except UnicodeDecodeError:
                    sensitive[str(item.relative_to(root))] = ""
    errors.extend(ph00_check.sensitive_fixture_errors(sensitive))
    return errors


def main() -> int:
    mode = sys.argv[1] if len(sys.argv) > 1 else "conformance"
    if mode not in {"lint", "conformance"}:
        print(f"unknown mode: {mode}", file=sys.stderr)
        return 2
    errors = ph00_check.lint_errors(ROOT) if mode == "lint" else conformance_errors(ROOT)
    print(json.dumps({
        "schemaVersion": "1.0.0", "recordType": "ph06_static_check",
        "repository": "Raster-Lab/VoxeliaCore", "check": mode,
        "result": "passed" if not errors else "failed", "errorCount": len(errors),
    }, sort_keys=True))
    for error in errors:
        print(error, file=sys.stderr)
    return 0 if not errors else 1


if __name__ == "__main__":
    raise SystemExit(main())
