#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Fail-closed checks for the D83 Core resident-buffer optimization."""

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


ROOT = Path(__file__).resolve().parents[1]
PROGRAMME_CONTROL_ID = "POST-PH12-2026-08-28-rasteroneimage-adoption-entry-001"
RECORD_ID = "POST-PH12-D83-CORE-RESIDENCY-OPTIMIZATION-001"
BASE_COMMIT = "010347db18865d361dd3f2ae8566990a09508484"
BASE_TREE = "c9487afe9d33eec0c71243ef2f5254de209943e8"
IMPLEMENTATION_COMMIT = "716ee9ca148bd247e12e2c6b24457f90b996dc0d"
IMPLEMENTATION_TREE = "70a7366ddb944e353f3983cc5a163dddb0e0151e"
IMPLEMENTATION_BRANCH = "codex/optimize-metal-volume-residency"
RASTER_D83_COMMIT = "74d77baa8dbfaaf7878eff98a63f00eac453db9b"
HISTORICAL_PROJECTION_SHA256 = (
    "188a34f3a2639269201e9283f957e5f07df239d96a08807cd8c9f12f38ac2af0"
)

GOVERNANCE_PATH = (
    "Governance/POST_PH12_D83_CORE_RESIDENCY_OPTIMIZATION_GOVERNANCE.json"
)
REQUIREMENTS_PATH = (
    "Governance/POST_PH12_D83_CORE_RESIDENCY_OPTIMIZATION_REQUIREMENTS.json"
)
TRACEABILITY_PATH = (
    "Governance/POST_PH12_D83_CORE_RESIDENCY_OPTIMIZATION_TRACEABILITY.json"
)
SOURCE_PATH = "Sources/VoxeliaMetal/MetalVolumeResidency.swift"
TEST_PATH = (
    "Tests/VoxeliaCoreFoundationTests/D83MetalVolumeResidencyOptimizationTests.swift"
)
PHYSICAL_WITNESS_PATHS = [
    "Tests/VoxeliaCoreFoundationTests/PA04MetalRenderSessionTests.swift",
    "Tests/VoxeliaCoreFoundationTests/PostPH12PresentationTargetTests.swift",
]
PHYSICAL_TEST_NAMES = [
    "PA04MetalRenderSessionTests.visiblePhysicalTiming",
    "PostPH12PresentationTargetTests.physicalDirectPresentation",
]
WINDOW_OWNERSHIP_ADDITIONS = [
    "window.animationBehavior = .none",
    "window.isReleasedWhenClosed = false",
]
XUNIT_VALIDATOR_PATH = "Tools/validate_isolated_swift_test_xunit.py"
XUNIT_VALIDATOR_TEST_PATH = "Tools/Tests/test_validate_isolated_swift_test_xunit.py"

REQUIREMENTS = {f"REQ-CORE-D83-RO-{number:03d}" for number in range(1, 9)}
TESTS = {f"D83-CORE-RO-T{number:03d}" for number in range(1, 11)}
IMPLEMENTATION_INVENTORY = {
    ("M", SOURCE_PATH),
    ("A", TEST_PATH),
}
HISTORICAL_PATHS = [
    "Governance/API_OWNERSHIP.json",
    "Governance/POST_PH12_PA04_CORE_COMBINED_GOVERNANCE.json",
    "Governance/POST_PH12_PA04_CORE_COMBINED_REQUIREMENTS.json",
    "Governance/POST_PH12_PA04_CORE_COMBINED_TRACEABILITY.json",
    "Governance/POST_PH12_PA04_CORE_RESIDENCY_GOVERNANCE.json",
    "Governance/POST_PH12_PA04_CORE_RESIDENCY_REFUSAL_REGISTRY.json",
    "Governance/POST_PH12_PA04_CORE_RESIDENCY_REQUIREMENTS.json",
    "Governance/POST_PH12_PA04_CORE_RESIDENCY_TRACEABILITY.json",
    "Governance/POST_PH12_PA04_CORE_WORKLOAD_ADMISSION_API_OWNERSHIP.json",
    "Governance/POST_PH12_PA04_CORE_WORKLOAD_ADMISSION_GOVERNANCE.json",
    "Governance/POST_PH12_PA04_CORE_WORKLOAD_ADMISSION_REFUSAL_REGISTRY.json",
    "Governance/POST_PH12_PA04_CORE_WORKLOAD_ADMISSION_REQUIREMENTS.json",
    "Governance/POST_PH12_PA04_CORE_WORKLOAD_ADMISSION_TRACEABILITY.json",
    "Governance/POST_PH12_PA04_INTERACTION_API_OWNERSHIP.json",
    "Governance/POST_PH12_PA04_INTERACTION_ARCHITECTURE.md",
    "Governance/POST_PH12_PA04_INTERACTION_GOVERNANCE.json",
    "Governance/POST_PH12_PA04_INTERACTION_LOCAL_QUALIFICATION.json",
    "Governance/POST_PH12_PA04_INTERACTION_REFUSAL_REGISTRY.json",
    "Governance/POST_PH12_PA04_INTERACTION_REQUIREMENTS.json",
    "Governance/POST_PH12_PA04_INTERACTION_TRACEABILITY.json",
    "Tests/VoxeliaCoreFoundationTests/PA04CombinedInteractionRenderSessionTests.swift",
    "Tests/VoxeliaCoreFoundationTests/PA04InteractionTransactionTests.swift",
    "Tests/VoxeliaCoreFoundationTests/PA04MetalResidencyTests.swift",
    "Tests/VoxeliaCoreFoundationTests/PA04MetalResidentPreflightTests.swift",
    "Tools/Tests/test_post_ph12_pa04_core_combined_check.py",
    "Tools/Tests/test_post_ph12_pa04_core_residency_check.py",
    "Tools/Tests/test_post_ph12_pa04_core_workload_admission_check.py",
    "Tools/Tests/test_post_ph12_pa04_interaction_check.py",
    "Tools/post_ph12_pa04_core_combined_check.py",
    "Tools/post_ph12_pa04_core_residency_check.py",
    "Tools/post_ph12_pa04_core_workload_admission_check.py",
    "Tools/post_ph12_pa04_interaction_check.py",
]
CLOSURE_PATHS = {
    "AGENTS.md",
    GOVERNANCE_PATH,
    REQUIREMENTS_PATH,
    TRACEABILITY_PATH,
    "Scripts/conformance.sh",
    "Scripts/lint.sh",
    "Scripts/test.sh",
    *PHYSICAL_WITNESS_PATHS,
    XUNIT_VALIDATOR_PATH,
    XUNIT_VALIDATOR_TEST_PATH,
    "Tools/Tests/test_post_ph12_d83_core_residency_optimization_check.py",
    "Tools/post_ph12_d83_core_residency_optimization_check.py",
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
        if payload.get("programmeControlId") != PROGRAMME_CONTROL_ID:
            errors.append(f"D83 residency optimization {label} programme control differs")
        if payload.get("recordId") != RECORD_ID:
            errors.append(f"D83 residency optimization {label} record identifier differs")

    requirement_rows = requirements.get("requirements", [])
    test_rows = traceability.get("tests", [])
    requirement_ids = [str(row.get("id", "")) for row in requirement_rows]
    test_ids = [str(row.get("id", "")) for row in test_rows]
    if set(requirement_ids) != REQUIREMENTS or len(requirement_ids) != len(REQUIREMENTS):
        errors.append("D83 residency optimization requirement identifiers differ or duplicate")
    if set(test_ids) != TESTS or len(test_ids) != len(TESTS):
        errors.append("D83 residency optimization test identifiers differ or duplicate")

    traced: dict[str, set[str]] = {identifier: set() for identifier in REQUIREMENTS}
    for row in test_rows:
        test_id = str(row.get("id", ""))
        for requirement in row.get("requirements", []):
            if requirement not in traced:
                errors.append(f"{test_id}: unknown D83 residency optimization requirement")
            else:
                traced[requirement].add(test_id)
    for row in requirement_rows:
        identifier = str(row.get("id", ""))
        if identifier in traced and set(row.get("verification", [])) != traced[identifier]:
            errors.append(f"{identifier}: declared and traced verification differ")
    if any(not witnesses for witnesses in traced.values()):
        errors.append("D83 residency optimization requirements are not fully covered")
    return errors


def governance_errors(root: Path = ROOT) -> list[str]:
    errors = requirements_errors(root)
    governance = load_json(GOVERNANCE_PATH, root)
    expected = {
        "programmeControlId": PROGRAMME_CONTROL_ID,
        "recordId": RECORD_ID,
        "truthState": (
            "core_residency_optimization_candidate_requires_qualification_and_promotion"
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
            errors.append(f"D83 residency optimization governance field differs: {key}")
    if governance.get("base") != {"commit": BASE_COMMIT, "tree": BASE_TREE}:
        errors.append("D83 residency optimization base binding differs")
    if governance.get("implementation") != {
        "branch": IMPLEMENTATION_BRANCH,
        "commit": IMPLEMENTATION_COMMIT,
        "tree": IMPLEMENTATION_TREE,
    }:
        errors.append("D83 residency optimization implementation binding differs")
    if governance.get("physicalTestHostCorrection") != {
        "productionImplementationUnchanged": True,
        "packageAndSourcesImmutableAfterImplementation": True,
        "supersedesBlanketPA04ByteIdentityOnlyFor": PHYSICAL_WITNESS_PATHS[0],
        "permittedSwiftWitnessPaths": PHYSICAL_WITNESS_PATHS,
        "exactWindowOwnershipAdditions": WINDOW_OWNERSHIP_ADDITIONS,
        "uniqueWindowConstructionRequired": True,
        "isolatedPhysicalWitnesses": PHYSICAL_TEST_NAMES,
        "oneSwiftPMProcessPerPhysicalWitness": True,
        "exactSingleCaseXUnitRequired": True,
        "zeroMatchFilterPassPermitted": False,
    }:
        errors.append("D83 residency optimization physical-test host correction differs")
    if governance.get("consumerContext") != {
        "repository": "Raster-Lab/RasterOneImage",
        "decision": "D-83 versioned large-CT capacity",
        "decisionImplementationCommit": RASTER_D83_COMMIT,
        "runtimeDependency": False,
        "capacityPolicyOwnershipTransferredToCore": False,
    }:
        errors.append("D83 residency optimization consumer-context boundary differs")

    scope = governance.get("scope", {})
    expected_scope = {
        "publicAPIAdded": False,
        "refusalAdded": False,
        "residentVolumeCapacityChanged": False,
        "productCapacityPolicyCreated": False,
        "wholeVolumeCPUFloatStagingRemoved": True,
        "residentSampleBufferAllocationCountPerPublication": 1,
        "directNativeEncodings": [
            "unsignedInteger8",
            "signedInteger8",
            "unsignedInteger16",
            "signedInteger16",
        ],
        "byteOrders": ["littleEndian", "bigEndian"],
        "significantBitLayoutPreserved": True,
        "componentStridePreserved": True,
        "linearCalibrationPreserved": True,
        "exactPreflightIdentityReuse": True,
        "physicalAllocationTrackedBeforeThrowableEncoding": True,
        "cancellationBalancesPhysicalAndLedgerLifetime": True,
        "performanceVerdictRecorded": False,
    }
    for key, value in expected_scope.items():
        if scope.get(key) != value:
            errors.append(f"D83 residency optimization scope differs: {key}")

    preserved = governance.get("preserved", {})
    expected_preserved = {
        "priorPA04BlanketByteIdentitySuperseded": True,
        "priorPA04GovernanceAndCheckersByteForByte": True,
        "priorPA04SwiftWitnessesByteForByteExceptPhysicalHostOwnership": True,
        "existingMetalExecuteAPI": True,
        "existingMetalExecutePresentationAPI": True,
        "existingResidentPublicAPI": True,
        "publicationUsesOneLedgerReservation": True,
        "productCount": 12,
        "externalPackageDependencyCount": 0,
        "platformCount": 4,
        "strictMemorySafety": True,
        "runtimeShaderCompilationPermitted": False,
        "readbackFallbackPermitted": False,
        "syntheticOnlyCommittedTests": True,
        "windowedPhysicalMetalTestsUseIsolatedProcesses": True,
    }
    for key, value in expected_preserved.items():
        if preserved.get(key) != value:
            errors.append(f"D83 residency optimization preserved boundary differs: {key}")
    return errors


def implementation_binding_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    if IMPLEMENTATION_COMMIT.startswith("PENDING_"):
        errors.append("D83 residency optimization implementation commit is not sealed")
    if IMPLEMENTATION_TREE.startswith("PENDING_"):
        errors.append("D83 residency optimization implementation tree is not sealed")
    if errors:
        return errors

    for label, commit, expected_tree in (
        ("base", BASE_COMMIT, BASE_TREE),
        ("implementation", IMPLEMENTATION_COMMIT, IMPLEMENTATION_TREE),
    ):
        tree = command(root, "git", "rev-parse", f"{commit}^{{tree}}")
        if tree.returncode or tree.stdout.decode().strip() != expected_tree:
            errors.append(f"D83 residency optimization {label} commit/tree differs")
    parent = command(root, "git", "rev-parse", f"{IMPLEMENTATION_COMMIT}^")
    if parent.returncode or parent.stdout.decode().strip() != BASE_COMMIT:
        errors.append("D83 residency optimization implementation parent differs")
    for label, commit in (("base", BASE_COMMIT), ("implementation", IMPLEMENTATION_COMMIT)):
        if command(root, "git", "merge-base", "--is-ancestor", commit, "HEAD").returncode:
            errors.append(f"D83 residency optimization HEAD does not retain {label}")

    changed = command(root, "git", "diff", "--name-status", BASE_COMMIT, IMPLEMENTATION_COMMIT)
    observed: set[tuple[str, str]] = set()
    if changed.returncode:
        errors.append("D83 residency optimization implementation inventory is unavailable")
    else:
        for line in changed.stdout.decode().splitlines():
            fields = line.split("\t")
            observed.add((fields[0], fields[-1]))
        if observed != IMPLEMENTATION_INVENTORY:
            errors.append("D83 residency optimization implementation inventory differs")

    production_after = command(
        root,
        "git",
        "diff",
        "--name-only",
        IMPLEMENTATION_COMMIT,
        "HEAD",
        "--",
        "Package.swift",
        "Sources",
    )
    if production_after.returncode or production_after.stdout.strip():
        errors.append(
            "D83 residency optimization Package.swift or Sources changed after implementation seal"
        )
    return errors


def closure_inventory_errors(root: Path = ROOT) -> list[str]:
    if IMPLEMENTATION_COMMIT.startswith("PENDING_"):
        return []
    errors: list[str] = []
    closure = command(root, "git", "diff", "--name-status", IMPLEMENTATION_COMMIT, "HEAD")
    if closure.returncode:
        return ["D83 residency optimization closure inventory is unavailable"]
    for line in closure.stdout.decode().splitlines():
        fields = line.split("\t")
        status, path = fields[0], fields[-1]
        if status.startswith(("D", "R")):
            errors.append(f"D83 residency optimization closure deletes or renames: {path}")
        if path not in CLOSURE_PATHS:
            errors.append(f"D83 residency optimization closure changes unauthorized path: {path}")
    for label, arguments in (
        ("unstaged", ("git", "diff", "--name-only")),
        ("staged", ("git", "diff", "--cached", "--name-only")),
    ):
        working = command(root, *arguments)
        if working.returncode:
            errors.append(f"D83 residency optimization {label} inventory is unavailable")
            continue
        for path in working.stdout.decode().splitlines():
            if path not in CLOSURE_PATHS:
                errors.append(
                    f"D83 residency optimization {label} change is unauthorized: {path}"
                )
    untracked = command(root, "git", "ls-files", "--others", "--exclude-standard")
    for path in untracked.stdout.decode().splitlines():
        if path not in CLOSURE_PATHS:
            errors.append(f"D83 residency optimization closure adds unauthorized path: {path}")
    return errors


def projection_digest(root: Path, revision: str) -> str | None:
    inventory = command(root, "git", "ls-tree", "-r", revision, "--", *HISTORICAL_PATHS)
    if inventory.returncode:
        return None
    return hashlib.sha256(inventory.stdout).hexdigest()


def historical_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    if projection_digest(root, BASE_COMMIT) != HISTORICAL_PROJECTION_SHA256:
        errors.append("D83 residency optimization PA04 base projection differs")
    if projection_digest(root, "HEAD") != HISTORICAL_PROJECTION_SHA256:
        errors.append("D83 residency optimization PA04 HEAD projection differs")
    for relative in HISTORICAL_PATHS:
        blob = command(root, "git", "show", f"{BASE_COMMIT}:{relative}")
        path = root / relative
        if blob.returncode or not path.is_file() or path.read_bytes() != blob.stdout:
            errors.append(f"D83 residency optimization changed PA04 evidence: {relative}")

    base_agents = command(root, "git", "show", f"{BASE_COMMIT}:AGENTS.md")
    agents_path = root / "AGENTS.md"
    if (
        base_agents.returncode
        or not agents_path.is_file()
        or not agents_path.read_bytes().startswith(base_agents.stdout)
    ):
        errors.append("D83 residency optimization AGENTS authority is not append-only")
    return errors


def physical_witness_projection_errors(
    base_text: str,
    current_text: str,
    label: str,
) -> list[str]:
    errors: list[str] = []
    if any(addition in base_text for addition in WINDOW_OWNERSHIP_ADDITIONS):
        return [f"D83 residency optimization {label} base already owns the host correction"]
    pattern = re.compile(
        r"^(?P<indent>[ \t]*)let window = NSWindow\(\n.*?^(?P=indent)\)\n",
        re.MULTILINE | re.DOTALL,
    )
    matches = list(pattern.finditer(base_text))
    if len(matches) != 1 or base_text.count("NSWindow(") != 1:
        return [
            f"D83 residency optimization {label} unique window construction differs"
        ]
    match = matches[0]
    indent = match.group("indent")
    insertion = "".join(f"{indent}{line}\n" for line in WINDOW_OWNERSHIP_ADDITIONS)
    expected = base_text[: match.end()] + insertion + base_text[match.end() :]
    if current_text != expected:
        errors.append(
            f"D83 residency optimization {label} physical witness projection differs"
        )
    for addition in WINDOW_OWNERSHIP_ADDITIONS:
        if current_text.count(addition) != 1:
            errors.append(
                f"D83 residency optimization {label} window ownership line differs: {addition}"
            )
    return errors


def physical_witness_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    for relative in PHYSICAL_WITNESS_PATHS:
        base = command(root, "git", "show", f"{BASE_COMMIT}:{relative}")
        current = root / relative
        if base.returncode or not current.is_file():
            errors.append(f"D83 residency optimization physical witness is absent: {relative}")
            continue
        errors.extend(
            physical_witness_projection_errors(
                base.stdout.decode("utf-8"),
                current.read_text(encoding="utf-8"),
                relative,
            )
        )
    return errors


def historical_replay_errors(root: Path = ROOT) -> list[str]:
    with tempfile.TemporaryDirectory(prefix="voxelia-d83-pa04-base-replay-") as directory:
        replay = Path(directory) / "repository"
        clone = subprocess.run(
            ["git", "clone", "--quiet", "--no-local", "--no-checkout", str(root), str(replay)],
            cwd=root,
            capture_output=True,
            check=False,
        )
        if clone.returncode:
            return ["D83 residency optimization PA04 base clone failed"]
        checkout = subprocess.run(
            ["git", "checkout", "--quiet", "--detach", BASE_COMMIT],
            cwd=replay,
            capture_output=True,
            check=False,
        )
        if checkout.returncode:
            return ["D83 residency optimization PA04 base checkout failed"]
        replay_check = subprocess.run(
            [
                sys.executable,
                "Tools/post_ph12_pa04_core_workload_admission_check.py",
                "conformance",
            ],
            cwd=replay,
            capture_output=True,
            check=False,
        )
        if replay_check.returncode:
            return ["D83 residency optimization PA04 base conformance replay failed"]
    return []


def ordered_tokens(text: str, tokens: list[str], label: str) -> list[str]:
    position = -1
    for token in tokens:
        next_position = text.find(token, position + 1)
        if next_position < 0:
            return [f"{label} token absent or out of order: {token}"]
        position = next_position
    return []


def between(text: str, start: str, end: str) -> str | None:
    start_index = text.find(start)
    if start_index < 0:
        return None
    end_index = text.find(end, start_index + len(start))
    if end_index < 0:
        return None
    return text[start_index:end_index]


def residency_source_errors(source: str) -> list[str]:
    errors: list[str] = []
    publish = between(source, "public func publish(", "func preflight(")
    validation = between(
        source,
        "private func validatedSampleCountForPublication(",
        "private func modeledResidentRequestedBytes(",
    )
    allocation = between(
        source,
        "private func makeResidentBuffer(",
        "private func encodeResidentSamples(",
    )
    encoding = between(
        source,
        "private func encodeResidentSamples(",
        "private func increment(",
    )
    for label, section in (
        ("publication", publish),
        ("validation cache", validation),
        ("allocation", allocation),
        ("encoding", encoding),
    ):
        if section is None:
            errors.append(f"D83 residency optimization {label} section is absent")
    if errors:
        return errors
    assert publish is not None
    assert validation is not None
    assert allocation is not None
    assert encoding is not None

    errors.extend(
        ordered_tokens(
            publish,
            [
                "try validate(volume)",
                "validatedSampleCountForPublication(volume)",
                "modeledResidentRequestedBytes(sampleCount: sampleCount)",
                "ledger.reserve(",
                "Task.checkCancellation()",
                "makeResidentBuffer(",
                "entry = Entry(",
            ],
            "D83 residency optimization publication",
        )
    )
    if publish.count("ledger.reserve(") != 1:
        errors.append("D83 residency optimization publication ledger reservation count differs")
    for forbidden in (
        "calibratedSamples(",
        "var samples = [Float]",
        "samples.reserveCapacity",
        "samples.append",
        "makeBuffer(bytes:",
    ):
        if forbidden in source:
            errors.append(f"D83 residency optimization staging token remains: {forbidden}")

    errors.extend(
        ordered_tokens(
            validation,
            [
                "exactlyValidatedVolumeIdentity == volume.contentIdentity",
                "return volume.layout.dimensions.voxelCount",
                "validatedCalibratedSampleCount(volume)",
                "exactlyValidatedVolumeIdentity = volume.contentIdentity",
                "forEachCalibratedSample(volume)",
            ],
            "D83 residency optimization exact-validation cache",
        )
    )
    if "[VoxeliaDigest" in source or "Set<VoxeliaDigest" in source:
        errors.append("D83 residency optimization validation cache is unbounded")

    if allocation.count("device.makeBuffer(") != 1:
        errors.append("D83 residency optimization does not create exactly one final buffer")
    errors.extend(
        ordered_tokens(
            allocation,
            [
                "device.makeBuffer(",
                "MetalResidentBufferBox(",
                "lifetimeProbe: physicalAllocationLifetime",
                "residentBufferDidAllocate?()",
                "trackedBuffer.buffer.allocatedSize",
                "trackedBuffer.buffer.contents().bindMemory(",
                "encodeResidentSamples(",
                "buffer: trackedBuffer",
            ],
            "D83 residency optimization tracked direct allocation",
        )
    )

    shared_scanner = validation + encoding
    for native_case in (
        ".unsignedInteger8",
        ".signedInteger8",
        ".unsignedInteger16",
        ".signedInteger16",
    ):
        if shared_scanner.count(f"case {native_case}:") != 1:
            errors.append(f"D83 residency optimization encoding case differs: {native_case}")
    if "try unsafe forEachCalibratedSample(volume) { index, sample in" not in encoding:
        errors.append("D83 residency optimization publication does not reuse the exact scanner")
    if "volume.calibratedValue(" in source:
        errors.append("D83 residency optimization retains checked per-voxel accessor overhead")
    for token in (
        "volume.storage.withUnsafeBytes",
        "volume.significantBits.highBit + 1 - volume.significantBits.bitsStored",
        "z * layout.zStrideBytes + y * layout.yStrideBytes",
        "sourceOffset += layout.xStrideBytes",
        "case .littleEndian:",
        "case .bigEndian:",
        "decodedStoredInteger(",
        "Int64(raw) - (Int64(1) << Int64(bitsStored))",
        "calibration.apply(to: storedValue)",
        "guard sample.isFinite",
        "Task.checkCancellation()",
    ):
        if token not in shared_scanner:
            errors.append(f"D83 residency optimization conversion token is absent: {token}")

    if "private let residentBufferDidAllocate" in source:
        debug_field = re.search(
            r"#if DEBUG\s+private let residentBufferDidAllocate[\s\S]*?#endif",
            source,
        )
        if debug_field is None:
            errors.append("D83 residency optimization test hook is retained in Release storage")
    if "residentBufferDidAllocate?()" in source:
        debug_invocation = re.search(
            r"#if DEBUG\s+residentBufferDidAllocate\?\(\)\s+#endif",
            source,
        )
        if debug_invocation is None:
            errors.append("D83 residency optimization test hook executes in Release")
    return errors


def test_witness_errors(tests: str) -> list[str]:
    errors: list[str] = []
    for token in (
        "D83MetalVolumeResidencyOptimizationTests",
        "exactEncodingSpecializedPublication",
        "cancelledDirectEncodingBalancesPhysicalLifetime",
        "exactPreflightCache",
        "encoding: .unsignedInteger8",
        "encoding: .signedInteger8",
        "encoding: .unsignedInteger16",
        "encoding: .signedInteger16",
        "byteOrder: .littleEndian",
        "byteOrder: .bigEndian",
        "actual.map(\\.bitPattern) == expected.map(\\.bitPattern)",
        "await residency.snapshot() == beforeResidency",
        "await resourceLedger.snapshot() == beforeLedger",
        "lifetimePhysicalAllocationCount == 1",
        "lifetimePhysicalReleaseCount == 1",
        "cumulativeReservedBytes == released.cumulativeReleasedBytes",
    ):
        if token not in tests:
            errors.append(f"D83 residency optimization test witness is absent: {token}")
    for forbidden in (
        "/Users/",
        "BEGIN OPENSSH PRIVATE KEY",
        "BEGIN RSA PRIVATE KEY",
        "DICOM",
        "patient",
        "Patient",
    ):
        if forbidden in tests:
            errors.append(f"D83 residency optimization test contains protected token: {forbidden}")
    return errors


def test_gate_errors(script: str) -> list[str]:
    errors: list[str] = []
    array = re.search(r"windowed_tests=\(\n(?P<body>.*?)\n\)", script, re.DOTALL)
    observed_tests = [] if array is None else re.findall(
        r'^\s*"([^"]+)"\s*$', array.group("body"), re.MULTILINE
    )
    if observed_tests != PHYSICAL_TEST_NAMES:
        errors.append("D83 residency optimization isolated physical test inventory differs")
    for token in (
        'skip_arguments+=(--skip "$test_name")',
        '"${skip_arguments[@]}" >"$log_file" 2>&1 || exit_code=1',
        'isolated_report="$result_directory/isolated-$isolated_index-swift-testing.xml"',
        '--filter "$test_name"',
        '--xunit-output "$isolated_base"',
        'python3 "$repository_root/Tools/validate_isolated_swift_test_xunit.py"',
        '"$isolated_report" "$test_name" >>"$log_file" 2>&1 || exit_code=1',
        "two windowed physical-Metal tests replayed in isolated processes",
    ):
        if token not in script:
            errors.append(
                f"D83 residency optimization isolated physical-test gate is absent: {token}"
            )
    if script.count('DEVELOPER_DIR="$developer_directory" swift test') != 2:
        errors.append("D83 residency optimization SwiftPM process topology differs")
    if script.count('--filter "$test_name"') != 1:
        errors.append("D83 residency optimization isolated filter count differs")
    if script.count('--xunit-output "$isolated_base"') != 1:
        errors.append("D83 residency optimization xUnit output count differs")
    for forbidden in ("|| true", "exit 0"):
        if forbidden in script:
            errors.append(
                f"D83 residency optimization physical-test gate bypass is present: {forbidden}"
            )
    return errors


def xunit_validator_errors(validator: str, tests: str) -> list[str]:
    errors: list[str] = []
    for token in (
        'qualified_test_name.rsplit(".", 1)',
        'root.findall(".//testsuite")',
        'root.findall(".//testcase")',
        'totals = {key: 0 for key in ("tests", "errors", "failures", "skipped")}',
        'expected_class = f"VoxeliaCoreFoundationTests.{suite_name}"',
        'expected_method = f"{test_name}()"',
        'totals != {"tests": 1, "errors": 0, "failures": 0, "skipped": 0}',
        "if len(cases) != 1:",
        'cases[0].get("classname") != expected_class',
        'cases[0].get("name") != expected_method',
        'root.findall(".//failure") or root.findall(".//error")',
        "return 0 if not errors else 1",
    ):
        if token not in validator:
            errors.append(f"D83 residency optimization xUnit validator token is absent: {token}")
    for token in (
        "test_exact_single_witness_passes",
        "test_zero_match_report_fails_closed",
        "test_substituted_identity_fails_closed",
        "test_failure_total_and_element_fail_closed",
        "test_malformed_report_fails_closed",
        'any("totals differ" in error for error in errors)',
        'any("case count differs" in error for error in errors)',
    ):
        if token not in tests:
            errors.append(
                f"D83 residency optimization xUnit validator self-test is absent: {token}"
            )
    if not validator.startswith("#!/usr/bin/env python3\n# SPDX-License-Identifier: MIT\n"):
        errors.append("D83 residency optimization xUnit validator SPDX header differs")
    if not tests.startswith("# SPDX-License-Identifier: MIT\n"):
        errors.append("D83 residency optimization xUnit validator test SPDX header differs")
    return errors


def execution_gate_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    paths = [
        root / "Scripts/test.sh",
        root / XUNIT_VALIDATOR_PATH,
        root / XUNIT_VALIDATOR_TEST_PATH,
        root / "Scripts/conformance.sh",
    ]
    for path in paths:
        if not path.is_file():
            errors.append(
                f"D83 residency optimization execution-gate path is absent: {path.relative_to(root)}"
            )
    if errors:
        return errors
    errors.extend(test_gate_errors(paths[0].read_text(encoding="utf-8")))
    errors.extend(
        xunit_validator_errors(
            paths[1].read_text(encoding="utf-8"),
            paths[2].read_text(encoding="utf-8"),
        )
    )
    conformance = paths[3].read_text(encoding="utf-8")
    if conformance.count('test_validate_isolated_swift_test_xunit.py') != 1:
        errors.append(
            "D83 residency optimization xUnit validator self-test gate differs"
        )
    return errors


def implementation_errors(root: Path = ROOT) -> list[str]:
    source_path = root / SOURCE_PATH
    test_path = root / TEST_PATH
    errors: list[str] = []
    for path in (source_path, test_path):
        if not path.is_file():
            errors.append(f"D83 residency optimization path is absent: {path.relative_to(root)}")
    if errors:
        return errors
    source = source_path.read_text(encoding="utf-8")
    tests = test_path.read_text(encoding="utf-8")
    errors.extend(residency_source_errors(source))
    errors.extend(test_witness_errors(tests))
    errors.extend(physical_witness_errors(root))
    errors.extend(execution_gate_errors(root))

    combined = source + "\n" + tests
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
        if forbidden in combined:
            errors.append(f"D83 residency optimization forbidden dependency present: {forbidden}")
    if not tests.startswith("// SPDX-License-Identifier: MIT\n"):
        errors.append("D83 residency optimization test SPDX identifier is absent")

    package = (root / "Package.swift").read_text(encoding="utf-8")
    if package.count(".library(") != 12 or "dependencies: []" not in package:
        errors.append("D83 residency optimization package boundary differs")
    for token in (
        ".macOS(.v15)",
        ".iOS(.v18)",
        ".tvOS(.v18)",
        ".visionOS(.v2)",
        "swiftLanguageModes: [.v6]",
    ):
        if token not in package:
            errors.append(f"D83 residency optimization package token is absent: {token}")

    registry = (root / "Sources/VoxeliaMetal/MetalRefusalRegistry.swift").read_text(
        encoding="utf-8"
    )
    suffixes = [int(value) for value in re.findall(r'row\("(\d{3})"', registry)]
    if suffixes != list(range(1, 38)):
        errors.append("D83 residency optimization changes the accepted Metal refusal set")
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
    print(
        json.dumps(
            {
                "schemaVersion": "1.0.0",
                "recordType": "post_ph12_d83_core_residency_optimization_static_check",
                "repository": "Raster-Lab/VoxeliaCore",
                "check": mode,
                "result": "passed" if not errors else "failed",
                "errorCount": len(errors),
            },
            sort_keys=True,
        )
    )
    for error in errors:
        print(error, file=sys.stderr)
    return 0 if not errors else 1


if __name__ == "__main__":
    raise SystemExit(main())
