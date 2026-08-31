#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Fail-closed checks for D86 resident-frame parameter packing."""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

import ph00_check


ROOT = Path(__file__).resolve().parents[1]
PROGRAMME_CONTROL_ID = "POST-PH12-2026-08-28-rasteroneimage-adoption-entry-001"
RECORD_ID = "POST-PH12-D86-CORE-RESIDENT-FRAME-PARAMETER-PACKING-001"
BASE_COMMIT = "f55edafcd2fced8b5132c1717597e71abf3da010"
BASE_TREE = "e5f5f60e36b46900fee7e2b9b2fdee6bb8460e24"
IMPLEMENTATION_COMMIT = "dca0a46f277e9aee0f639302efcf9f786b448c52"
IMPLEMENTATION_TREE = "5cea01c91bb70dd72e7ea7d0b012d07c95d1fb7a"
IMPLEMENTATION_BRANCH = "codex/optimize-resident-frame-parameters"
SCHEMA_VERSION = "1.0.0"
REPOSITORY = "Raster-Lab/VoxeliaCore"
GOVERNANCE_RECORD_TYPE = "post_ph12_d86_resident_frame_parameter_packing_governance"
REQUIREMENTS_RECORD_TYPE = "post_ph12_d86_resident_frame_parameter_packing_requirements"
TRACEABILITY_RECORD_TYPE = "post_ph12_d86_resident_frame_parameter_packing_traceability"

GOVERNANCE_PATH = (
    "Governance/POST_PH12_D86_RESIDENT_FRAME_PARAMETER_PACKING_GOVERNANCE.json"
)
REQUIREMENTS_PATH = (
    "Governance/POST_PH12_D86_RESIDENT_FRAME_PARAMETER_PACKING_REQUIREMENTS.json"
)
TRACEABILITY_PATH = (
    "Governance/POST_PH12_D86_RESIDENT_FRAME_PARAMETER_PACKING_TRACEABILITY.json"
)
SOURCE_PATH = "Sources/VoxeliaMetal/MetalVolumeExecutor.swift"
TEST_PATH = (
    "Tests/VoxeliaCoreFoundationTests/"
    "D86MetalResidentFrameParameterPackingTests.swift"
)
SUPERSEDED_WITNESS_PATH = (
    "Tests/VoxeliaCoreFoundationTests/PA04MetalRenderSessionTests.swift"
)
SUPERSEDED_TEST = "PA04MetalRenderSessionTests.visiblePhysicalTiming"
WINDOWED_TESTS = [
    "PostPH12PresentationTargetTests.physicalDirectPresentation",
]
EXACT_XUNIT_TESTS = [
    "D86MetalResidentFrameParameterPackingTests.physicalTwoBufferAllocation",
]
SUPERSEDED_TEST_TITLE = (
    "visible physical session records interactive and settled timing on one allocation"
)
SUPERSESSION_REASON = (
    "Superseded by D86 packed resident-frame parameter allocation witness"
)

EXPECTED_REQUIREMENT_ROWS = [
    {
        "id": "REQ-CORE-D86-RFPP-001",
        "owner": "VoxeliaMetal",
        "statement": (
            "Pack the resident-frame control rows, scene and camera vectors, and count "
            "rows into one shared Metal parameter buffer with checked, non-overlapping "
            "256-byte-aligned regions."
        ),
        "verification": [
            "D86-CORE-RFPP-T001",
            "D86-CORE-RFPP-T002",
            "D86-CORE-RFPP-T003",
            "D86-CORE-RFPP-T004",
            "D86-CORE-RFPP-T005",
            "D86-CORE-RFPP-T008",
        ],
    },
    {
        "id": "REQ-CORE-D86-RFPP-002",
        "owner": "VoxeliaMetal",
        "statement": (
            "Model one shared parameter allocation and one private output allocation "
            "independently with the existing device size model and per-allocation "
            "granularity before resident-frame admission."
        ),
        "verification": ["D86-CORE-RFPP-T006", "D86-CORE-RFPP-T008"],
    },
    {
        "id": "REQ-CORE-D86-RFPP-003",
        "owner": "VoxeliaMetal",
        "statement": (
            "Create exactly two transient MTLBuffer objects through exactly two device "
            "allocation API calls when the two-buffer resident-frame factory completes "
            "successfully, begin probe-counted ownership only after that completion, "
            "balance the tracked ownership on every subsequent terminal path, and keep "
            "reported allocated bytes within the admitted footprint without claiming a "
            "driver-page or throughput result. A partial factory failure is ARC-cleaned "
            "and remains outside the probe-count claim."
        ),
        "verification": ["D86-CORE-RFPP-T007", "D86-CORE-RFPP-T008"],
    },
    {
        "id": "REQ-CORE-D86-RFPP-004",
        "owner": "VoxeliaMetal",
        "statement": (
            "Preserve the governed shader, logical parameter bindings at indices one "
            "through three, presentation count binding and all nonresident execution "
            "behavior while changing only the resident-frame allocation topology."
        ),
        "verification": [
            "D86-CORE-RFPP-T003",
            "D86-CORE-RFPP-T007",
            "D86-CORE-RFPP-T008",
            "D86-CORE-RFPP-T009",
        ],
    },
    {
        "id": "REQ-CORE-D86-RFPP-005",
        "owner": "VoxeliaCore",
        "statement": (
            "Bind the implementation to the exact D83 promoted base and exact two-file "
            "implementation inventory, add no public API, package product, dependency, "
            "platform, refusal or shader delta, and permit only the append-only D86 "
            "closure inventory after the implementation seal."
        ),
        "verification": ["D86-CORE-RFPP-T009", "D86-CORE-RFPP-T012"],
    },
    {
        "id": "REQ-CORE-D86-RFPP-006",
        "owner": "VoxeliaCore",
        "statement": (
            "Keep all historical governance and checker files byte-identical and replay "
            "the complete D83 conformance closure at exact base "
            "f55edafcd2fced8b5132c1717597e71abf3da010 in a disposable no-local clone "
            "rather than on D86 HEAD."
        ),
        "verification": ["D86-CORE-RFPP-T010", "D86-CORE-RFPP-T012"],
    },
    {
        "id": "REQ-CORE-D86-RFPP-007",
        "owner": "VoxeliaCore",
        "statement": (
            "On D86 HEAD, source-disable and skip only the superseded PA04 "
            "four-allocation visible witness by an exact annotation, continue to "
            "isolate the applicable direct-presentation window witness, and run the "
            "deterministic no-window D86 two-MTLBuffer witness both in the normal suite "
            "and as an exact passing single-case xUnit report."
        ),
        "verification": ["D86-CORE-RFPP-T011", "D86-CORE-RFPP-T012"],
    },
    {
        "id": "REQ-CORE-D86-RFPP-008",
        "owner": "VoxeliaCore",
        "statement": (
            "Use synthetic-only committed witnesses, retain renderer-neutral and "
            "domain-neutral boundaries, and record no performance, release, clinical, "
            "patient-use or device-capacity verdict."
        ),
        "verification": [
            "D86-CORE-RFPP-T008",
            "D86-CORE-RFPP-T009",
            "D86-CORE-RFPP-T013",
        ],
    },
]
EXPECTED_TRACE_TEST_ROWS = [
    {
        "id": "D86-CORE-RFPP-T001",
        "requirements": ["REQ-CORE-D86-RFPP-001"],
        "test": "D86MetalResidentFrameParameterPackingTests standardLayout",
    },
    {
        "id": "D86-CORE-RFPP-T002",
        "requirements": ["REQ-CORE-D86-RFPP-001"],
        "test": "D86MetalResidentFrameParameterPackingTests expandedLayout",
    },
    {
        "id": "D86-CORE-RFPP-T003",
        "requirements": ["REQ-CORE-D86-RFPP-001", "REQ-CORE-D86-RFPP-004"],
        "test": (
            "D86MetalResidentFrameParameterPackingTests exactPackedBufferContents reads "
            "exact control, vector and count SIMD rows from the actual shared MTLBuffer "
            "at every governed offset"
        ),
    },
    {
        "id": "D86-CORE-RFPP-T004",
        "requirements": ["REQ-CORE-D86-RFPP-001"],
        "test": "D86MetalResidentFrameParameterPackingTests emptyRegionRefusal",
    },
    {
        "id": "D86-CORE-RFPP-T005",
        "requirements": ["REQ-CORE-D86-RFPP-001"],
        "test": "D86MetalResidentFrameParameterPackingTests overflowRefusal",
    },
    {
        "id": "D86-CORE-RFPP-T006",
        "requirements": ["REQ-CORE-D86-RFPP-002"],
        "test": "D86MetalResidentFrameParameterPackingTests exactTwoAllocationModel",
    },
    {
        "id": "D86-CORE-RFPP-T007",
        "requirements": ["REQ-CORE-D86-RFPP-003", "REQ-CORE-D86-RFPP-004"],
        "test": (
            "D86MetalResidentFrameParameterPackingTests physicalTwoBufferAllocation "
            "deterministic successful-factory physical-Metal object-allocation witness "
            "in the normal suite and an exact-one-case xUnit replay"
        ),
    },
    {
        "id": "D86-CORE-RFPP-T008",
        "requirements": [
            "REQ-CORE-D86-RFPP-001",
            "REQ-CORE-D86-RFPP-002",
            "REQ-CORE-D86-RFPP-003",
            "REQ-CORE-D86-RFPP-004",
            "REQ-CORE-D86-RFPP-008",
        ],
        "test": (
            "D86 fail-closed resident-frame parameter topology, checked-copy, "
            "successful-factory lifetime scope and exact witness-token checker"
        ),
    },
    {
        "id": "D86-CORE-RFPP-T009",
        "requirements": [
            "REQ-CORE-D86-RFPP-004",
            "REQ-CORE-D86-RFPP-005",
            "REQ-CORE-D86-RFPP-008",
        ],
        "test": (
            "exact base, implementation tree, two-file implementation inventory, "
            "public/package/shader immutability and closed product graph checker"
        ),
    },
    {
        "id": "D86-CORE-RFPP-T010",
        "requirements": ["REQ-CORE-D86-RFPP-006"],
        "test": (
            "byte-exact historical governance and checker projection plus detached "
            "no-local D83 base conformance replay"
        ),
    },
    {
        "id": "D86-CORE-RFPP-T011",
        "requirements": ["REQ-CORE-D86-RFPP-007"],
        "test": (
            "D86 source supersession, window-isolation and deterministic "
            "exact-single-case xUnit process-topology checker"
        ),
    },
    {
        "id": "D86-CORE-RFPP-T012",
        "requirements": [
            "REQ-CORE-D86-RFPP-005",
            "REQ-CORE-D86-RFPP-006",
            "REQ-CORE-D86-RFPP-007",
        ],
        "test": (
            "D86 checker mutation suite including inventory, binding, allocation, "
            "witness, history and physical-gate substitutions"
        ),
    },
    {
        "id": "D86-CORE-RFPP-T013",
        "requirements": ["REQ-CORE-D86-RFPP-008"],
        "test": (
            "complete repository verification and disposable fresh-clone "
            "exact-candidate replay before promotion"
        ),
    },
]
EXPECTED_REQUIREMENTS_PAYLOAD = {
    "schemaVersion": SCHEMA_VERSION,
    "recordType": REQUIREMENTS_RECORD_TYPE,
    "repository": REPOSITORY,
    "programmeControlId": PROGRAMME_CONTROL_ID,
    "recordId": RECORD_ID,
    "requirements": EXPECTED_REQUIREMENT_ROWS,
    "acceptanceClaim": False,
    "releaseClaim": False,
}
EXPECTED_TRACEABILITY_PAYLOAD = {
    "schemaVersion": SCHEMA_VERSION,
    "recordType": TRACEABILITY_RECORD_TYPE,
    "repository": REPOSITORY,
    "programmeControlId": PROGRAMME_CONTROL_ID,
    "recordId": RECORD_ID,
    "tests": EXPECTED_TRACE_TEST_ROWS,
    "acceptanceClaim": False,
    "releaseClaim": False,
}
EXPECTED_EXCLUDED = [
    "product workload ceilings or admission decisions",
    "volume data layout or calibration changes",
    "multi-volume residency",
    "out-of-core streaming or bricking",
    "DICOM or medical semantics",
    "application workflow or UI",
    "renderer selection or default changes",
    "runtime fallback",
    "performance or device-capacity verdicts",
    "release or patient-use qualification",
]
REQUIREMENTS = {row["id"] for row in EXPECTED_REQUIREMENT_ROWS}
TESTS = {row["id"] for row in EXPECTED_TRACE_TEST_ROWS}
IMPLEMENTATION_INVENTORY = {
    ("M", SOURCE_PATH),
    ("A", TEST_PATH),
}
EXPECTED_CLOSURE_INVENTORY = {
    ("M", "AGENTS.md"),
    ("A", GOVERNANCE_PATH),
    ("A", REQUIREMENTS_PATH),
    ("A", TRACEABILITY_PATH),
    ("M", "Scripts/conformance.sh"),
    ("M", "Scripts/lint.sh"),
    ("M", "Scripts/test.sh"),
    ("M", SUPERSEDED_WITNESS_PATH),
    ("A", "Tools/Tests/test_post_ph12_d86_resident_frame_parameter_packing_check.py"),
    ("A", "Tools/post_ph12_d86_resident_frame_parameter_packing_check.py"),
}


def load_json(relative: str, root: Path = ROOT) -> Any:
    return json.loads((root / relative).read_text(encoding="utf-8"))


def command(
    root: Path,
    *arguments: str,
    environment: dict[str, str] | None = None,
) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run(
        arguments,
        cwd=root,
        env=environment,
        capture_output=True,
        check=False,
    )


def revision_bytes(root: Path, revision: str, relative: str) -> bytes | None:
    result = command(root, "git", "show", f"{revision}:{relative}")
    return None if result.returncode else result.stdout


def requirements_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    requirements = load_json(REQUIREMENTS_PATH, root)
    traceability = load_json(TRACEABILITY_PATH, root)
    if requirements != EXPECTED_REQUIREMENTS_PAYLOAD:
        errors.append("D86 parameter packing requirements payload differs")
    if traceability != EXPECTED_TRACEABILITY_PAYLOAD:
        errors.append("D86 parameter packing traceability payload differs")
    for payload, label in ((requirements, "requirements"), (traceability, "traceability")):
        if payload.get("programmeControlId") != PROGRAMME_CONTROL_ID:
            errors.append(f"D86 parameter packing {label} programme control differs")
        if payload.get("recordId") != RECORD_ID:
            errors.append(f"D86 parameter packing {label} record identifier differs")
        if payload.get("acceptanceClaim") is not False:
            errors.append(f"D86 parameter packing {label} acceptance claim differs")
        if payload.get("releaseClaim") is not False:
            errors.append(f"D86 parameter packing {label} release claim differs")

    requirement_rows = requirements.get("requirements", [])
    test_rows = traceability.get("tests", [])
    requirement_ids = [str(row.get("id", "")) for row in requirement_rows]
    test_ids = [str(row.get("id", "")) for row in test_rows]
    if set(requirement_ids) != REQUIREMENTS or len(requirement_ids) != len(REQUIREMENTS):
        errors.append("D86 parameter packing requirement identifiers differ or duplicate")
    if set(test_ids) != TESTS or len(test_ids) != len(TESTS):
        errors.append("D86 parameter packing test identifiers differ or duplicate")

    traced: dict[str, set[str]] = {identifier: set() for identifier in REQUIREMENTS}
    for row in test_rows:
        test_id = str(row.get("id", ""))
        for requirement in row.get("requirements", []):
            if requirement not in traced:
                errors.append(f"{test_id}: unknown D86 parameter packing requirement")
            else:
                traced[requirement].add(test_id)
    for row in requirement_rows:
        identifier = str(row.get("id", ""))
        if identifier in traced and set(row.get("verification", [])) != traced[identifier]:
            errors.append(f"{identifier}: declared and traced verification differ")
    if any(not witnesses for witnesses in traced.values()):
        errors.append("D86 parameter packing requirements are not fully covered")
    return errors


def governance_errors(root: Path = ROOT) -> list[str]:
    errors = requirements_errors(root)
    governance = load_json(GOVERNANCE_PATH, root)
    expected = {
        "schemaVersion": SCHEMA_VERSION,
        "recordType": GOVERNANCE_RECORD_TYPE,
        "repository": REPOSITORY,
        "programmeControlId": PROGRAMME_CONTROL_ID,
        "recordId": RECORD_ID,
        "truthState": (
            "resident_frame_parameter_packing_candidate_requires_qualification_and_promotion"
        ),
        "sourceRepositoriesUsedAsRuntimeDependencies": [],
        "patientDerivedMaterialUsed": False,
        "protectedRealImageMaterialUsed": False,
        "acceptanceClaim": False,
        "mainMergeClaim": False,
        "tagClaim": False,
        "releaseClaim": False,
        "clinicalClaim": False,
        "patientUseClaim": False,
    }
    for key, value in expected.items():
        if governance.get(key) != value:
            errors.append(f"D86 parameter packing governance field differs: {key}")
    if governance.get("base") != {"commit": BASE_COMMIT, "tree": BASE_TREE}:
        errors.append("D86 parameter packing base binding differs")
    if governance.get("implementation") != {
        "branch": IMPLEMENTATION_BRANCH,
        "commit": IMPLEMENTATION_COMMIT,
        "tree": IMPLEMENTATION_TREE,
    }:
        errors.append("D86 parameter packing implementation binding differs")

    expected_scope = {
        "publicAPIAdded": False,
        "publicAPIChanged": False,
        "refusalAdded": False,
        "shaderChanged": False,
        "packageTopologyChanged": False,
        "residentVolumeCapacityChanged": False,
        "productCapacityPolicyCreated": False,
        "residentFrameParameterMTLBufferObjectAllocationCount": 1,
        "residentFrameOutputMTLBufferObjectAllocationCount": 1,
        "residentFrameTransientMTLBufferObjectAllocationCount": 2,
        "supersededResidentFrameTransientMTLBufferObjectAllocationCount": 4,
        "packedParameterRegions": [
            "transfer-function control rows",
            "scene and camera vectors",
            "volume and viewport counts",
        ],
        "parameterRegionAlignmentBytes": 256,
        "logicalShaderBufferBindingsPreserved": [1, 2, 3],
        "presentationCountOffsetPreserved": True,
        "residentFramePreflightModelsExactlyTwoAllocations": True,
        "successfulFactoryLifetimeProbeTracksExactlyTwoMTLBufferObjects": True,
        "partialFactoryFailureOutsideProbeCountClaim": True,
        "actualAllocationRemainsWithinAccountedFootprint": True,
        "driverPhysicalPageAllocationCountClaimed": False,
        "throughputVerdictRecorded": False,
        "latencyVerdictRecorded": False,
        "nonresidentExecutionChanged": False,
        "nonresidentPresentationChanged": False,
        "performanceVerdictRecorded": False,
    }
    if governance.get("scope") != expected_scope:
        errors.append("D86 parameter packing scope differs")
    if governance.get("historicalReplay") != {
        "exactD83BaseCommit": BASE_COMMIT,
        "disposableNoLocalCloneRequired": True,
        "d83ConformanceRunsOnlyAtExactBase": True,
        "historicalGovernanceByteForByte": True,
        "historicalCheckerFilesByteForByte": True,
    }:
        errors.append("D86 parameter packing historical replay contract differs")
    if governance.get("testProcessTopology") != {
        "supersededOnD86Head": [SUPERSEDED_TEST],
        "sourceDisabledByExactAnnotation": SUPERSEDED_TEST,
        "windowIsolatedOnD86Head": WINDOWED_TESTS,
        "normalSuiteAndExactXUnitOnD86Head": EXACT_XUNIT_TESTS,
        "d86WindowRequired": False,
        "exactSingleCaseXUnitRequired": True,
        "zeroMatchFilterPassPermitted": False,
    }:
        errors.append("D86 parameter packing physical-test topology differs")
    expected_preserved = {
        "d83PromotedBaseIsImmutable": True,
        "existingPublicContracts": True,
        "existingMetalExecuteAPI": True,
        "existingMetalExecutePresentationAPI": True,
        "existingResidentPublicAPI": True,
        "productCount": 12,
        "externalPackageDependencyCount": 0,
        "platformCount": 4,
        "strictMemorySafety": True,
        "runtimeShaderCompilationPermitted": False,
        "readbackFallbackPermitted": False,
        "syntheticOnlyCommittedTests": True,
    }
    if governance.get("preserved") != expected_preserved:
        errors.append("D86 parameter packing preserved boundary differs")
    if governance.get("excluded") != EXPECTED_EXCLUDED:
        errors.append("D86 parameter packing excluded boundary differs")
    expected_keys = {
        "schemaVersion",
        "recordType",
        "repository",
        "programmeControlId",
        "recordId",
        "base",
        "implementation",
        "truthState",
        "scope",
        "historicalReplay",
        "testProcessTopology",
        "preserved",
        "excluded",
        "sourceRepositoriesUsedAsRuntimeDependencies",
        "patientDerivedMaterialUsed",
        "protectedRealImageMaterialUsed",
        "acceptanceClaim",
        "mainMergeClaim",
        "tagClaim",
        "releaseClaim",
        "clinicalClaim",
        "patientUseClaim",
    }
    if set(governance) != expected_keys:
        errors.append("D86 parameter packing governance field inventory differs")
    return errors


def parse_name_status(output: bytes) -> tuple[set[tuple[str, str]], list[str]]:
    inventory: set[tuple[str, str]] = set()
    errors: list[str] = []
    for line in output.decode("utf-8").splitlines():
        fields = line.split("\t")
        if len(fields) < 2:
            errors.append("D86 parameter packing inventory row is malformed")
            continue
        status = fields[0]
        path = fields[-1]
        if status.startswith(("D", "R", "C")):
            errors.append(f"D86 parameter packing deletes, renames or copies: {path}")
        inventory.add((status[0], path))
    return inventory, errors


def implementation_binding_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    for label, revision, expected_tree in (
        ("base", BASE_COMMIT, BASE_TREE),
        ("implementation", IMPLEMENTATION_COMMIT, IMPLEMENTATION_TREE),
    ):
        tree = command(root, "git", "rev-parse", f"{revision}^{{tree}}")
        if tree.returncode or tree.stdout.decode().strip() != expected_tree:
            errors.append(f"D86 parameter packing {label} commit/tree differs")
    parent = command(root, "git", "rev-parse", f"{IMPLEMENTATION_COMMIT}^")
    if parent.returncode or parent.stdout.decode().strip() != BASE_COMMIT:
        errors.append("D86 parameter packing implementation parent differs")
    for label, revision in (("base", BASE_COMMIT), ("implementation", IMPLEMENTATION_COMMIT)):
        if command(root, "git", "merge-base", "--is-ancestor", revision, "HEAD").returncode:
            errors.append(f"D86 parameter packing HEAD does not retain {label}")

    changed = command(root, "git", "diff", "--name-status", BASE_COMMIT, IMPLEMENTATION_COMMIT)
    if changed.returncode:
        errors.append("D86 parameter packing implementation inventory is unavailable")
    else:
        observed, parse_errors = parse_name_status(changed.stdout)
        errors.extend(parse_errors)
        if observed != IMPLEMENTATION_INVENTORY:
            errors.append("D86 parameter packing implementation inventory differs")

    for relative in (SOURCE_PATH, TEST_PATH):
        sealed = revision_bytes(root, IMPLEMENTATION_COMMIT, relative)
        current = root / relative
        if sealed is None or not current.is_file() or current.read_bytes() != sealed:
            errors.append(f"D86 parameter packing sealed implementation changed: {relative}")
    return errors


def effective_closure_inventory(root: Path) -> tuple[set[tuple[str, str]], list[str]]:
    statuses: dict[str, str] = {}
    errors: list[str] = []

    def record(status: str, path: str) -> None:
        normalized = status[0]
        if normalized in {"D", "R", "C"}:
            errors.append(f"D86 parameter packing closure deletes, renames or copies: {path}")
            return
        previous = statuses.get(path)
        if previous is None or previous == normalized:
            statuses[path] = normalized
        elif "A" in {previous, normalized} and "M" in {previous, normalized}:
            statuses[path] = "A"
        else:
            errors.append(f"D86 parameter packing closure status conflicts: {path}")

    for arguments in (
        ("git", "diff", "--name-status", IMPLEMENTATION_COMMIT, "HEAD"),
        ("git", "diff", "--cached", "--name-status"),
        ("git", "diff", "--name-status"),
    ):
        result = command(root, *arguments)
        if result.returncode:
            errors.append("D86 parameter packing closure inventory is unavailable")
            continue
        observed, parse_errors = parse_name_status(result.stdout)
        errors.extend(parse_errors)
        for status, path in observed:
            record(status, path)
    untracked = command(root, "git", "ls-files", "--others", "--exclude-standard")
    if untracked.returncode:
        errors.append("D86 parameter packing untracked inventory is unavailable")
    else:
        for path in untracked.stdout.decode("utf-8").splitlines():
            record("A", path)
    return {(status, path) for path, status in statuses.items()}, errors


def closure_inventory_errors(root: Path = ROOT) -> list[str]:
    observed, errors = effective_closure_inventory(root)
    if observed != EXPECTED_CLOSURE_INVENTORY:
        missing = sorted(EXPECTED_CLOSURE_INVENTORY - observed)
        unexpected = sorted(observed - EXPECTED_CLOSURE_INVENTORY)
        if missing:
            errors.append(f"D86 parameter packing closure inventory missing: {missing}")
        if unexpected:
            errors.append(f"D86 parameter packing closure inventory unexpected: {unexpected}")
    return errors


def historical_paths(root: Path, directory: str) -> list[str] | None:
    result = command(root, "git", "ls-tree", "-r", "--name-only", BASE_COMMIT, "--", directory)
    if result.returncode:
        return None
    return [line for line in result.stdout.decode("utf-8").splitlines() if line]


def historical_file_projection_errors(
    base: bytes | None,
    current: bytes | None,
    label: str,
) -> list[str]:
    if base is None or current is None or current != base:
        return [f"D86 parameter packing historical {label} file differs"]
    return []


def historical_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    governance_paths = historical_paths(root, "Governance")
    tool_paths = historical_paths(root, "Tools")
    if governance_paths is None or tool_paths is None:
        return ["D86 parameter packing historical inventory is unavailable"]
    for label, paths in (("governance", governance_paths), ("checker", tool_paths)):
        for relative in paths:
            base = revision_bytes(root, BASE_COMMIT, relative)
            current = root / relative
            current_bytes = current.read_bytes() if current.is_file() else None
            errors.extend(
                historical_file_projection_errors(base, current_bytes, f"{label}: {relative}")
            )

    base_agents = revision_bytes(root, BASE_COMMIT, "AGENTS.md")
    agents = root / "AGENTS.md"
    if base_agents is None or not agents.is_file() or not agents.read_bytes().startswith(base_agents):
        errors.append("D86 parameter packing AGENTS authority is not append-only")
    elif agents.read_text(encoding="utf-8").count(
        "## D86 resident-frame parameter-packing successor"
    ) != 1:
        errors.append("D86 parameter packing AGENTS successor authority differs")
    else:
        errors.extend(ordered_tokens(
            agents.read_text(encoding="utf-8"),
            [
                "## D86 resident-frame parameter-packing successor",
                BASE_COMMIT,
                BASE_TREE,
                IMPLEMENTATION_BRANCH,
                IMPLEMENTATION_COMMIT,
                IMPLEMENTATION_TREE,
                SOURCE_PATH,
                TEST_PATH,
                "exactly two `MTLBuffer` objects created by exactly two",
                "factory\n  completes successfully",
                "A partial factory failure is",
                "D86 makes no claim about",
                "driver or VM physical-page",
                "disposable `--no-local` detached clone",
                SUPERSESSION_REASON,
                "D86MetalResidentFrameParameterPackingTests.physicalTwoBufferAllocation",
                "Add no public API",
            ],
            "D86 parameter packing AGENTS authority",
        ))
    return errors


def historical_replay_errors(root: Path = ROOT) -> list[str]:
    with tempfile.TemporaryDirectory(prefix="voxelia-d86-d83-base-replay-") as directory:
        replay = Path(directory) / "repository"
        clone = command(
            root,
            "git",
            "clone",
            "--quiet",
            "--no-local",
            "--no-checkout",
            str(root),
            str(replay),
        )
        if clone.returncode:
            return ["D86 parameter packing D83 base no-local clone failed"]
        checkout = command(replay, "git", "checkout", "--quiet", "--detach", BASE_COMMIT)
        if checkout.returncode:
            return ["D86 parameter packing D83 base detached checkout failed"]
        exact = command(replay, "git", "rev-parse", "HEAD")
        if exact.returncode or exact.stdout.decode().strip() != BASE_COMMIT:
            return ["D86 parameter packing D83 base replay revision differs"]
        environment = os.environ.copy()
        environment["DEVELOPER_DIR"] = environment.get(
            "DEVELOPER_DIR", "/Applications/Xcode-26.2.app/Contents/Developer"
        )
        replay_check = command(
            replay,
            "./Scripts/conformance.sh",
            environment=environment,
        )
        if replay_check.returncode:
            return ["D86 parameter packing exact D83 base conformance replay failed"]
    return []


def public_api_delta_errors(delta: str) -> list[str]:
    for line in delta.splitlines():
        if not line.startswith(("+", "-")) or line.startswith(("+++", "---")):
            continue
        if re.search(r"\b(public|open|package)\b|@(inlinable|usableFromInline)", line):
            return ["D86 parameter packing public declaration delta is present"]
    return []


def public_package_shader_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    package = root / "Package.swift"
    base_package = revision_bytes(root, BASE_COMMIT, "Package.swift")
    if base_package is None or not package.is_file() or package.read_bytes() != base_package:
        errors.append("D86 parameter packing Package.swift differs from the exact base")
    else:
        package_text = package.read_text(encoding="utf-8")
        if package_text.count(".library(") != 12 or "dependencies: []" not in package_text:
            errors.append("D86 parameter packing closed package graph differs")
        for token in (
            ".macOS(.v15)",
            ".iOS(.v18)",
            ".tvOS(.v18)",
            ".visionOS(.v2)",
            "swiftLanguageModes: [.v6]",
        ):
            if token not in package_text:
                errors.append(f"D86 parameter packing package token is absent: {token}")

    shader_paths = historical_paths(root, "Shaders")
    if shader_paths is None:
        errors.append("D86 parameter packing shader inventory is unavailable")
    else:
        current_shader_paths = sorted(
            str(path.relative_to(root)) for path in (root / "Shaders").rglob("*") if path.is_file()
        )
        if current_shader_paths != shader_paths:
            errors.append("D86 parameter packing shader inventory differs")
        for relative in shader_paths:
            base = revision_bytes(root, BASE_COMMIT, relative)
            current = root / relative
            if base is None or not current.is_file() or current.read_bytes() != base:
                errors.append(f"D86 parameter packing governed shader differs: {relative}")

    delta = command(
        root,
        "git",
        "diff",
        "--unified=0",
        BASE_COMMIT,
        IMPLEMENTATION_COMMIT,
        "--",
        SOURCE_PATH,
    )
    if delta.returncode:
        errors.append("D86 parameter packing public-API delta is unavailable")
    else:
        errors.extend(public_api_delta_errors(delta.stdout.decode("utf-8")))
    return errors


def between(text: str, start: str, end: str) -> str | None:
    start_index = text.find(start)
    if start_index < 0:
        return None
    end_index = text.find(end, start_index + len(start))
    if end_index < 0:
        return None
    return text[start_index:end_index]


def ordered_tokens(text: str, tokens: list[str], label: str) -> list[str]:
    position = -1
    for token in tokens:
        next_position = text.find(token, position + 1)
        if next_position < 0:
            return [f"{label} token absent or out of order: {token}"]
        position = next_position
    return []


def source_errors(source: str) -> list[str]:
    errors: list[str] = []
    frame = between(
        source,
        "private final class PreparedPresentationFrame",
        "private struct PreparedResidentExecution",
    )
    transient = between(
        source,
        "private struct ResidentPresentationTransientBuffers",
        "private struct ResidentPresentationFacts",
    )
    model = between(
        source,
        "private func modeledResidentFrameResourceBytes(",
        "nonisolated static func residentPresentationParameterLayout(",
    )
    layout = between(
        source,
        "nonisolated static func residentPresentationParameterLayout(",
        "nonisolated static func roundedAllocationBytes(",
    )
    render = between(
        source,
        "private func renderResidentForPresentation(",
        "private func present(",
    )
    present = between(source, "private func present(", "private func gpuDuration(")
    factory = between(
        source,
        "private func makeResidentPresentationTransientBuffers(",
        "#if DEBUG",
    )
    debug_witness = between(
        source,
        "func residentPresentationTransientAllocationWitness(",
        "#endif",
    )
    packing = between(
        source,
        "nonisolated static func copyResidentPresentationParameters(",
        "nonisolated private static func copy<Element>(",
    )
    copy = between(
        source,
        "nonisolated private static func copy<Element>(",
        "private func makeBuffer<Element>(",
    )
    sections = {
        "frame lifetime": frame,
        "transient buffer ownership": transient,
        "preflight model": model,
        "parameter layout": layout,
        "resident render": render,
        "presentation": present,
        "transient buffer factory": factory,
        "deterministic allocation witness": debug_witness,
        "shared parameter packing": packing,
        "checked copy": copy,
    }
    for label, section in sections.items():
        if section is None:
            errors.append(f"D86 parameter packing {label} section is absent")
    if errors:
        return errors
    assert frame is not None and transient is not None
    assert model is not None and layout is not None
    assert render is not None and present is not None
    assert factory is not None and debug_witness is not None
    assert packing is not None and copy is not None

    errors.extend(ordered_tokens(frame, [
        "let countBufferOffset: Int",
        "private let physicalAllocationLifetime: MetalTransientAllocationLifetime?",
        "self.countBufferOffset = countBufferOffset",
        "self.physicalAllocationLifetime = physicalAllocationLifetime",
        "private final class MetalTransientAllocationLifetime",
        "probe.acquire(allocationCount: allocationCount)",
        "probe.release(allocationCount: allocationCount)",
    ], "D86 parameter packing retained frame lifetime"))
    for forbidden in ("retainedBuffers", "trackedAllocationCount"):
        if forbidden in frame:
            errors.append(f"D86 parameter packing legacy lifetime token remains: {forbidden}")
    errors.extend(ordered_tokens(transient, [
        "private struct ResidentPresentationTransientBuffers",
        "let parameterBuffer: any MTLBuffer",
        "let outputBuffer: any MTLBuffer",
        "let physicalAllocationLifetime: MetalTransientAllocationLifetime",
        "#if DEBUG",
        "struct ResidentPresentationTransientAllocationWitness",
        "let actualAllocatedBytes: UInt64",
        "let liveAllocationCount: Int",
        "let highWaterAllocationCount: Int",
        "let lifetimeAllocationCount: UInt64",
        "let releasedLiveAllocationCount: Int",
        "let lifetimeReleaseCount: UInt64",
        "let hasAccountingViolation: Bool",
        "#endif",
    ], "D86 parameter packing transient ownership and DEBUG witness"))

    if model.count(".storageModeShared") != 1 or model.count(".storageModePrivate") != 1:
        errors.append("D86 parameter packing preflight does not model exactly two allocations")
    errors.extend(ordered_tokens(model, [
        "(shape.parameterLayout.byteCount, .storageModeShared)",
        "(shape.outputByteCount, .storageModePrivate)",
        "device.heapBufferSizeAndAlign(",
        "Self.roundedAllocationBytes(",
        "total.addingReportingOverflow(reserved)",
    ], "D86 parameter packing two-allocation preflight"))
    for forbidden in ("shape.controlRowCount", "shape.vectorRowCount", "shape.countRowCount"):
        if forbidden in model:
            errors.append(f"D86 parameter packing independent parameter model remains: {forbidden}")

    errors.extend(ordered_tokens(layout, [
        "let alignment = 256",
        "let controlByteCount = try checkedPositiveProduct(",
        "let vectorByteCount = try checkedPositiveProduct(",
        "let countByteCount = try checkedPositiveProduct(",
        "let vectorsOffset = try alignedOffset(controlByteCount, alignment: alignment)",
        "let countsUnaligned = try checkedSum(vectorsOffset, vectorByteCount)",
        "let countsOffset = try alignedOffset(countsUnaligned, alignment: alignment)",
        "controlRowsOffset: 0",
        "vectorsOffset: vectorsOffset",
        "countsOffset: countsOffset",
        "byteCount: try checkedSum(countsOffset, countByteCount)",
        "multipliedReportingOverflow(by: stride)",
        "addingReportingOverflow(rhs)",
        "let adjusted = try checkedSum(offset, adjustment)",
    ], "D86 parameter packing checked aligned layout"))
    if layout.count("throw MetalContractError.resourceSizeOverflow") < 3:
        errors.append("D86 parameter packing layout refusals differ")

    errors.extend(ordered_tokens(render, [
        "prepared.controlRows.count == allocationShape.controlRowCount",
        "prepared.vectors.count == allocationShape.vectorRowCount",
        "prepared.counts.count == allocationShape.countRowCount",
        "let transientBuffers = try unsafe makeResidentPresentationTransientBuffers(",
        "parameterByteCount: parameterLayout.byteCount",
        "outputByteCount: allocationShape.outputByteCount",
        "physicalLifetime: physicalLifetime",
        "let parameterBuffer = transientBuffers.parameterBuffer",
        "let outputBuffer = transientBuffers.outputBuffer",
        "try unsafe Self.copyResidentPresentationParameters(",
        "controlRows: prepared.controlRows",
        "vectors: prepared.vectors",
        "counts: prepared.counts",
        "to: parameterBuffer",
        "layout: parameterLayout",
        "parameterBuffer, outputBuffer",
        "actualAllocated <= permit.footprint.accountedBytes",
        "parameterLayout.controlRowsOffset",
        "index: 1",
        "parameterLayout.vectorsOffset",
        "index: 2",
        "parameterLayout.countsOffset",
        "index: 3",
        "countBuffer: parameterBuffer",
        "countBufferOffset: parameterLayout.countsOffset",
        "physicalAllocationLifetime: transientBuffers.physicalAllocationLifetime",
    ], "D86 parameter packing resident execution"))
    for forbidden in (
        "let controlBuffer =",
        "let vectorBuffer =",
        "let countBuffer =",
        "retainedBuffers:",
        "device.makeBuffer(",
    ):
        if forbidden in render:
            errors.append(f"D86 parameter packing legacy resident allocation remains: {forbidden}")

    if factory.count("device.makeBuffer(") != 2:
        errors.append("D86 parameter packing transient MTLBuffer factory call count differs")
    errors.extend(ordered_tokens(factory, [
        "parameterByteCount > 0",
        "outputByteCount > 0",
        "let parameterBuffer = device.makeBuffer(",
        "length: parameterByteCount",
        "options: .storageModeShared",
        "let outputBuffer = device.makeBuffer(",
        "length: outputByteCount",
        "options: .storageModePrivate",
        "throw MetalContractError.resourceAllocationFailed",
        "ResidentPresentationTransientBuffers(",
        "parameterBuffer: parameterBuffer",
        "outputBuffer: outputBuffer",
        "physicalAllocationLifetime: MetalTransientAllocationLifetime(",
        "probe: physicalLifetime",
        "allocationCount: 2",
    ], "D86 parameter packing two-MTLBuffer object factory"))
    if "allocationCount: 4" in factory:
        errors.append("D86 parameter packing legacy four-object lifetime remains")

    errors.extend(ordered_tokens(debug_witness, [
        "let probe = MetalPhysicalAllocationLifetimeProbe()",
        "try autoreleasepool",
        "makeResidentPresentationTransientBuffers(",
        "parameterByteCount: parameterByteCount",
        "outputByteCount: outputByteCount",
        "physicalLifetime: probe",
        "buffers.parameterBuffer, buffers.outputBuffer",
        "lifetime: probe.snapshot()",
        "let released = probe.snapshot()",
        "liveAllocationCount: observed.lifetime.liveAllocationCount",
        "highWaterAllocationCount: observed.lifetime.highWaterAllocationCount",
        "lifetimeAllocationCount: observed.lifetime.lifetimeAllocationCount",
        "releasedLiveAllocationCount: released.liveAllocationCount",
        "lifetimeReleaseCount: released.lifetimeReleaseCount",
    ], "D86 parameter packing deterministic physical-Metal object witness"))

    errors.extend(ordered_tokens(packing, [
        "controlRows: [SIMD4<Float>]",
        "vectors: [SIMD4<Float>]",
        "counts: [SIMD4<UInt32>]",
        "try unsafe copy(",
        "controlRows",
        "offset: layout.controlRowsOffset",
        "try unsafe copy(",
        "vectors",
        "offset: layout.vectorsOffset",
        "try unsafe copy(",
        "counts",
        "offset: layout.countsOffset",
    ], "D86 parameter packing shared production/test copier"))

    errors.extend(ordered_tokens(present, [
        "encoder.setFragmentBuffer(frame.outputBuffer, offset: 0, index: 0)",
        "frame.countBuffer",
        "offset: frame.countBufferOffset",
        "index: 1",
    ], "D86 parameter packing presentation count binding"))
    errors.extend(ordered_tokens(copy, [
        "let byteCount = try Self.checkedPositiveProduct(",
        "offset.addingReportingOverflow(byteCount)",
        "offset >= 0",
        "endOffset <= buffer.length",
        "values.withUnsafeBytes",
        "bytes.count == byteCount",
        "buffer.contents().advanced(by: offset).copyMemory(",
        "byteCount: byteCount",
        "throw MetalContractError.resourceAllocationFailed",
    ], "D86 parameter packing checked parameter copy"))
    for forbidden in (
        "import AppKit",
        "import UIKit",
        "import SwiftUI",
        "import DICOMAdapter",
        "import VoxeliaMedical",
        "import RasterOneImage",
        "import OneRender",
        "import VTK",
    ):
        if forbidden in source:
            errors.append(f"D86 parameter packing forbidden source dependency present: {forbidden}")
    return errors


def test_witness_errors(tests: str) -> list[str]:
    errors: list[str] = []
    if tests.count("@Test(") != 7:
        errors.append("D86 parameter packing test count differs")
    for token in (
        '@Suite("D86 Metal resident-frame parameter packing", .serialized)',
        "func standardLayout() throws",
        "layout.vectorsOffset == 256",
        "layout.countsOffset == 512",
        "layout.byteCount == 544",
        "func expandedLayout() throws",
        "layout.vectorsOffset == 768",
        "layout.countsOffset == 1_024",
        "layout.byteCount == 1_056",
        "func exactPackedBufferContents() throws",
        "device.makeBuffer(",
        "options: .storageModeShared",
        "MetalVolumeExecutor.copyResidentPresentationParameters(",
        "offset: layout.controlRowsOffset",
        "as: SIMD4<Float>.self",
        ") == controlRows",
        "offset: layout.vectorsOffset",
        ") == vectors",
        "offset: layout.countsOffset",
        "as: SIMD4<UInt32>.self",
        ") == counts",
        "func emptyRegionRefusal()",
        "func overflowRefusal()",
        "MetalContractError.resourceSizeOverflow",
        "controlRowCount: Int.max",
        "func exactTwoAllocationModel() async throws",
        "parameterBytes",
        "outputBytes",
        "perAllocationGranularityBytes: granularity",
        "actual == expected",
        "func physicalTwoBufferAllocation() async throws",
        "residentPresentationTransientAllocationWitness(",
        "witness.actualAllocatedBytes > 0",
        "witness.liveAllocationCount == 2",
        "witness.highWaterAllocationCount == 2",
        "witness.lifetimeAllocationCount == 2",
        "witness.releasedLiveAllocationCount == 0",
        "witness.lifetimeReleaseCount == 2",
        "!witness.hasAccountingViolation",
    ):
        if token not in tests:
            errors.append(f"D86 parameter packing test witness is absent: {token}")
    for forbidden in (
        "/Users/",
        "BEGIN OPENSSH PRIVATE KEY",
        "BEGIN RSA PRIVATE KEY",
        "import DICOMAdapter",
        "import VoxeliaMedical",
        "import AppKit",
        "import QuartzCore",
        "NSWindow",
        "CAMetalLayer",
        "patient",
        "Patient",
    ):
        if forbidden in tests:
            errors.append(f"D86 parameter packing test contains protected token: {forbidden}")
    if not tests.startswith("// SPDX-License-Identifier: MIT\n"):
        errors.append("D86 parameter packing test SPDX identifier is absent")
    return errors


def superseded_witness_projection_errors(base: str, current: str) -> list[str]:
    original = f'  @Test("{SUPERSEDED_TEST_TITLE}")'
    replacement = (
        "  @Test(\n"
        f'    "{SUPERSEDED_TEST_TITLE}",\n'
        f'    .disabled("{SUPERSESSION_REASON}")\n'
        "  )"
    )
    if base.count(original) != 1 or replacement in base:
        return ["D86 parameter packing superseded witness base annotation differs"]
    expected = base.replace(original, replacement, 1)
    errors: list[str] = []
    if current != expected:
        errors.append("D86 parameter packing superseded witness projection differs")
    if current.count(SUPERSESSION_REASON) != 1:
        errors.append("D86 parameter packing supersession annotation count differs")
    if current.count("transientPhysicalAllocationCount == 4") != 2:
        errors.append("D86 parameter packing historical four-allocation assertions differ")
    return errors


def parse_shell_array(script: str, name: str) -> list[str] | None:
    matches = list(re.finditer(
        rf"(?m)^[ \t]*{re.escape(name)}[ \t]*=\(\n(?P<body>.*?)\n[ \t]*\)",
        script,
        re.DOTALL,
    ))
    assignments = re.findall(
        rf"(?m)^[ \t]*{re.escape(name)}(?:\[[^\]]+\])?[ \t]*(?:\+)?=",
        script,
    )
    if len(matches) != 1 or len(assignments) != 1:
        return None
    return re.findall(r'^\s*"([^"]+)"\s*$', matches[0].group("body"), re.MULTILINE)


def test_gate_errors(script: str) -> list[str]:
    errors: list[str] = []
    if parse_shell_array(script, "superseded_tests") != [SUPERSEDED_TEST]:
        errors.append("D86 parameter packing superseded test inventory differs")
    if parse_shell_array(script, "windowed_tests") != WINDOWED_TESTS:
        errors.append("D86 parameter packing windowed physical test inventory differs")
    if parse_shell_array(script, "exact_xunit_tests") != EXACT_XUNIT_TESTS:
        errors.append("D86 parameter packing exact xUnit test inventory differs")
    for token in (
        'for test_name in "${superseded_tests[@]}" "${windowed_tests[@]}"; do',
        'skip_arguments+=(--skip "$test_name")',
        '"${skip_arguments[@]}" >"$log_file" 2>&1 || exit_code=1',
        'for test_name in "${windowed_tests[@]}" "${exact_xunit_tests[@]}"; do',
        'isolated_report="$result_directory/isolated-$isolated_index-swift-testing.xml"',
        '--filter "$test_name"',
        '--xunit-output "$isolated_base"',
        'python3 "$repository_root/Tools/validate_isolated_swift_test_xunit.py"',
        '"$isolated_report" "$test_name" >>"$log_file" 2>&1 || exit_code=1',
        "superseded PA04 four-allocation witness excluded",
        "direct presentation isolated",
        "deterministic D86 physical two-buffer allocation replayed as exact xUnit",
    ):
        if token not in script:
            errors.append(f"D86 parameter packing physical-test gate is absent: {token}")
    if script.count('DEVELOPER_DIR="$developer_directory" swift test') != 2:
        errors.append("D86 parameter packing SwiftPM process topology differs")
    if script.count('--filter "$test_name"') != 1:
        errors.append("D86 parameter packing isolated filter count differs")
    if script.count('--xunit-output "$isolated_base"') != 1:
        errors.append("D86 parameter packing xUnit output count differs")
    isolated_loop = between(
        script,
        'for test_name in "${windowed_tests[@]}" "${exact_xunit_tests[@]}"; do',
        "cat \"$log_file\"",
    )
    if isolated_loop is None or SUPERSEDED_TEST in isolated_loop:
        errors.append("D86 parameter packing superseded witness is isolated on D86 HEAD")
    skip_loop = between(
        script,
        'for test_name in "${superseded_tests[@]}" "${windowed_tests[@]}"; do',
        'DEVELOPER_DIR="$developer_directory" swift test',
    )
    if skip_loop is None or "exact_xunit_tests" in skip_loop:
        errors.append("D86 parameter packing deterministic exact-xUnit witness is skipped")
    for forbidden in ("|| true", "exit 0"):
        if forbidden in script:
            errors.append(f"D86 parameter packing physical-test bypass is present: {forbidden}")
    return errors


def execution_gate_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    paths = {
        "lint": root / "Scripts/lint.sh",
        "conformance": root / "Scripts/conformance.sh",
        "test": root / "Scripts/test.sh",
    }
    for label, path in paths.items():
        if not path.is_file():
            errors.append(f"D86 parameter packing {label} gate is absent")
    if errors:
        return errors
    lint = paths["lint"].read_text(encoding="utf-8")
    conformance = paths["conformance"].read_text(encoding="utf-8")
    test = paths["test"].read_text(encoding="utf-8")
    checker_name = "post_ph12_d86_resident_frame_parameter_packing_check.py"
    test_name = "test_post_ph12_d86_resident_frame_parameter_packing_check.py"
    if lint.count(checker_name) != 2 or "post_ph12_d83" in lint:
        errors.append("D86 parameter packing lint entrypoint differs")
    conformance_tokens = (
        f'Tools/{checker_name}" conformance',
        f'-p "{test_name}"',
        '-p "test_validate_isolated_swift_test_xunit.py"',
    )
    for token in conformance_tokens:
        if conformance.count(token) != 1:
            errors.append(f"D86 parameter packing conformance entrypoint differs: {token}")
    if "post_ph12_d83_core_residency_optimization_check.py" in conformance:
        errors.append("D86 parameter packing runs the D83 checker against D86 HEAD")
    errors.extend(test_gate_errors(test))
    return errors


def implementation_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    source_path = root / SOURCE_PATH
    test_path = root / TEST_PATH
    witness_path = root / SUPERSEDED_WITNESS_PATH
    for path in (source_path, test_path, witness_path):
        if not path.is_file():
            errors.append(f"D86 parameter packing path is absent: {path.relative_to(root)}")
    if errors:
        return errors
    source = source_path.read_text(encoding="utf-8")
    tests = test_path.read_text(encoding="utf-8")
    errors.extend(source_errors(source))
    errors.extend(test_witness_errors(tests))
    base_witness = revision_bytes(root, IMPLEMENTATION_COMMIT, SUPERSEDED_WITNESS_PATH)
    if base_witness is None:
        errors.append("D86 parameter packing superseded witness base is unavailable")
    else:
        errors.extend(superseded_witness_projection_errors(
            base_witness.decode("utf-8"),
            witness_path.read_text(encoding="utf-8"),
        ))
    errors.extend(public_package_shader_errors(root))
    errors.extend(execution_gate_errors(root))
    return errors


def conformance_errors(root: Path = ROOT) -> list[str]:
    errors = governance_errors(root)
    errors.extend(implementation_binding_errors(root))
    errors.extend(closure_inventory_errors(root))
    errors.extend(historical_errors(root))
    errors.extend(historical_replay_errors(root))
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
        "recordType": "post_ph12_d86_resident_frame_parameter_packing_static_check",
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
