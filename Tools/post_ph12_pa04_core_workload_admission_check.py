#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Fail-closed checks for PA-04 Core workload-admission preflights."""

from __future__ import annotations

import hashlib
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

import ph00_check
import post_ph12_direct_presentation_check as direct


ROOT = Path(__file__).resolve().parents[1]
CONTROL_ID = "POST-PH12-2026-08-28-rasteroneimage-adoption-entry-001"
RECORD_ID = "POST-PH12-PA04-CORE-WORKLOAD-ADMISSION-001"
ENTRY_RECORD = "POST-PH12-PA04-FINAL-ARCHITECTURE-ENTRY-001"
ENTRY_SHA256 = "12aea35ac764a797085125d88f863303e1a4fbe5b1bb5c6bca1c53cbedaad174"
COMBINED_COMMIT = "d2d59c5b102db6d39777ca6027e1fa7ee23b89a0"
COMBINED_TREE = "55dc5564214eb95fa0b2ab9ec1d79aebe3691a66"
IMPLEMENTATION_COMMIT = "4f1c81a8b74a24307eaf9faa0cac5defa7ac9c89"
IMPLEMENTATION_TREE = "0230fde9e52474a6abe3c7e1a2f4c110f6333f49"
HISTORICAL_PROJECTION_SHA256 = (
    "2f601c523c419e1c53fd429f32018db8918568a31951dc8087784c9ac9fd89a6"
)
GOVERNANCE_PATH = "Governance/POST_PH12_PA04_CORE_WORKLOAD_ADMISSION_GOVERNANCE.json"
OWNERSHIP_PATH = "Governance/POST_PH12_PA04_CORE_WORKLOAD_ADMISSION_API_OWNERSHIP.json"
REFUSAL_PATH = "Governance/POST_PH12_PA04_CORE_WORKLOAD_ADMISSION_REFUSAL_REGISTRY.json"
REQUIREMENTS_PATH = "Governance/POST_PH12_PA04_CORE_WORKLOAD_ADMISSION_REQUIREMENTS.json"
TRACEABILITY_PATH = "Governance/POST_PH12_PA04_CORE_WORKLOAD_ADMISSION_TRACEABILITY.json"
REQUIREMENTS = {f"REQ-CORE-PA04-WA-{number:03d}" for number in range(1, 9)}
TESTS = {f"PA04-WA-T{number:03d}" for number in range(1, 12)}
HISTORICAL_PATHS = [
    "Governance/API_OWNERSHIP.json",
    "Governance/POST_PH12_PA04_CORE_COMBINED_GOVERNANCE.json",
    "Governance/POST_PH12_PA04_CORE_COMBINED_REQUIREMENTS.json",
    "Governance/POST_PH12_PA04_CORE_COMBINED_TRACEABILITY.json",
    "Governance/POST_PH12_PA04_CORE_RESIDENCY_GOVERNANCE.json",
    "Governance/POST_PH12_PA04_CORE_RESIDENCY_REFUSAL_REGISTRY.json",
    "Governance/POST_PH12_PA04_CORE_RESIDENCY_REQUIREMENTS.json",
    "Governance/POST_PH12_PA04_CORE_RESIDENCY_TRACEABILITY.json",
    "Governance/POST_PH12_PA04_INTERACTION_API_OWNERSHIP.json",
    "Governance/POST_PH12_PA04_INTERACTION_ARCHITECTURE.md",
    "Governance/POST_PH12_PA04_INTERACTION_GOVERNANCE.json",
    "Governance/POST_PH12_PA04_INTERACTION_LOCAL_QUALIFICATION.json",
    "Governance/POST_PH12_PA04_INTERACTION_REFUSAL_REGISTRY.json",
    "Governance/POST_PH12_PA04_INTERACTION_REQUIREMENTS.json",
    "Governance/POST_PH12_PA04_INTERACTION_TRACEABILITY.json",
    "Tools/Tests/test_post_ph12_pa04_core_combined_check.py",
    "Tools/Tests/test_post_ph12_pa04_core_residency_check.py",
    "Tools/Tests/test_post_ph12_pa04_interaction_check.py",
    "Tools/post_ph12_pa04_core_combined_check.py",
    "Tools/post_ph12_pa04_core_residency_check.py",
    "Tools/post_ph12_pa04_interaction_check.py",
]
IMPLEMENTATION_INVENTORY = {
    ("M", "AGENTS.md"),
    ("M", "Sources/VoxeliaMetal/MetalContractError.swift"),
    ("M", "Sources/VoxeliaMetal/MetalRefusalRegistry.swift"),
    ("M", "Sources/VoxeliaMetal/MetalRenderSession.swift"),
    ("M", "Sources/VoxeliaMetal/MetalVolumeExecutor.swift"),
    ("M", "Sources/VoxeliaMetal/MetalVolumeResidency.swift"),
    ("M", "Sources/VoxeliaStorage/ResourceLedger.swift"),
    ("M", "Tests/VoxeliaCoreFoundationTests/PA04InteractionTransactionTests.swift"),
    ("A", "Tests/VoxeliaCoreFoundationTests/PA04MetalResidentPreflightTests.swift"),
    ("M", "Tests/VoxeliaCoreFoundationTests/PH08MetalDeviceTests.swift"),
    ("M", "Tests/VoxeliaCoreFoundationTests/PH09ConsolidatedAcceptanceTests.swift"),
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
            errors.append(f"PA04 workload-admission {label} control identifier differs")
        if payload.get("recordId") != RECORD_ID:
            errors.append(f"PA04 workload-admission {label} record identifier differs")
    requirement_rows = requirements.get("requirements", [])
    test_rows = traceability.get("tests", [])
    requirement_ids = [str(row.get("id", "")) for row in requirement_rows]
    test_ids = [str(row.get("id", "")) for row in test_rows]
    if set(requirement_ids) != REQUIREMENTS or len(requirement_ids) != len(REQUIREMENTS):
        errors.append("PA04 workload-admission requirement identifiers differ or duplicate")
    if set(test_ids) != TESTS or len(test_ids) != len(TESTS):
        errors.append("PA04 workload-admission test identifiers differ or duplicate")
    traced: dict[str, set[str]] = {identifier: set() for identifier in REQUIREMENTS}
    for row in test_rows:
        test_id = str(row.get("id", ""))
        for requirement in row.get("requirements", []):
            if requirement not in traced:
                errors.append(f"{test_id}: unknown workload-admission requirement {requirement}")
            else:
                traced[requirement].add(test_id)
    for row in requirement_rows:
        identifier = str(row.get("id", ""))
        if identifier in traced and set(row.get("verification", [])) != traced[identifier]:
            errors.append(f"{identifier}: declared and traced verification differ")
    if any(not witnesses for witnesses in traced.values()):
        errors.append("PA04 workload-admission requirements are not fully covered")
    return errors


def governance_errors(root: Path = ROOT) -> list[str]:
    errors = requirements_errors(root)
    governance = load_json(GOVERNANCE_PATH, root)
    expected = {
        "controlId": CONTROL_ID,
        "recordId": RECORD_ID,
        "finalArchitectureEntryRecord": ENTRY_RECORD,
        "finalArchitectureEntrySha256": ENTRY_SHA256,
        "truthState": "workload_admission_candidate_requires_promotion_not_accepted_not_merged",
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
            errors.append(f"PA04 workload-admission governance field differs: {key}")
    if governance.get("combinedCandidate") != {
        "commit": COMBINED_COMMIT,
        "tree": COMBINED_TREE,
    }:
        errors.append("PA04 workload-admission combined binding differs")
    if governance.get("implementation") != {
        "branch": "codex/pa04-core-workload-admission",
        "commit": IMPLEMENTATION_COMMIT,
        "tree": IMPLEMENTATION_TREE,
    }:
        errors.append("PA04 workload-admission implementation binding differs")
    scope = governance.get("scope", {})
    expected_scope = {
        "publicPreflights": [
            "MetalRenderSession.preflightResidentVolume(_:)",
            "MetalRenderSession.preflightInitialResidentPresentation(scene:mode:)",
        ],
        "payloadFreeResult": "MetalResidentWorkloadPreflight",
        "residentVolumeCapacity": 1,
        "residentPresentationTransientAllocationCount": 4,
        "residentPresentationOutputAllocation": "private_SIMD4_Float_per_pixel",
        "combinedAdmission": (
            "atomic_sum_of_independently_rounded_resident_and_transient_ledger_footprints"
        ),
        "preflightIsPointInTime": True,
        "requestIdentityBound": True,
        "capacityOwnershipCreated": False,
        "metalAllocationCreated": False,
        "ledgerReservationCreated": False,
        "handleOrPublicationCreated": False,
        "commandDrawableOrPresentationCreated": False,
        "combinedPeakMeaning": "Core_ledger_resident_plus_transient_buffer_peak",
        "combinedPeakExcludes": [
            "pipelines", "drawables", "other_process_or_device_memory",
        ],
        "deviceScalarSafetyRefusal": "VOX-MTL-037",
        "metalRefusalCount": 37,
        "globalRefusalCount": 167,
    }
    for key, value in expected_scope.items():
        if scope.get(key) != value:
            errors.append(f"PA04 workload-admission scope differs: {key}")
    preserved = governance.get("preserved", {})
    expected_preserved = {
        "combinedCandidateEvidenceUnchanged": True,
        "isolatedResidencyEvidenceUnchanged": True,
        "isolatedInteractionEvidenceUnchanged": True,
        "existingMetalExecuteAPI": True,
        "existingMetalExecutePresentationAPI": True,
        "publicationUsesOneLedgerReservation": True,
        "productCount": 12,
        "externalPackageDependencyCount": 0,
        "platformCount": 4,
        "strictMemorySafety": True,
        "runtimeShaderCompilationPermitted": False,
        "readbackFallbackPermitted": False,
    }
    for key, value in expected_preserved.items():
        if preserved.get(key) != value:
            errors.append(f"PA04 workload-admission preserved boundary differs: {key}")

    ownership = load_json(OWNERSHIP_PATH, root)
    if ownership.get("controlId") != CONTROL_ID or ownership.get("recordId") != RECORD_ID:
        errors.append("PA04 workload-admission API ownership identity differs")
    if ownership.get("historicalOwnershipRecordModified") is not False:
        errors.append("PA04 historical API ownership preservation differs")
    if ownership.get("publicTypes") != ["MetalResidentWorkloadPreflight"]:
        errors.append("PA04 workload-admission public type ownership differs")
    if ownership.get("publicMembers") != expected_scope["publicPreflights"]:
        errors.append("PA04 workload-admission public member ownership differs")

    refusal = load_json(REFUSAL_PATH, root)
    if refusal.get("controlId") != CONTROL_ID or refusal.get("recordId") != RECORD_ID:
        errors.append("PA04 workload-admission refusal registry identity differs")
    if refusal.get("newEntries") != [
        {"code": "VOX-MTL-037", "case": "deviceScalarConversionNotFinite", "severity": "safety"}
    ]:
        errors.append("PA04 workload-admission new refusal differs")
    if refusal.get("metalRefusalCount") != 37 or refusal.get("globalRefusalCount") != 167:
        errors.append("PA04 workload-admission refusal counts differ")
    if refusal.get("payloadFieldsPermitted") is not False:
        errors.append("PA04 workload-admission refusal permits payload fields")
    return errors


def projection_digest(root: Path, revision: str) -> str | None:
    inventory = command(root, "git", "ls-tree", "-r", revision, "--", *HISTORICAL_PATHS)
    if inventory.returncode:
        return None
    return hashlib.sha256(inventory.stdout).hexdigest()


def historical_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    if projection_digest(root, COMBINED_COMMIT) != HISTORICAL_PROJECTION_SHA256:
        errors.append("PA04 combined historical source projection differs")
    if projection_digest(root, "HEAD") != HISTORICAL_PROJECTION_SHA256:
        errors.append("PA04 combined historical HEAD projection differs")
    for relative in HISTORICAL_PATHS:
        blob = command(root, "git", "show", f"{COMBINED_COMMIT}:{relative}")
        path = root / relative
        if blob.returncode or not path.is_file() or path.read_bytes() != blob.stdout:
            errors.append(f"PA04 historical evidence changed: {relative}")
    return errors


def historical_replay_errors(root: Path = ROOT) -> list[str]:
    with tempfile.TemporaryDirectory(prefix="voxelia-pa04-combined-replay-") as directory:
        replay = Path(directory) / "repository"
        clone = subprocess.run(
            ["git", "clone", "--quiet", "--no-local", "--no-checkout", str(root), str(replay)],
            cwd=root,
            capture_output=True,
            check=False,
        )
        if clone.returncode:
            return ["PA04 combined historical local clone failed"]
        checkout = subprocess.run(
            ["git", "checkout", "--quiet", "--detach", COMBINED_COMMIT],
            cwd=replay,
            capture_output=True,
            check=False,
        )
        if checkout.returncode:
            return ["PA04 combined historical checkout failed"]
        replay_check = subprocess.run(
            [sys.executable, "Tools/post_ph12_pa04_core_combined_check.py", "conformance"],
            cwd=replay,
            capture_output=True,
            check=False,
        )
        if replay_check.returncode:
            return ["PA04 combined historical conformance replay failed"]
    return []


def commit_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    for label, commit, expected_tree in (
        ("combined", COMBINED_COMMIT, COMBINED_TREE),
        ("implementation", IMPLEMENTATION_COMMIT, IMPLEMENTATION_TREE),
    ):
        tree = command(root, "git", "rev-parse", f"{commit}^{{tree}}")
        if tree.returncode or tree.stdout.decode().strip() != expected_tree:
            errors.append(f"PA04 workload-admission {label} commit/tree differs")
    parent = command(root, "git", "rev-parse", f"{IMPLEMENTATION_COMMIT}^")
    if parent.returncode or parent.stdout.decode().strip() != COMBINED_COMMIT:
        errors.append("PA04 workload-admission implementation parent differs")
    for label, commit in (("combined", COMBINED_COMMIT), ("implementation", IMPLEMENTATION_COMMIT)):
        if command(root, "git", "merge-base", "--is-ancestor", commit, "HEAD").returncode:
            errors.append(f"PA04 workload-admission HEAD does not retain {label}")
    changed = command(root, "git", "diff", "--name-status", COMBINED_COMMIT, IMPLEMENTATION_COMMIT)
    observed: set[tuple[str, str]] = set()
    if changed.returncode:
        errors.append("PA04 workload-admission implementation inventory is unavailable")
    else:
        for line in changed.stdout.decode().splitlines():
            fields = line.split("\t")
            observed.add((fields[0], fields[-1]))
        if observed != IMPLEMENTATION_INVENTORY:
            errors.append("PA04 workload-admission implementation inventory differs")
    production_after = command(
        root, "git", "diff", "--name-only", IMPLEMENTATION_COMMIT, "HEAD", "--",
        "Package.swift", "Sources", "Tests",
    )
    if production_after.returncode or production_after.stdout.strip():
        errors.append("PA04 workload-admission production changed after implementation seal")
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
    session_path = root / "Sources/VoxeliaMetal/MetalRenderSession.swift"
    residency_path = root / "Sources/VoxeliaMetal/MetalVolumeResidency.swift"
    executor_path = root / "Sources/VoxeliaMetal/MetalVolumeExecutor.swift"
    ledger_path = root / "Sources/VoxeliaStorage/ResourceLedger.swift"
    test_path = root / "Tests/VoxeliaCoreFoundationTests/PA04MetalResidentPreflightTests.swift"
    for path in (session_path, residency_path, executor_path, ledger_path, test_path):
        if not path.is_file():
            errors.append(f"PA04 workload-admission path is absent: {path.relative_to(root)}")
    if errors:
        return errors
    session = session_path.read_text(encoding="utf-8")
    residency = residency_path.read_text(encoding="utf-8")
    executor = executor_path.read_text(encoding="utf-8")
    ledger = ledger_path.read_text(encoding="utf-8")
    tests = test_path.read_text(encoding="utf-8")

    public_result = session[
        session.index("public struct MetalResidentWorkloadPreflight"):
        session.index("public struct MetalRenderSessionSnapshot")
    ]
    for token in [
        "requestIdentity", "residentVolume", "transientFrame",
        "combinedPeakRequestedBytes", "combinedPeakAccountedBytes",
    ]:
        if token not in public_result:
            errors.append(f"PA04 workload preflight field is absent: {token}")
    for forbidden in ["MTLBuffer", "MTLResource", "UnsafePointer", "UnsafeRawPointer"]:
        if forbidden in public_result:
            errors.append(f"PA04 workload preflight exposes a resource token: {forbidden}")

    session_preflight = session[
        session.index("public func preflightResidentVolume"):
        session.index("public func clearResidentVolume")
    ]
    errors.extend(ordered_tokens(
        session_preflight,
        [
            "preflightResidentVolume", "beginOperation", "residency.preflight(volume)",
            "Task.checkCancellation", "requireOpen",
            "preflightInitialResidentPresentation", "presentationRequest",
            "modeledResidentPresentationRequestedBytes", "residency.preflight(",
            "Task.checkCancellation", "requestIdentity: request.contentIdentity",
        ],
        "PA04 workload session preflight",
    ))
    for forbidden in ["ledger.reserve", "publish(", "target.acquire", "commandQueue"]:
        if forbidden in session_preflight:
            errors.append(f"PA04 session preflight owns forbidden work: {forbidden}")

    residency_preflight = residency[
        residency.index("func preflight("):
        residency.index("public func clear(")
    ]
    errors.extend(ordered_tokens(
        residency_preflight,
        [
            "validate(volume)", "validatedCalibratedSampleCount",
            "modeledResidentRequestedBytes", "ledger.preflight(requestedBytes: requests)",
            "Task.checkCancellation", "guard !isClosed", "guard !isPublishing, entry == nil",
        ],
        "PA04 resident preflight",
    ))
    for forbidden in ["makeResidentBuffer", "ledger.reserve", "entry = Entry", "MTLBuffer"]:
        if forbidden in residency_preflight:
            errors.append(f"PA04 resident preflight owns forbidden work: {forbidden}")
    publish = residency[residency.index("public func publish("):residency.index("func preflight(")]
    if publish.count("ledger.reserve(") != 1 or "ledger.preflight" in publish:
        errors.append("PA04 publication no longer performs exactly one ledger reservation")

    executor_model = executor[
        executor.index("func modeledResidentPresentationRequestedBytes"):
        executor.index("public func execute(")
    ]
    for token in [
        "validatePresentation(request)", "residentPresentationAllocationShape(request)",
        "modeledResidentFrameResourceBytes",
    ]:
        if token not in executor_model:
            errors.append(f"PA04 resident frame preflight model token is absent: {token}")
    shape = executor[
        executor.index("private struct ResidentPresentationAllocationShape"):
        executor.index("private struct ResidentPresentationFacts")
    ]
    for token in ["controlRowCount", "vectorRowCount", "countRowCount", "outputByteCount"]:
        if token not in shape:
            errors.append(f"PA04 resident allocation shape field is absent: {token}")
    modeled = executor[
        executor.index("private func modeledResidentFrameResourceBytes"):
        executor.index("nonisolated static func roundedAllocationBytes")
    ]
    if modeled.count(".storageModeShared") != 3 or modeled.count(".storageModePrivate") != 1:
        errors.append("PA04 resident frame model does not contain exactly four allocations")
    for token in ["shape.controlRowCount", "shape.vectorRowCount", "shape.countRowCount",
                  "shape.outputByteCount", "roundedAllocationBytes"]:
        if token not in modeled:
            errors.append(f"PA04 resident frame allocation model token is absent: {token}")
    if "for: prepared.allocationShape" not in executor:
        errors.append("PA04 runtime resident presentation does not reuse the preflight shape")

    ledger_preflight = ledger[
        ledger.index("package func preflight(requestedBytes: [UInt64])"):
        ledger.index("public func reserve(")
    ]
    errors.extend(ordered_tokens(
        ledger_preflight,
        ["ResourceFootprint(requestedBytes: requested", "addingReportingOverflow",
         "combinedAccountedBytes <= available", "return footprints"],
        "PA04 atomic ledger preflight",
    ))
    for forbidden in ["active[", "sequence =", "residentBytes =", "highWaterBytes ="]:
        if forbidden in ledger_preflight:
            errors.append(f"PA04 ledger preflight mutates accounting: {forbidden}")

    registry = (root / "Sources/VoxeliaMetal/MetalRefusalRegistry.swift").read_text(
        encoding="utf-8"
    )
    suffixes = [int(value) for value in re.findall(r'row\("(\d{3})"', registry)]
    if suffixes != list(range(1, 38)):
        errors.append("Metal refusal source is not append-only and contiguous through 037")
    if 'row("037", .safety, "deviceScalarConversionNotFinite")' not in registry:
        errors.append("VOX-MTL-037 source registry row is absent")
    contract = (root / "Sources/VoxeliaMetal/MetalContractError.swift").read_text(
        encoding="utf-8"
    )
    if "case deviceScalarConversionNotFinite" not in contract:
        errors.append("VOX-MTL-037 contract case is absent")
    if executor.count("throw MetalContractError.deviceScalarConversionNotFinite") != 1:
        errors.append("nonresident device-scalar safety refusal coverage differs")
    if residency.count("throw MetalContractError.deviceScalarConversionNotFinite") != 1:
        errors.append("resident device-scalar safety refusal coverage differs")

    for token in [
        "exactFootprintWithoutAllocation", "combinedPeakAdmission",
        "deviceScalarConversionRefusal", "refusalHasZeroResourceEffects",
        "resources == before.resources", "residency == before.residency",
        "highWaterBytes == workload.combinedPeakAccountedBytes",
        "maximumResidentBytes: workload.combinedPeakAccountedBytes - 1",
        "MetalContractError.presentationTargetInactive",
        "MetalContractError.residentVolumeBudgetExceeded",
    ]:
        if token not in tests:
            errors.append(f"PA04 workload-admission test witness is absent: {token}")
    aggregate = (
        root / "Tests/VoxeliaCoreFoundationTests/PA04InteractionTransactionTests.swift"
    ).read_text(encoding="utf-8")
    ph09 = (
        root / "Tests/VoxeliaCoreFoundationTests/PH09ConsolidatedAcceptanceTests.swift"
    ).read_text(encoding="utf-8")
    if "#expect(allRows.count == 167)" not in aggregate:
        errors.append("PA04 global refusal aggregate does not include VOX-MTL-037")
    if "#expect(rows.count == 154)" not in ph09:
        errors.append("PH09 current refusal aggregate does not include VOX-MTL-037")

    combined_source = session + residency + executor + ledger + tests
    for forbidden in [
        "/Users/", "BEGIN OPENSSH PRIVATE KEY", "BEGIN RSA PRIVATE KEY",
        "import DICOMAdapter", "import VoxeliaMedical", "import RasterOneImage",
        "import OneRender", "import VTK",
    ]:
        if forbidden in combined_source:
            errors.append(f"PA04 workload-admission protected or forbidden token present: {forbidden}")
    package = (root / "Package.swift").read_text(encoding="utf-8")
    if package.count(".library(") != 12 or "dependencies: []" not in package:
        errors.append("PA04 workload-admission package boundary differs")
    return errors


def conformance_errors(root: Path = ROOT) -> list[str]:
    errors = direct.baseline_errors(root)
    errors.extend(direct.governance_errors(root))
    errors.extend(
        error
        for error in direct.implementation_errors(root)
        if error != (
            "candidate changes an unauthorized path: "
            "Sources/VoxeliaStorage/ResourceLedger.swift"
        )
    )
    errors.extend(governance_errors(root))
    errors.extend(historical_errors(root))
    errors.extend(historical_replay_errors(root))
    errors.extend(commit_errors(root))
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
        "recordType": "post_ph12_pa04_core_workload_admission_static_check",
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
