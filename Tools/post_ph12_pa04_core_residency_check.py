#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Fail-closed checks for PA-04 Core residency and render-session work."""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path
from typing import Any

import ph00_check
import post_ph12_direct_presentation_check as direct


ROOT = Path(__file__).resolve().parents[1]
CONTROL_ID = "POST-PH12-2026-08-28-rasteroneimage-adoption-entry-001"
RECORD_ID = "POST-PH12-PA04-CORE-RESIDENCY-SESSION-001"
ENTRY_RECORD = "POST-PH12-PA04-FINAL-ARCHITECTURE-ENTRY-001"
ENTRY_SHA256 = "12aea35ac764a797085125d88f863303e1a4fbe5b1bb5c6bca1c53cbedaad174"
BASE_COMMIT = "dd1e0b70961d8d6fb546a600b3b8e812e1badc44"
REQUIREMENTS = {f"REQ-CORE-PA04-RS-{number:03d}" for number in range(1, 11)}
TESTS = {f"PA04-RS-T{number:03d}" for number in range(1, 17)}
REFUSALS = [
    ("VOX-MTL-028", "residentVolumeForeignHandle", "safety"),
    ("VOX-MTL-029", "residentVolumeEvicted", "operational"),
    ("VOX-MTL-030", "residentVolumeMissing", "operational"),
    ("VOX-MTL-031", "residentVolumeDuplicate", "operational"),
    ("VOX-MTL-032", "residentVolumeBudgetExceeded", "operational"),
    ("VOX-MTL-033", "residentVolumeDeviceMismatch", "safety"),
    ("VOX-MTL-034", "residentVolumeSessionClosed", "operational"),
    ("VOX-MTL-035", "residentVolumeContentMismatch", "safety"),
    ("VOX-MTL-036", "residentVolumeAccountingMismatch", "safety"),
]
PUBLIC_TYPES = {
    "MetalVolumeResidencyIdentity",
    "MetalResidentVolumeHandle",
    "MetalResidentVolumeReplacementPolicy",
    "MetalVolumeEvictionReason",
    "MetalVolumeResidencyState",
    "MetalVolumeEvictionObservation",
    "MetalVolumeResidencySnapshot",
    "MetalVolumeResidency",
    "MetalResidentDirectPresentationObservation",
    "MetalResidentDirectPresentationDecision",
    "MetalRenderSessionState",
    "MetalRenderSessionTimingObservation",
    "MetalRenderSessionFrameObservation",
    "MetalRenderSessionFrameDecision",
    "MetalRenderSessionSnapshot",
    "MetalRenderSession",
}


def load_json(relative: str, root: Path = ROOT) -> Any:
    return json.loads((root / relative).read_text(encoding="utf-8"))


def requirements_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    requirements = load_json(
        "Governance/POST_PH12_PA04_CORE_RESIDENCY_REQUIREMENTS.json", root
    )
    traceability = load_json(
        "Governance/POST_PH12_PA04_CORE_RESIDENCY_TRACEABILITY.json", root
    )
    requirement_rows = requirements.get("requirements", [])
    test_rows = traceability.get("tests", [])
    requirement_ids = [str(row.get("id", "")) for row in requirement_rows]
    test_ids = [str(row.get("id", "")) for row in test_rows]
    for payload, name in ((requirements, "requirement"), (traceability, "traceability")):
        if payload.get("controlId") != CONTROL_ID:
            errors.append(f"PA04 {name} control identifier differs")
        if payload.get("recordId") != RECORD_ID:
            errors.append(f"PA04 {name} record identifier differs")
    if set(requirement_ids) != REQUIREMENTS or len(requirement_ids) != len(REQUIREMENTS):
        errors.append("PA04 requirement identifiers differ or duplicate")
    if set(test_ids) != TESTS or len(test_ids) != len(TESTS):
        errors.append("PA04 traceability identifiers differ or duplicate")
    traced: dict[str, set[str]] = {identifier: set() for identifier in REQUIREMENTS}
    for row in test_rows:
        test_id = str(row.get("id", ""))
        for requirement in row.get("requirements", []):
            if requirement not in traced:
                errors.append(f"{test_id}: unknown PA04 requirement {requirement}")
            else:
                traced[requirement].add(test_id)
    for row in requirement_rows:
        identifier = str(row.get("id", ""))
        if identifier in traced and set(row.get("verification", [])) != traced[identifier]:
            errors.append(f"{identifier}: declared and traced verification differ")
    if any(not rows for rows in traced.values()):
        errors.append("PA04 requirements are not fully covered")
    return errors


def governance_errors(root: Path = ROOT) -> list[str]:
    errors = requirements_errors(root)
    governance = load_json(
        "Governance/POST_PH12_PA04_CORE_RESIDENCY_GOVERNANCE.json", root
    )
    expected = {
        "controlId": CONTROL_ID,
        "recordId": RECORD_ID,
        "finalArchitectureEntryRecord": ENTRY_RECORD,
        "finalArchitectureEntrySha256": ENTRY_SHA256,
        "baseCommit": BASE_COMMIT,
        "implementationBranch": "codex/pa04-resident-render-session",
        "truthState": "implementation_candidate_requires_promotion_not_accepted",
        "sourceRepositoriesUsedAsRuntimeDependencies": [],
        "patientDerivedMaterialUsed": False,
        "acceptanceClaim": False,
        "releaseClaim": False,
    }
    for key, value in expected.items():
        if governance.get(key) != value:
            errors.append(f"PA04 governance field differs: {key}")
    scope = governance.get("scope", {})
    if scope.get("residentVolumeCapacity") != 1:
        errors.append("PA04 residency capacity differs")
    if scope.get("projection") != "orthographic" or scope.get("lighting") != "unlit":
        errors.append("PA04 initial rendering envelope differs")
    if not scope.get("physicalAllocationLifetimeEvidence"):
        errors.append("PA04 physical allocation lifetime evidence is absent")
    if not scope.get("accountingReleaseAfterPhysicalOwnership"):
        errors.append("PA04 physical ownership ordering authority is absent")
    preserved = governance.get("preserved", {})
    expected_preserved = {
        "existingMetalExecuteAPI": True,
        "existingMetalExecutePresentationAPI": True,
        "productCount": 12,
        "externalPackageDependencyCount": 0,
        "platformCount": 4,
        "runtimeShaderCompilationPermitted": False,
        "readbackFallbackPermitted": False,
    }
    for key, value in expected_preserved.items():
        if preserved.get(key) != value:
            errors.append(f"PA04 preserved boundary differs: {key}")
    refusal_rows = load_json(
        "Governance/POST_PH12_PA04_CORE_RESIDENCY_REFUSAL_REGISTRY.json", root
    ).get("entries", [])
    observed_refusals = [
        (row.get("code"), row.get("case"), row.get("severity"))
        for row in refusal_rows
    ]
    if observed_refusals != REFUSALS:
        errors.append("PA04 governed refusal registry differs")
    ownership = load_json("Governance/API_OWNERSHIP.json", root)
    if ownership.get("currentAppendOnlyPhase") != "POST-PH12-PA-04":
        errors.append("PA04 API ownership phase is absent")
    owned = {
        value
        for row in ownership.get("candidateContracts", [])
        if row.get("implementationPhase") == "POST-PH12-PA-04"
        for value in row.get("publicTypes", [])
    }
    if owned != PUBLIC_TYPES:
        errors.append("PA04 public type ownership differs")
    return errors


def ordered_tokens(text: str, tokens: list[str], label: str) -> list[str]:
    position = -1
    for token in tokens:
        next_position = text.find(token, position + 1)
        if next_position < 0:
            return [f"{label} token absent or out of order: {token}"]
        position = next_position
    return []


def implementation_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    residency_path = root / "Sources/VoxeliaMetal/MetalVolumeResidency.swift"
    session_path = root / "Sources/VoxeliaMetal/MetalRenderSession.swift"
    executor_path = root / "Sources/VoxeliaMetal/MetalVolumeExecutor.swift"
    for path in (residency_path, session_path, executor_path):
        if not path.is_file():
            errors.append(f"PA04 source is absent: {path.relative_to(root)}")
    if errors:
        return errors
    residency = residency_path.read_text(encoding="utf-8")
    session = session_path.read_text(encoding="utf-8")
    executor = executor_path.read_text(encoding="utf-8")
    combined = residency + "\n" + session
    for forbidden in [
        "import AppKit", "import UIKit", "import SwiftUI", "import DICOMAdapter",
        "import VoxeliaMedical", "import OneRender", "import RasterOneImage", "import VTK",
    ]:
        if forbidden in combined:
            errors.append(f"PA04 forbidden source dependency present: {forbidden}")
    handle = residency[
        residency.index("public struct MetalResidentVolumeHandle"):
        residency.index("public enum MetalResidentVolumeReplacementPolicy")
    ]
    for forbidden in ["MTLBuffer", "MTLResource", "UnsafePointer", "UnsafeRawPointer"]:
        if forbidden in handle:
            errors.append(f"PA04 public resident handle exposes a resource token: {forbidden}")
    errors.extend(ordered_tokens(
        residency,
        [
            "struct MetalResidentVolumeUseToken",
            "func borrow(",
            "func release(_ useToken:",
            "releasing.buffer = nil",
            "physicalAllocationLifetime.snapshot()",
            "ledger.release(releasing.permit)",
        ],
        "PA04 resident physical-ownership release sequence",
    ))
    resident_execution = executor[
        executor.index("public func executeResidentPresentation"):
        executor.index("private func validate(")
    ]
    resident_outer = resident_execution[
        :resident_execution.index("private func performResidentPresentationWork")
    ]
    resident_helper = resident_execution[
        resident_execution.index("private func performResidentPresentationWork"):
    ]
    errors.extend(ordered_tokens(
        resident_outer,
        [
            "validatePresentation(request)",
            "executionGate.admissionDecision",
            "residency.acquire",
            "ledger.reserve",
            "performResidentPresentationWork",
            "physicalLifetime.snapshot()",
            "ledger.release",
            "residency.release",
        ],
        "PA04 resident presentation ownership sequence",
    ))
    errors.extend(ordered_tokens(
        resident_helper,
        [
            "residency.borrow",
            "renderResidentForPresentation",
            "executionGate.completionDecision",
            "executionGate.outputDecision",
            "presentationAuthority.admit",
            "target.acquire",
            "presentationAuthority.commitForPresentation",
            "unsafe present(",
            "presentationAuthority.recordPresented",
        ],
        "PA04 resident presentation buffer scope",
    ))
    for forbidden in ["outputPixels(", "RenderReadback", ".contents()"]:
        if forbidden in resident_execution:
            errors.append(f"PA04 resident presentation contains readback token: {forbidden}")
    for forbidden in ["ledger.release", "residency.release"]:
        if forbidden in resident_helper:
            errors.append(
                f"PA04 buffer-bearing helper releases accounting authority: {forbidden}"
            )
    errors.extend(ordered_tokens(
        session,
        [
            "LatestWinsExecutionGate",
            "RenderPresentationAuthority",
            "BoundedResourceLedger",
            "MetalVolumeResidency",
            "RenderPolicy",
            "public func submit(",
            "executeResidentPresentation",
            "public func closeAndDrain()",
            "executionGate.close()",
            "waitForDrain()",
            "residency.close()",
        ],
        "PA04 render-session composition",
    ))
    for token in [
        "failedSubmittedFrameTotal",
        "snapshot()).state != .resident",
        "currentResidentVolume = nil",
        "currentResidentVolume == handleBeforeEviction",
        "terminalCloseResult",
        "case .failure(let error) = terminalCloseResult",
        "cumulativeReservedBytes == resources.cumulativeReleasedBytes",
    ]:
        if token not in session:
            errors.append(f"PA04 session state-consistency token absent: {token}")
    for signature in [
        "public func execute(\n    request: RenderRequest",
        "public func executePresentation(\n    scheduled: ScheduledRenderRequest",
    ]:
        if signature not in executor:
            errors.append(f"accepted executor API signature is absent: {signature.splitlines()[0]}")
    registry = (root / "Sources/VoxeliaMetal/MetalRefusalRegistry.swift").read_text(
        encoding="utf-8"
    )
    suffixes = [int(value) for value in re.findall(r'row\("(\d{3})"', registry)]
    if suffixes != list(range(1, 37)):
        errors.append("Metal refusal source is not append-only and contiguous through 036")
    contract = (root / "Sources/VoxeliaMetal/MetalContractError.swift").read_text(
        encoding="utf-8"
    )
    for _, case_name, _ in REFUSALS:
        if f"case {case_name}" not in contract:
            errors.append(f"PA04 refusal case is absent from source: {case_name}")
    tests = "\n".join(
        path.read_text(encoding="utf-8")
        for path in sorted((root / "Tests/VoxeliaCoreFoundationTests").glob("PA04*.swift"))
    )
    for token in [
        "physicalReuseAndStaleSuppression",
        "visiblePhysicalTiming",
        "failedReplacementStateConsistency",
        "replacementEvictionLifetimeOrdering",
        "lifetimePublicationCount == 1",
        "transientPhysicalReleaseCount == 4",
        "cumulativeReservedBytes == released.cumulativeReleasedBytes",
    ]:
        if token not in tests:
            errors.append(f"PA04 required test witness is absent: {token}")
    return errors


def conformance_errors(root: Path = ROOT) -> list[str]:
    errors = direct.conformance_errors(root)
    errors.extend(governance_errors(root))
    errors.extend(implementation_errors(root))
    return errors


def main() -> int:
    mode = sys.argv[1] if len(sys.argv) > 1 else "conformance"
    if mode not in {"lint", "conformance"}:
        print(f"unknown mode: {mode}", file=sys.stderr)
        return 2
    errors = ph00_check.lint_errors(ROOT) if mode == "lint" else conformance_errors(ROOT)
    print(json.dumps({
        "schemaVersion": "1.0.0",
        "recordType": "post_ph12_pa04_core_residency_static_check",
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
