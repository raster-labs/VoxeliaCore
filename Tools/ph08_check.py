#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Static PH-08 resource and performance checks for VoxeliaCore."""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path
from typing import Any

import ph00_check
import ph05_check
import ph08_metal_check


ROOT = Path(__file__).resolve().parents[1]
RESOURCE_PUBLIC_TYPES = {
    "ResourceLedgerIdentity", "ResourceReservationIdentity", "ResourceBudget",
    "ResourceFootprint", "ResourceReservationPermit", "ResourceLedgerSnapshot",
    "BoundedResourceLedger",
}
PERFORMANCE_PUBLIC_TYPES = {
    "RenderObservationInstant", "RenderPerformanceSample",
    "RenderDurationDistribution", "RenderPerformanceRun",
}
EXPECTED_REQUIREMENTS = {f"REQ-CORE-PH08-{number:03d}" for number in range(1, 10)}
EXPECTED_TESTS = {f"PH08-T{number:03d}" for number in range(1, 17)}
EXPECTED_STORAGE_REFUSALS = {f"VOX-STO-{number:03d}" for number in range(4, 13)}
EXPECTED_RENDERING_REFUSALS = {f"VOX-REN-{number:03d}" for number in range(42, 46)}
EXPECTED_IMPLEMENTATION_COMMIT = "c5d855e9b7949a92b3a797ee968dc3616b22fecd"
EXPECTED_IMPLEMENTATION_TREE = "9c0ba1aedacddad2c68a99700b2afcb5e1bdc862"
EXPECTED_ENTRY_COMMIT = "e79de84537d48a51f14d66aaaecdc42efee47aba"
EXPECTED_REUSE_HASHES = [
    "fb120fee936074601f7bcb18cbfbb436cbc284859c00a61768a6174bd1902a36",
    "e17f210fbc784f0acdd24c2a89a7690fbd5f4b51db9fb6e36e5bf0793f6c4289",
    "b115367a9a6f194547738b689c8bcf40fa9111f6e6fd272b74d742326b10faaf",
]
PUBLIC_NAME_PATTERN = re.compile(
    r"(?m)^public\s+(?:struct|enum|class|actor|protocol|typealias)\s+([A-Za-z_][A-Za-z0-9_]*)"
)
IMPORT_PATTERN = re.compile(r"(?m)^\s*import\s+([A-Za-z_][A-Za-z0-9_]*)")
PROHIBITED_IMPORTS = {
    "Metal", "MetalKit", "QuartzCore", "Synchronization", "SwiftUI", "UIKit", "AppKit",
}
PROHIBITED_PUBLIC_VERDICT = re.compile(
    r"(?m)^public\s+(?:struct|enum|class|actor|protocol|typealias)\s+\w*(?:Verdict|PassFail|Qualification|DeviceProvenance)\w*"
)
PROHIBITED_OPERATION = re.compile(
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


def governed_source_errors(
    filename: str,
    text: str,
    expected_imports: set[str],
    expected_types: set[str],
    required_fragments: tuple[str, ...],
) -> list[str]:
    errors: list[str] = []
    if not text.startswith("// SPDX-License-Identifier: MIT\n"):
        errors.append(f"{filename}: missing MIT SPDX identifier")
    if "#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))" not in text:
        errors.append(f"{filename}: missing Apple OS guard")
    if "#if !arch(arm64)" not in text:
        errors.append(f"{filename}: missing ARM64 guard")
    imports = set(IMPORT_PATTERN.findall(text))
    if imports != expected_imports:
        errors.append(f"{filename}: imports outside PH-08 boundary")
    if imports & PROHIBITED_IMPORTS:
        errors.append(f"{filename}: imports backend or UI framework")
    if set(PUBLIC_NAME_PATTERN.findall(text)) != expected_types:
        errors.append(f"{filename}: PH-08 public type set differs")
    if PROHIBITED_PUBLIC_VERDICT.search(text):
        errors.append(f"{filename}: publishes a qualification or device verdict")
    if PROHIBITED_OPERATION.search(text):
        errors.append(f"{filename}: contains wrapping or trapping operation")
    for fragment in required_fragments:
        if fragment not in text:
            errors.append(f"{filename}: missing governed contract {fragment}")
    return errors


def registry_errors(root: Path) -> list[str]:
    errors: list[str] = []
    requirements = load_json("Governance/PH08_REQUIREMENTS.json")
    if requirements.get("entryGate", {}).get("coreCommit") != EXPECTED_ENTRY_COMMIT:
        errors.append("PH-08 accepted entry commit differs")
    requirement_ids = [str(row.get("id", "")) for row in requirements.get("requirements", [])]
    errors.extend(exact_identifier_errors(requirement_ids, EXPECTED_REQUIREMENTS, "PH-08 requirement"))
    trace_rows = load_json("Governance/PH08_TRACEABILITY.json").get("tests", [])
    errors.extend(exact_identifier_errors(
        [str(row.get("id", "")) for row in trace_rows], EXPECTED_TESTS, "PH-08 test"
    ))
    if {str(row.get("requirement", "")) for row in trace_rows} != EXPECTED_REQUIREMENTS:
        errors.append("PH-08 traceability does not cover every requirement")
    refusal_rows = load_json("Governance/PH08_REFUSAL_REGISTRY.json").get("entries", [])
    expected_refusals = EXPECTED_STORAGE_REFUSALS | EXPECTED_RENDERING_REFUSALS
    errors.extend(exact_identifier_errors(
        [str(row.get("code", "")) for row in refusal_rows], expected_refusals, "PH-08 refusal"
    ))
    storage_source = (root / "Sources/VoxeliaStorage/StorageRefusalRegistry.swift").read_text(encoding="utf-8")
    rendering_source = (root / "Sources/VoxeliaRendering/RenderingRefusalRegistry.swift").read_text(encoding="utf-8")
    storage_codes = {"VOX-STO-" + suffix for suffix in re.findall(r'row\("(\d{3})"', storage_source)}
    rendering_codes = {"VOX-REN-" + suffix for suffix in re.findall(r'row\("(\d{3})"', rendering_source)}
    if not EXPECTED_STORAGE_REFUSALS.issubset(storage_codes):
        errors.append("PH-08 storage source refusal codes differ")
    if not EXPECTED_RENDERING_REFUSALS.issubset(rendering_codes):
        errors.append("PH-08 rendering source refusal codes differ")
    reuse = {str(row.get("id")): row for row in load_json("Governance/REUSE_LEDGER.json").get("entries", [])}
    reuse_row = reuse.get("REUSE-CORE-PH08-001")
    if reuse_row is None or reuse_row.get("sourceCopied") is not False:
        errors.append("controlled PH-08 reuse row is absent or permits source copy")
    elif reuse_row.get("sourceBlobSha256") != EXPECTED_REUSE_HASHES:
        errors.append("controlled PH-08 source identities differ")
    governance = load_json("Governance/PH08_GOVERNANCE.json")
    qualification = load_json("Governance/PH08_LOCAL_QUALIFICATION.json")
    for label, record in (("governance", governance), ("qualification", qualification)):
        if record.get("implementationCommit") != EXPECTED_IMPLEMENTATION_COMMIT:
            errors.append(f"PH-08 {label} implementation commit differs")
        if record.get("implementationTree") != EXPECTED_IMPLEMENTATION_TREE:
            errors.append(f"PH-08 {label} implementation tree differs")
        if record.get("acceptanceClaim") is not False:
            errors.append(f"PH-08 {label} makes an acceptance claim")
    claim_policy = governance.get("performanceClaimPolicy", {})
    if claim_policy != {
        "corePublishesVerdicts": False,
        "debugEvidenceEligible": False,
        "syntheticEvidenceEligible": False,
        "releaseActualDeviceEvidenceRequired": True,
    }:
        errors.append("PH-08 performance claim policy differs")
    if governance.get("localQualificationComplete") is True:
        gates = qualification.get("gates", [])
        if {str(row.get("name")) for row in gates} != {
            "lint", "conformance", "build", "test", "platform-probes", "verify",
        }:
            errors.append("PH-08 local qualification gate set differs")
        if any(row.get("result") != "passed" for row in gates):
            errors.append("PH-08 local qualification contains a failed gate")
        platforms = qualification.get("platforms", [])
        if {str(row.get("name")) for row in platforms} != {"macOS", "iOS", "tvOS", "visionOS"}:
            errors.append("PH-08 local qualification platform set differs")
        if any(row.get("result") != "passed" for row in platforms):
            errors.append("PH-08 local qualification contains a failed platform")
        if qualification.get("sourceStateClean") is not True:
            errors.append("PH-08 local qualification source state was not clean")
    allowlist = load_json("Governance/DEPENDENCY_ALLOWLIST.json")
    if allowlist.get("phase") != "PH-08" or allowlist.get("externalPackages") != []:
        errors.append("PH-08 dependency allowlist differs")
    if allowlist.get("productionTargets") != ph08_metal_check.PRODUCTION_TARGETS:
        errors.append("PH-08 Metal dependency allowlist differs")
    ownership = load_json("Governance/API_OWNERSHIP.json")
    owned = {name for row in ownership.get("candidateContracts", [])
             if row.get("implementationPhase") == "PH-08" and row.get("implemented") is True
             for name in row.get("publicTypes", [])}
    if ownership.get("phase") != "PH-08" or owned != RESOURCE_PUBLIC_TYPES | PERFORMANCE_PUBLIC_TYPES:
        errors.append("PH-08 API ownership differs")
    controlled = load_json("Docs/CONTROLLED_INPUT.json")
    if controlled.get("phase") not in {"PH-08", "PH-09"} or controlled.get("ph07EntryGate", {}).get("status") != "verified":
        errors.append("controlled input does not bind accepted PH-07")
    disposition = load_json("Governance/RENDERER_KNOWLEDGE_DISPOSITION.json")
    if disposition.get("phase") != "PH-08" or disposition.get("implementationAuthorised") is not True:
        errors.append("knowledge disposition does not authorise PH-08")
    cards = load_json("Governance/RENDERER_OWNERSHIP_CARDS.json")
    if cards.get("phase") != "PH-08":
        errors.append("renderer ownership cards phase differs")
    errors.extend(ph00_check.ownership_card_errors(cards.get("cards", [])))
    return errors


def conformance_errors(root: Path) -> list[str]:
    errors = ph00_check.lint_errors(root)
    errors.extend(ph05_check.manifest_errors(root, ph08_metal_check.PRODUCTION_TARGETS))
    resources = (root / "Sources/VoxeliaStorage/ResourceLedger.swift").read_text(encoding="utf-8")
    performance = (root / "Sources/VoxeliaRendering/RenderPerformanceEvidence.swift").read_text(encoding="utf-8")
    errors.extend(governed_source_errors(
        "ResourceLedger.swift", resources, {"VoxeliaCore"}, RESOURCE_PUBLIC_TYPES,
        ("addingReportingOverflow", "multipliedReportingOverflow", "actor BoundedResourceLedger",
         "resourceBudgetExceeded", "active.removeValue"),
    ))
    errors.extend(governed_source_errors(
        "RenderPerformanceEvidence.swift", performance, {"VoxeliaExecution"},
        PERFORMANCE_PUBLIC_TYPES,
        ("submittedInstant", "completedInstant", "presentedInstant", "nearestRankIndex",
         "p50", "p95", "p99", "minimumSampleCount"),
    ))
    errors.extend(ph08_metal_check.conformance_errors(root))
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
        "schemaVersion": "1.0.0", "recordType": "ph08_static_check",
        "repository": "Raster-Lab/VoxeliaCore", "check": mode,
        "result": "passed" if not errors else "failed", "errorCount": len(errors),
    }, sort_keys=True))
    for error in errors:
        print(error, file=sys.stderr)
    return 0 if not errors else 1


if __name__ == "__main__":
    raise SystemExit(main())
