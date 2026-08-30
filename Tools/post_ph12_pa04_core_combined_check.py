#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Fail-closed checks for the PA-04 Core interaction/session composition."""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path
from typing import Any

import ph00_check
import post_ph12_pa04_core_residency_check as residency
import post_ph12_pa04_interaction_check as interaction


ROOT = Path(__file__).resolve().parents[1]
CONTROL_ID = "POST-PH12-2026-08-28-rasteroneimage-adoption-entry-001"
RECORD_ID = "POST-PH12-PA04-CORE-COMBINED-001"
ENTRY_RECORD = "POST-PH12-PA04-FINAL-ARCHITECTURE-ENTRY-001"
ENTRY_SHA256 = "12aea35ac764a797085125d88f863303e1a4fbe5b1bb5c6bca1c53cbedaad174"
INTERACTION_SEAL_COMMIT = "f11b5bfe4d467af602d125c2f812069f46a95908"
INTERACTION_SEAL_TREE = "efc577e0126f9da46b24738192f5e730ca22a1ce"
RESIDENCY_COMMIT = "1fcbf3d83b59e538133273b861f44f655e9439b5"
RESIDENCY_TREE = "20e56f0bb8f3a89a562b82bb00b45d556db5a089"
SOURCE_UNION_COMMIT = "47091b9f824c19d909e8650f0385f3d53269fd05"
SOURCE_UNION_TREE = "32caf08ec34e408230dda64489cc32b0984fa9b7"
IMPLEMENTATION_COMMIT = "e77fd4283057fc805c6b66aee21e07083e6daf67"
IMPLEMENTATION_TREE = "59435943f7b9474f349aff7015878fae2e5b26df"
GOVERNANCE_PATH = "Governance/POST_PH12_PA04_CORE_COMBINED_GOVERNANCE.json"
REQUIREMENTS_PATH = "Governance/POST_PH12_PA04_CORE_COMBINED_REQUIREMENTS.json"
TRACEABILITY_PATH = "Governance/POST_PH12_PA04_CORE_COMBINED_TRACEABILITY.json"
REQUIREMENTS = {f"REQ-CORE-PA04-COM-{number:03d}" for number in range(1, 7)}
TESTS = {f"PA04-COM-T{number:03d}" for number in range(1, 7)}

INTERACTION_PRESERVED_PATHS = [
    "Package.swift",
    "Sources/VoxeliaInteraction",
    "Governance/POST_PH12_PA04_INTERACTION_API_OWNERSHIP.json",
    "Governance/POST_PH12_PA04_INTERACTION_ARCHITECTURE.md",
    "Governance/POST_PH12_PA04_INTERACTION_GOVERNANCE.json",
    "Governance/POST_PH12_PA04_INTERACTION_LOCAL_QUALIFICATION.json",
    "Governance/POST_PH12_PA04_INTERACTION_REFUSAL_REGISTRY.json",
    "Governance/POST_PH12_PA04_INTERACTION_REQUIREMENTS.json",
    "Governance/POST_PH12_PA04_INTERACTION_TRACEABILITY.json",
    "Tools/post_ph12_pa04_interaction_check.py",
    "Tools/Tests/test_post_ph12_pa04_interaction_check.py",
]
RESIDENCY_PRESERVED_PATHS = [
    "Sources/VoxeliaMetal",
    "Governance/API_OWNERSHIP.json",
    "Governance/POST_PH12_PA04_CORE_RESIDENCY_GOVERNANCE.json",
    "Governance/POST_PH12_PA04_CORE_RESIDENCY_REFUSAL_REGISTRY.json",
    "Governance/POST_PH12_PA04_CORE_RESIDENCY_REQUIREMENTS.json",
    "Governance/POST_PH12_PA04_CORE_RESIDENCY_TRACEABILITY.json",
    "Tests/VoxeliaCoreFoundationTests/PA04MetalRenderSessionTests.swift",
    "Tests/VoxeliaCoreFoundationTests/PA04MetalResidencyTests.swift",
    "Tests/VoxeliaCoreFoundationTests/PH08MetalDeviceTests.swift",
    "Tests/VoxeliaCoreFoundationTests/PH09ConsolidatedAcceptanceTests.swift",
    "Tools/post_ph12_pa04_core_residency_check.py",
    "Tools/Tests/test_post_ph12_pa04_core_residency_check.py",
]
IMPLEMENTATION_PATHS = [
    "Tests/VoxeliaCoreFoundationTests/PA04CombinedInteractionRenderSessionTests.swift",
    "Tests/VoxeliaCoreFoundationTests/PA04InteractionTransactionTests.swift",
]
CLOSURE_PATHS = {
    "AGENTS.md",
    GOVERNANCE_PATH,
    REQUIREMENTS_PATH,
    TRACEABILITY_PATH,
    "Scripts/conformance.sh",
    "Scripts/lint.sh",
    "Tools/post_ph12_pa04_core_combined_check.py",
    "Tools/Tests/test_post_ph12_pa04_core_combined_check.py",
}


def load_json(relative: str, root: Path = ROOT) -> Any:
    return json.loads((root / relative).read_text(encoding="utf-8"))


def command(root: Path, *arguments: str) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run(arguments, cwd=root, capture_output=True, check=False)


def requirements_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    requirements = load_json(REQUIREMENTS_PATH, root)
    traceability = load_json(TRACEABILITY_PATH, root)
    for payload, label in ((requirements, "requirements"), (traceability, "traceability")):
        if payload.get("controlId") != CONTROL_ID:
            errors.append(f"PA04 combined {label} control identifier differs")
        if payload.get("recordId") != RECORD_ID:
            errors.append(f"PA04 combined {label} record identifier differs")
    requirement_rows = requirements.get("requirements", [])
    test_rows = traceability.get("tests", [])
    requirement_ids = [str(row.get("id", "")) for row in requirement_rows]
    test_ids = [str(row.get("id", "")) for row in test_rows]
    if set(requirement_ids) != REQUIREMENTS or len(requirement_ids) != len(REQUIREMENTS):
        errors.append("PA04 combined requirement identifiers differ or duplicate")
    if set(test_ids) != TESTS or len(test_ids) != len(TESTS):
        errors.append("PA04 combined test identifiers differ or duplicate")
    traced: dict[str, set[str]] = {identifier: set() for identifier in REQUIREMENTS}
    for row in test_rows:
        test_id = str(row.get("id", ""))
        for requirement in row.get("requirements", []):
            if requirement not in traced:
                errors.append(f"{test_id}: unknown PA04 combined requirement {requirement}")
            else:
                traced[requirement].add(test_id)
    for row in requirement_rows:
        identifier = str(row.get("id", ""))
        if identifier in traced and set(row.get("verification", [])) != traced[identifier]:
            errors.append(f"{identifier}: declared and traced verification differ")
    if any(not rows for rows in traced.values()):
        errors.append("PA04 combined requirements are not fully covered")
    return errors


def governance_errors(root: Path = ROOT) -> list[str]:
    errors = requirements_errors(root)
    governance = load_json(GOVERNANCE_PATH, root)
    expected = {
        "controlId": CONTROL_ID,
        "recordId": RECORD_ID,
        "finalArchitectureEntryRecord": ENTRY_RECORD,
        "finalArchitectureEntrySha256": ENTRY_SHA256,
        "implementationBranch": "codex/pa04-core-combined",
        "truthState": "combined_candidate_requires_promotion_not_accepted_not_merged",
        "sourceRepositoriesUsedAsRuntimeDependencies": [],
        "patientDerivedMaterialUsed": False,
        "acceptanceClaim": False,
        "mainMergeClaim": False,
        "tagClaim": False,
        "releaseClaim": False,
        "clinicalClaim": False,
        "patientUseClaim": False,
    }
    for key, value in expected.items():
        if governance.get(key) != value:
            errors.append(f"PA04 combined governance field differs: {key}")
    expected_bindings = {
        "interactionSeal": (INTERACTION_SEAL_COMMIT, INTERACTION_SEAL_TREE),
        "residencyCandidate": (RESIDENCY_COMMIT, RESIDENCY_TREE),
        "sourceUnion": (SOURCE_UNION_COMMIT, SOURCE_UNION_TREE),
        "integrationImplementation": (IMPLEMENTATION_COMMIT, IMPLEMENTATION_TREE),
    }
    for key, (commit, tree) in expected_bindings.items():
        row = governance.get(key, {})
        if row.get("commit") != commit or row.get("tree") != tree:
            errors.append(f"PA04 combined governance binding differs: {key}")
    scope = governance.get("scope", {})
    expected_scope = {
        "productionPublicAPIAdded": False,
        "productionSourceChangedAfterUnion": False,
        "interactionIntentAdmission": "explicit_caller_decision",
        "renderPolicyIdentityBridge": "exact_interaction_owned_identity",
        "renderStateBridge": ["camera", "viewport", "transferFunction"],
        "renderModes": ["interactive", "settled"],
        "residentVolumeCapacity": 1,
        "projection": "orthographic",
        "lighting": "unlit",
        "newRefusalRegistryRequired": False,
        "combinedAggregateRefusalCount": 166,
    }
    for key, value in expected_scope.items():
        if scope.get(key) != value:
            errors.append(f"PA04 combined scope field differs: {key}")
    preserved = governance.get("preserved", {})
    expected_preserved = {
        "interactionCandidateEvidence": True,
        "residencyCandidateEvidence": True,
        "existingMetalExecuteAPI": True,
        "existingMetalExecutePresentationAPI": True,
        "productCount": 12,
        "externalPackageDependencyCount": 0,
        "platformCount": 4,
        "strictMemorySafety": True,
        "runtimeShaderCompilationPermitted": False,
        "readbackFallbackPermitted": False,
    }
    for key, value in expected_preserved.items():
        if preserved.get(key) != value:
            errors.append(f"PA04 combined preserved boundary differs: {key}")
    return errors


def commit_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    bindings = [
        ("interaction seal", INTERACTION_SEAL_COMMIT, INTERACTION_SEAL_TREE),
        ("residency candidate", RESIDENCY_COMMIT, RESIDENCY_TREE),
        ("source union", SOURCE_UNION_COMMIT, SOURCE_UNION_TREE),
        ("integration implementation", IMPLEMENTATION_COMMIT, IMPLEMENTATION_TREE),
    ]
    for label, commit, expected_tree in bindings:
        if command(root, "git", "cat-file", "-e", f"{commit}^{{commit}}").returncode:
            errors.append(f"PA04 combined {label} commit is unavailable")
            continue
        tree = command(root, "git", "rev-parse", f"{commit}^{{tree}}")
        if tree.returncode or tree.stdout.decode().strip() != expected_tree:
            errors.append(f"PA04 combined {label} tree differs")
    for label, commit in (
        ("interaction seal", INTERACTION_SEAL_COMMIT),
        ("source union", SOURCE_UNION_COMMIT),
        ("integration implementation", IMPLEMENTATION_COMMIT),
    ):
        if command(root, "git", "merge-base", "--is-ancestor", commit, "HEAD").returncode:
            errors.append(f"PA04 combined HEAD does not retain {label}")
    union_parent = command(root, "git", "rev-parse", f"{SOURCE_UNION_COMMIT}^")
    if union_parent.returncode or union_parent.stdout.decode().strip() != INTERACTION_SEAL_COMMIT:
        errors.append("PA04 combined source-union parent differs")
    implementation_parent = command(root, "git", "rev-parse", f"{IMPLEMENTATION_COMMIT}^")
    if (
        implementation_parent.returncode
        or implementation_parent.stdout.decode().strip() != SOURCE_UNION_COMMIT
    ):
        errors.append("PA04 combined integration parent differs")
    return errors


def preserved_projection_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    for label, commit, paths in (
        ("interaction", INTERACTION_SEAL_COMMIT, INTERACTION_PRESERVED_PATHS),
        ("residency", RESIDENCY_COMMIT, RESIDENCY_PRESERVED_PATHS),
        ("integration", IMPLEMENTATION_COMMIT, IMPLEMENTATION_PATHS),
    ):
        comparison = command(root, "git", "diff", "--quiet", commit, "HEAD", "--", *paths)
        if comparison.returncode:
            errors.append(f"PA04 combined {label} preserved projection differs")
    return errors


def inventory_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    implementation = command(
        root,
        "git",
        "diff",
        "--name-status",
        SOURCE_UNION_COMMIT,
        IMPLEMENTATION_COMMIT,
        "--",
    )
    expected_implementation = {
        ("A", "Tests/VoxeliaCoreFoundationTests/PA04CombinedInteractionRenderSessionTests.swift"),
        ("M", "Tests/VoxeliaCoreFoundationTests/PA04InteractionTransactionTests.swift"),
    }
    observed_implementation: set[tuple[str, str]] = set()
    if implementation.returncode:
        errors.append("PA04 combined integration inventory could not be read")
    else:
        for line in implementation.stdout.decode().splitlines():
            fields = line.split("\t")
            observed_implementation.add((fields[0], fields[-1]))
        if observed_implementation != expected_implementation:
            errors.append("PA04 combined integration inventory differs")

    closure = command(
        root,
        "git",
        "diff",
        "--name-status",
        IMPLEMENTATION_COMMIT,
        "HEAD",
        "--",
    )
    if closure.returncode:
        errors.append("PA04 combined closure inventory could not be read")
    else:
        for line in closure.stdout.decode().splitlines():
            fields = line.split("\t")
            status, path = fields[0], fields[-1]
            if status.startswith(("D", "R")):
                errors.append(f"PA04 combined closure deletes or renames a path: {path}")
            if path not in CLOSURE_PATHS:
                errors.append(f"PA04 combined closure changes unauthorized path: {path}")
    untracked = command(root, "git", "ls-files", "--others", "--exclude-standard")
    for path in untracked.stdout.decode().splitlines():
        if path not in CLOSURE_PATHS:
            errors.append(f"PA04 combined closure adds unauthorized path: {path}")
    return errors


def integration_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    test_path = root / IMPLEMENTATION_PATHS[0]
    if not test_path.is_file():
        return ["PA04 combined integration test is absent"]
    text = test_path.read_text(encoding="utf-8")
    for token in (
        "InteractionTransactionSession",
        "renderPolicyInteractionIdentity",
        "session.beginInteraction(",
        "transaction.intentDecision(for: initial)",
        ".suppressed(.superseded)",
        "session.resize(to: updated.state.viewport)",
        "mode: .interactive",
        "transaction.settledHandoffDecision(for: handoff)",
        "session.concludeInteraction(",
        "mode: .settled",
        "lifetimePublicationCount == 1",
        "lifetimeReuseCount == 3",
        "closed.resources.residentBytes == 0",
    ):
        if token not in text:
            errors.append(f"PA04 combined integration witness token absent: {token}")
    for forbidden in ("DICOM", "VoxeliaMedical", "RasterOneImage", "OneRender", "VTK"):
        if forbidden in text:
            errors.append(f"PA04 combined integration witness contains forbidden token: {forbidden}")
    aggregate = (root / IMPLEMENTATION_PATHS[1]).read_text(encoding="utf-8")
    if "#expect(allRows.count == 166)" not in aggregate:
        errors.append("PA04 combined aggregate refusal compatibility count differs")
    conformance = (root / "Scripts/conformance.sh").read_text(encoding="utf-8")
    lint = (root / "Scripts/lint.sh").read_text(encoding="utf-8")
    if "post_ph12_pa04_core_combined_check.py" not in conformance:
        errors.append("PA04 combined conformance entrypoint is absent")
    if "post_ph12_pa04_core_combined_check.py" not in lint:
        errors.append("PA04 combined lint entrypoint is absent")
    return errors


def conformance_errors(root: Path = ROOT) -> list[str]:
    errors = residency.conformance_errors(root)
    errors.extend(interaction.governance_errors(root))
    errors.extend(governance_errors(root))
    errors.extend(commit_errors(root))
    errors.extend(preserved_projection_errors(root))
    errors.extend(inventory_errors(root))
    errors.extend(integration_errors(root))
    return errors


def main() -> int:
    mode = sys.argv[1] if len(sys.argv) > 1 else "conformance"
    if mode not in {"lint", "conformance"}:
        print(f"unknown mode: {mode}", file=sys.stderr)
        return 2
    errors = ph00_check.lint_errors(ROOT) if mode == "lint" else conformance_errors(ROOT)
    print(json.dumps({
        "schemaVersion": "1.0.0",
        "recordType": "post_ph12_pa04_core_combined_static_check",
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
