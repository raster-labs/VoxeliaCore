#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Static PH-07 presentation-observation checks for VoxeliaCore."""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path
from typing import Any

import ph00_check
import ph05_check


ROOT = Path(__file__).resolve().parents[1]
PRESENTATION_PUBLIC_TYPES = {
    "RenderPresentationAuthorityIdentity", "RenderPresentationSurfaceIdentity",
    "RenderPresentedInstant", "RenderPresentationSuppressionReason",
    "RenderPresentationPermit", "RenderPresentationAdmissionDecision",
    "RenderPresentedObservation", "RenderPresentationRecordDecision",
    "RenderPresentationSnapshot", "RenderPresentationAuthority",
    "RenderCadenceObservation",
}
EXPECTED_REQUIREMENTS = {f"REQ-CORE-PH07-{number:03d}" for number in range(1, 10)}
EXPECTED_TESTS = {f"PH07-T{number:03d}" for number in range(1, 18)}
EXPECTED_REFUSALS = {f"VOX-REN-{number:03d}" for number in range(32, 42)}
EXPECTED_IMPLEMENTATION_COMMIT = "325065eac2b5ccdfd13ab8a54172a97d9e255e83"
EXPECTED_IMPLEMENTATION_TREE = "1ba22d1543ceb1d142856008c9151d1a2738e192"
EXPECTED_ENTRY_COMMIT = "e7147ab5e9eb790f9a7ab0665bc3ee905c7c9c12"
EXPECTED_REUSE_HASHES = [
    "d4c704d10861f93b70d060816b198e7381f4f8d50a0263b49674b5cd2723187b",
    "30689d0577f1230ccafdfbfdff2c931bd09ff12acd06f2d499508858b066b02b",
    "26dc8d7f30c34499328ff8502ca47f32d70c561f860a739140b98b57cda8ec67",
    "2bb190fc48a23a965cca1242cc21c7363eada65df61539a5135a877eea360ee6",
    "72c2dc2fb8d60ac991b10d623efe8271f3ed03582dea53b35f03da1b1173529e",
    "f7450dc40c0a09b8853e60aa68c732c6503ef04373bb44fa7a71c3d1eff5a401",
    "1f027759273f21cfbe92f2c3629809026eb13900207c55d59b1e056cc90467c1",
    "e60415e5af7d3db3fbc1cf192f4f31c63cfca4b1f737486f75c94455e872f30c",
    "e97711eb666a97155c4e662403e2b71a9e810c6f27c81202d1aa6439607e1760",
]
PUBLIC_NAME_PATTERN = re.compile(
    r"(?m)^public\s+(?:struct|enum|class|actor|protocol|typealias)\s+([A-Za-z_][A-Za-z0-9_]*)"
)
IMPORT_PATTERN = re.compile(r"(?m)^\s*import\s+([A-Za-z_][A-Za-z0-9_]*)")
PROHIBITED_IMPORTS = {"Metal", "MetalKit", "QuartzCore", "Synchronization", "SwiftUI", "UIKit", "AppKit"}
PROHIBITED_PUBLIC_VERDICT = re.compile(
    r"(?m)^public\s+(?:struct|enum|class|actor|protocol|typealias)\s+\w*(?:Verdict|PassFail|Qualification)\w*"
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


def presentation_source_errors(text: str) -> list[str]:
    errors: list[str] = []
    if not text.startswith("// SPDX-License-Identifier: MIT\n"):
        errors.append("RenderPresentation.swift: missing MIT SPDX identifier")
    if "#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))" not in text:
        errors.append("RenderPresentation.swift: missing Apple OS guard")
    if "#if !arch(arm64)" not in text:
        errors.append("RenderPresentation.swift: missing ARM64 guard")
    imports = set(IMPORT_PATTERN.findall(text))
    if imports != {"VoxeliaCore", "VoxeliaExecution"}:
        errors.append("RenderPresentation.swift: imports outside presentation boundary")
    if imports & PROHIBITED_IMPORTS:
        errors.append("RenderPresentation.swift: imports backend or UI framework")
    if set(PUBLIC_NAME_PATTERN.findall(text)) != PRESENTATION_PUBLIC_TYPES:
        errors.append("PH-07 presentation public type set differs")
    if PROHIBITED_PUBLIC_VERDICT.search(text):
        errors.append("RenderPresentation.swift: publishes a qualification verdict")
    if PROHIBITED_OPERATION.search(text):
        errors.append("RenderPresentation.swift: contains wrapping or trapping operation")
    for fragment in (
        "case belowFloor", "case superseded", "recordPresented",
        "minimumPresentedFrameCount = 17", "presentedInstant", "refreshMultipleHistogram",
    ):
        if fragment not in text:
            errors.append(f"RenderPresentation.swift: missing governed contract {fragment}")
    return errors


def registry_errors(root: Path) -> list[str]:
    errors: list[str] = []
    requirements = load_json("Governance/PH07_REQUIREMENTS.json")
    if requirements.get("entryGate", {}).get("coreCommit") != EXPECTED_ENTRY_COMMIT:
        errors.append("PH-07 accepted entry commit differs")
    requirement_ids = [str(row.get("id", "")) for row in requirements.get("requirements", [])]
    errors.extend(exact_identifier_errors(requirement_ids, EXPECTED_REQUIREMENTS, "PH-07 requirement"))
    trace_rows = load_json("Governance/PH07_TRACEABILITY.json").get("tests", [])
    errors.extend(exact_identifier_errors(
        [str(row.get("id", "")) for row in trace_rows], EXPECTED_TESTS, "PH-07 test"
    ))
    if {str(row.get("requirement", "")) for row in trace_rows} != EXPECTED_REQUIREMENTS:
        errors.append("PH-07 traceability does not cover every requirement")
    refusal_rows = load_json("Governance/PH07_REFUSAL_REGISTRY.json").get("entries", [])
    errors.extend(exact_identifier_errors(
        [str(row.get("code", "")) for row in refusal_rows], EXPECTED_REFUSALS, "PH-07 refusal"
    ))
    rendering_source = (root / "Sources/VoxeliaRendering/RenderingRefusalRegistry.swift").read_text(encoding="utf-8")
    source_codes = {"VOX-REN-" + suffix for suffix in re.findall(r'row\("(\d{3})"', rendering_source)}
    if not EXPECTED_REFUSALS.issubset(source_codes):
        errors.append("PH-07 rendering source refusal codes differ")
    reuse = {str(row.get("id")): row for row in load_json("Governance/REUSE_LEDGER.json").get("entries", [])}
    reuse_row = reuse.get("REUSE-CORE-PH07-001")
    if reuse_row is None or reuse_row.get("sourceCopied") is not False:
        errors.append("controlled PH-07 reuse row is absent or permits source copy")
    elif reuse_row.get("sourceBlobSha256") != EXPECTED_REUSE_HASHES:
        errors.append("controlled PH-07 source identities differ")
    governance = load_json("Governance/PH07_GOVERNANCE.json")
    qualification = load_json("Governance/PH07_LOCAL_QUALIFICATION.json")
    for label, record in (("governance", governance), ("qualification", qualification)):
        if record.get("implementationCommit") != EXPECTED_IMPLEMENTATION_COMMIT:
            errors.append(f"PH-07 {label} implementation commit differs")
        if record.get("implementationTree") != EXPECTED_IMPLEMENTATION_TREE:
            errors.append(f"PH-07 {label} implementation tree differs")
        if record.get("acceptanceClaim") is not False:
            errors.append(f"PH-07 {label} makes an acceptance claim")
    if governance.get("localQualificationComplete") is True:
        gates = qualification.get("gates", [])
        if {str(row.get("name")) for row in gates} != {"lint", "conformance", "build", "test", "platform-probes", "verify"}:
            errors.append("PH-07 local qualification gate set differs")
        if any(row.get("result") != "passed" for row in gates):
            errors.append("PH-07 local qualification contains a failed gate")
        platforms = qualification.get("platforms", [])
        if {str(row.get("name")) for row in platforms} != {"macOS", "iOS", "tvOS", "visionOS"}:
            errors.append("PH-07 local qualification platform set differs")
        if any(row.get("result") != "passed" for row in platforms):
            errors.append("PH-07 local qualification contains a failed platform")
        if qualification.get("sourceStateClean") is not True:
            errors.append("PH-07 local qualification source state was not clean")
    allowlist = load_json("Governance/DEPENDENCY_ALLOWLIST.json")
    if allowlist.get("phase") != "PH-07" or allowlist.get("externalPackages") != []:
        errors.append("PH-07 dependency allowlist differs")
    errors.extend(ph05_check.graph_policy_errors(allowlist.get("productionTargets", {})))
    ownership = load_json("Governance/API_OWNERSHIP.json")
    owned = {name for row in ownership.get("candidateContracts", [])
             if row.get("implementationPhase") == "PH-07" and row.get("implemented") is True
             for name in row.get("publicTypes", [])}
    if ownership.get("phase") != "PH-07" or owned != PRESENTATION_PUBLIC_TYPES:
        errors.append("PH-07 API ownership differs")
    controlled = load_json("Docs/CONTROLLED_INPUT.json")
    if controlled.get("phase") != "PH-07" or controlled.get("ph06EntryGate", {}).get("status") != "verified":
        errors.append("controlled input does not bind accepted PH-06")
    disposition = load_json("Governance/RENDERER_KNOWLEDGE_DISPOSITION.json")
    if disposition.get("phase") != "PH-07" or disposition.get("implementationAuthorised") is not True:
        errors.append("knowledge disposition does not authorise PH-07")
    cards = load_json("Governance/RENDERER_OWNERSHIP_CARDS.json")
    if cards.get("phase") != "PH-07":
        errors.append("renderer ownership cards phase differs")
    errors.extend(ph00_check.ownership_card_errors(cards.get("cards", [])))
    return errors


def conformance_errors(root: Path) -> list[str]:
    errors = ph00_check.lint_errors(root)
    errors.extend(ph05_check.manifest_errors(root))
    text = (root / "Sources/VoxeliaRendering/RenderPresentation.swift").read_text(encoding="utf-8")
    errors.extend(presentation_source_errors(text))
    if list((root / "Sources").rglob("*.metal")):
        errors.append("PH-07 must not contain Metal shader source")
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
        "schemaVersion": "1.0.0", "recordType": "ph07_static_check",
        "repository": "Raster-Lab/VoxeliaCore", "check": mode,
        "result": "passed" if not errors else "failed", "errorCount": len(errors),
    }, sort_keys=True))
    for error in errors:
        print(error, file=sys.stderr)
    return 0 if not errors else 1


if __name__ == "__main__":
    raise SystemExit(main())
