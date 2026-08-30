#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Fail-closed checks for the PA-04 Core interaction transaction candidate."""

from __future__ import annotations

import json
import re
import subprocess
import sys
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parents[1]
CONTROL_ID = "POST-PH12-PA04-CORE-INTERACTION-001"
BASE_COMMIT = "dd1e0b70961d8d6fb546a600b3b8e812e1badc44"
BASE_TREE = "049313b2d27de9175665455074e3e2a8bd787c2f"
IMPLEMENTATION_COMMIT = "f244979135ba2f390ab3ed14ab43429eb0152c14"
IMPLEMENTATION_TREE = "3a534b3c10f51b21f8a2924ded06375e25458776"
ARCHITECTURE_SHA256 = "12aea35ac764a797085125d88f863303e1a4fbe5b1bb5c6bca1c53cbedaad174"
GOVERNANCE = "Governance/POST_PH12_PA04_INTERACTION_GOVERNANCE.json"
REQUIREMENTS_PATH = "Governance/POST_PH12_PA04_INTERACTION_REQUIREMENTS.json"
TRACEABILITY_PATH = "Governance/POST_PH12_PA04_INTERACTION_TRACEABILITY.json"
REFUSAL_PATH = "Governance/POST_PH12_PA04_INTERACTION_REFUSAL_REGISTRY.json"
OWNERSHIP_PATH = "Governance/POST_PH12_PA04_INTERACTION_API_OWNERSHIP.json"
QUALIFICATION_PATH = "Governance/POST_PH12_PA04_INTERACTION_LOCAL_QUALIFICATION.json"
ARCHITECTURE_PATH = "Governance/POST_PH12_PA04_INTERACTION_ARCHITECTURE.md"
REQUIREMENTS = {f"REQ-CORE-PA04-INT-{number:03d}" for number in range(1, 11)}
TESTS = {f"PA04-INT-T{number:03d}" for number in range(1, 12)}
REFUSALS = [
    ("VOX-INT-001", "safety", "invalidEpoch"),
    ("VOX-INT-002", "safety", "epochOverflow"),
    ("VOX-INT-003", "safety", "invalidRevision"),
    ("VOX-INT-004", "safety", "revisionOverflow"),
    ("VOX-INT-005", "operational", "gestureAlreadyActive"),
    ("VOX-INT-006", "operational", "gestureNotActive"),
    ("VOX-INT-007", "safety", "sessionIdentityMismatch"),
    ("VOX-INT-008", "safety", "gestureIdentityMismatch"),
    ("VOX-INT-009", "safety", "epochMismatch"),
    ("VOX-INT-010", "operational", "staleRevision"),
    ("VOX-INT-011", "safety", "revisionMismatch"),
    ("VOX-INT-012", "safety", "intentMismatch"),
    ("VOX-INT-013", "operational", "sessionClosed"),
]
PUBLIC_TYPES = {
    "InteractionCancellation",
    "InteractionContractError",
    "InteractionEpoch",
    "InteractionGestureIdentity",
    "InteractionIntent",
    "InteractionIntentDecision",
    "InteractionRefusalRegistry",
    "InteractionRenderState",
    "InteractionRevision",
    "InteractionSessionClosure",
    "InteractionSessionIdentity",
    "InteractionSettledHandoff",
    "InteractionSettledHandoffDecision",
    "InteractionSuppressionReason",
    "InteractionTransactionSession",
    "InteractionTransactionSnapshot",
}
GATE_DIGESTS = {
    "lint": "f34522f35e99969020cf5d8f8317f34cc3ce2eb9a432c72312d436004449c936",
    "conformance": "f2b159950f2b20b277c2061863fc530adcd71cb92de6dde44adac2c8d022bc91",
    "build": "7f30c3c1c49e506683b4de8d9f4444b281fd716951b607f651495326aee9e8ad",
    "test": "744395f0d80aae47c5f6740ec9faedbffebd297edc5883d0437e0a3233ca446b",
    "platform-probes": "5ef564328a0b19c7ba4b02467eec4ee96b4650c08dbdbad676387fc5e0d74b0b",
    "metal-artifact-replay": "f8478ba9bd25c72ff8b270ef7c13c9b8fe2d75946a6701e9e7f2298dbd31434b",
    "verify": "87c7281e7171ae19153e48d36a222ce753f911a98c2f576ab65f2f1535789887",
}


def load_json(relative: str, root: Path = ROOT) -> Any:
    return json.loads((root / relative).read_text(encoding="utf-8"))


def command(root: Path, *arguments: str) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run(arguments, cwd=root, capture_output=True, check=False)


def requirements_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    requirements = load_json(REQUIREMENTS_PATH, root)
    traceability = load_json(TRACEABILITY_PATH, root)
    requirement_rows = requirements.get("requirements", [])
    test_rows = traceability.get("tests", [])
    requirement_ids = [str(row.get("id", "")) for row in requirement_rows]
    test_ids = [str(row.get("id", "")) for row in test_rows]
    if requirements.get("controlId") != CONTROL_ID:
        errors.append("PA04 interaction requirement control identifier differs")
    if set(requirement_ids) != REQUIREMENTS or len(requirement_ids) != len(REQUIREMENTS):
        errors.append("PA04 interaction requirement identifiers differ or duplicate")
    if traceability.get("controlId") != CONTROL_ID:
        errors.append("PA04 interaction traceability control identifier differs")
    if set(test_ids) != TESTS or len(test_ids) != len(TESTS):
        errors.append("PA04 interaction test identifiers differ or duplicate")
    traced: dict[str, set[str]] = {identifier: set() for identifier in REQUIREMENTS}
    for row in test_rows:
        test_id = str(row.get("id", ""))
        for requirement in row.get("requirements", []):
            if requirement not in traced:
                errors.append(f"{test_id}: unknown requirement {requirement}")
            else:
                traced[requirement].add(test_id)
    for row in requirement_rows:
        identifier = str(row.get("id", ""))
        declared = set(row.get("verification", []))
        if identifier in traced and declared != traced[identifier]:
            errors.append(f"{identifier}: declared and traced verification differ")
    if any(not tests for tests in traced.values()):
        errors.append("PA04 interaction requirements are not fully covered")
    return errors


def governance_errors(root: Path = ROOT) -> list[str]:
    errors = requirements_errors(root)
    governance = load_json(GOVERNANCE, root)
    expected = {
        "controlId": CONTROL_ID,
        "programmeControlId": "POST-PH12-2026-08-28-rasteroneimage-adoption-entry-001",
        "finalArchitectureEntrySha256": ARCHITECTURE_SHA256,
        "baseAcceptedCommit": BASE_COMMIT,
        "baseAcceptedTree": BASE_TREE,
        "implementationBranch": "codex/pa04-interaction-intents",
        "implementationCommit": IMPLEMENTATION_COMMIT,
        "implementationTree": IMPLEMENTATION_TREE,
        "owner": "VoxeliaInteraction",
        "targetDependencies": ["VoxeliaCore", "VoxeliaRendering"],
        "externalPackageDependencies": [],
        "publicProducts": 12,
        "strictMemorySafety": True,
        "boundedState": True,
        "legacySourceCopied": False,
        "legacyRepositoryUse": "prohibited_source_dependency_fallback_mirror_and_rollback",
        "localQualificationRecord": QUALIFICATION_PATH,
        "acceptanceClaim": False,
        "mainMergeClaim": False,
        "tagClaim": False,
        "releaseClaim": False,
        "clinicalClaim": False,
        "patientUseClaim": False,
        "truthState": "locally_qualified_candidate_not_accepted_not_merged",
    }
    for key, value in expected.items():
        if governance.get(key) != value:
            errors.append(f"PA04 interaction governance field differs: {key}")
    if set(governance.get("contract", {}).get("lifecycle", [])) != {
        "begin", "update", "end", "cancel", "close",
    }:
        errors.append("PA04 interaction lifecycle governance differs")
    expected_out = {
        "UI gesture recognition",
        "application or product policy",
        "Medical or DICOM meaning",
        "persistent Metal residency",
        "render-session execution",
        "renderer selection or default changes",
        "runtime fallback",
    }
    if set(governance.get("outOfScope", [])) != expected_out:
        errors.append("PA04 interaction scope exclusions differ")

    refusals = load_json(REFUSAL_PATH, root)
    refusal_rows = [
        (row.get("code"), row.get("severity"), row.get("case"))
        for row in refusals.get("entries", [])
    ]
    if refusals.get("controlId") != CONTROL_ID or refusal_rows != REFUSALS:
        errors.append("PA04 interaction refusal registry differs")

    ownership = load_json(OWNERSHIP_PATH, root)
    if (
        ownership.get("controlId") != CONTROL_ID
        or ownership.get("module") != "VoxeliaInteraction"
        or set(ownership.get("publicTypes", [])) != PUBLIC_TYPES
        or ownership.get("otherRepositoryTypesExposed") != []
        or ownership.get("uiTypesExposed") != []
        or ownership.get("metalTypesExposed") != []
    ):
        errors.append("PA04 interaction API ownership differs")

    qualification = load_json(QUALIFICATION_PATH, root)
    if (
        qualification.get("controlId") != CONTROL_ID
        or qualification.get("implementationCommit") != IMPLEMENTATION_COMMIT
        or qualification.get("implementationTree") != IMPLEMENTATION_TREE
        or qualification.get("sourceStateCleanAtQualification") is not True
        or qualification.get("truthState")
        != "local_candidate_qualification_passed_not_accepted_not_merged"
    ):
        errors.append("PA04 interaction qualification binding differs")
    observed_gates = {
        str(row.get("name")): str(row.get("resultSha256"))
        for row in qualification.get("gates", [])
        if row.get("result") == "passed"
    }
    if observed_gates != GATE_DIGESTS:
        errors.append("PA04 interaction qualification gate evidence differs")
    if qualification.get("testSummary") != {
        "swiftTests": 138,
        "swiftSuites": 27,
        "newInteractionTests": 10,
    }:
        errors.append("PA04 interaction qualification test summary differs")
    for key in (
        "patientDerivedMaterialUsed",
        "legacySourceUsed",
        "acceptanceClaim",
        "mainMergeClaim",
        "releaseClaim",
        "clinicalClaim",
        "patientUseClaim",
    ):
        if qualification.get(key) is not False:
            errors.append(f"PA04 interaction qualification claim differs: {key}")

    architecture = (root / ARCHITECTURE_PATH).read_text(encoding="utf-8")
    for token in (
        ARCHITECTURE_SHA256,
        "InteractionTransactionSession",
        "RenderPolicyInteractionIdentity",
        "unbounded gesture history",
        "Raster-Lab/Voxelia",
    ):
        if token not in architecture:
            errors.append(f"PA04 interaction architecture token absent: {token}")
    return errors


def implementation_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    if command(root, "git", "cat-file", "-e", f"{BASE_COMMIT}^{{commit}}").returncode:
        return ["PA04 interaction baseline commit is unavailable"]
    if command(root, "git", "merge-base", "--is-ancestor", BASE_COMMIT, "HEAD").returncode:
        errors.append("PA04 interaction candidate does not descend from its exact baseline")
    base_tree = command(root, "git", "rev-parse", f"{BASE_COMMIT}^{{tree}}")
    if base_tree.returncode or base_tree.stdout.decode().strip() != BASE_TREE:
        errors.append("PA04 interaction baseline tree differs")

    package = (root / "Package.swift").read_text(encoding="utf-8")
    if package.count(".library(") != 12 or "dependencies: []" not in package:
        errors.append("PA04 interaction changes twelve-product or zero-external boundary")
    dependency_token = (
        'name: "VoxeliaInteraction",\n'
        '            dependencies: ["VoxeliaCore", "VoxeliaRendering"],'
    )
    if "".join(dependency_token) not in package:
        errors.append("VoxeliaInteraction direct dependency closure differs")
    for token in (
        ".macOS(.v15)",
        ".iOS(.v18)",
        ".tvOS(.v18)",
        ".visionOS(.v2)",
        "swiftLanguageModes: [.v6]",
        "name: \"VoxeliaInteraction\"",
        "swiftSettings: [.strictMemorySafety()]",
    ):
        if token not in package:
            errors.append(f"PA04 package invariant token absent: {token}")

    source_directory = root / "Sources/VoxeliaInteraction"
    expected_sources = {
        "PH00Marker.swift",
        "InteractionContractError.swift",
        "InteractionIdentity.swift",
        "InteractionRefusalRegistry.swift",
        "InteractionRenderState.swift",
        "InteractionTransaction.swift",
    }
    observed_sources = {item.name for item in source_directory.glob("*.swift")}
    if observed_sources != expected_sources:
        errors.append("VoxeliaInteraction source inventory differs")
    source_texts: dict[str, str] = {}
    for item in sorted(source_directory.glob("*.swift")):
        text = item.read_text(encoding="utf-8")
        source_texts[item.name] = text
        if not text.startswith("// SPDX-License-Identifier: MIT\n"):
            errors.append(f"{item.name}: SPDX identifier absent")
        if "#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))" not in text:
            errors.append(f"{item.name}: Apple platform guard absent")
        if "#if !arch(arm64)" not in text:
            errors.append(f"{item.name}: ARM64 guard absent")
        imports = set(re.findall(r"^import (\w+)$", text, re.MULTILINE))
        if not imports.issubset({"VoxeliaCore", "VoxeliaRendering"}):
            errors.append(f"{item.name}: renderer-neutral import boundary differs")
    all_source = "\n".join(source_texts.values())
    for token in (
        "RasterOneImage",
        "VoxeliaMedical",
        "DICOM",
        "VTK",
        "UIKit",
        "SwiftUI",
        "AppKit",
        "import Metal",
        "OneRender",
    ):
        if token in all_source:
            errors.append(f"VoxeliaInteraction contains forbidden concept or dependency: {token}")
    for token in (
        "public actor InteractionTransactionSession",
        "public func begin(",
        "public func update(",
        "public func end(",
        "public func cancel(",
        "public func close()",
        "public func intentDecision(",
        "public func settledHandoffDecision(",
        "public let renderPolicyInteractionIdentity: RenderPolicyInteractionIdentity",
        "private var activeIntent: InteractionIntent?",
        "private var settledHandoff: InteractionSettledHandoff?",
        "private var cancellation: InteractionCancellation?",
        "private var closure: InteractionSessionClosure?",
    ):
        if token not in all_source:
            errors.append(f"PA04 interaction contract token absent: {token}")
    if "[InteractionIntent]" in all_source or "interactionHistory" in all_source:
        errors.append("VoxeliaInteraction introduces unbounded intent history")

    transaction = source_texts.get("InteractionTransaction.swift", "")
    bridge_start = transaction.find("var policySourceEncoder")
    bridge_end = transaction.find("var encoder = CanonicalDigestEncoder", bridge_start + 1)
    bridge = transaction[bridge_start:bridge_end]
    for token in (
        "sessionIdentity.digest",
        "gestureIdentity.digest",
        "epoch.rawValue",
        "render-policy-identity-source.v1",
        "render-policy-identity-bridge.v1",
    ):
        if token not in bridge:
            errors.append(f"Core-owned render-policy bridge token absent: {token}")
    if "revision" in bridge or "state" in bridge:
        errors.append("render-policy identity incorrectly varies by revision or render state")

    error_text = source_texts.get("InteractionContractError.swift", "")
    case_lines = [
        line.strip() for line in error_text.splitlines() if line.strip().startswith("case ")
    ]
    if len(case_lines) != len(REFUSALS) or any("(" in line for line in case_lines):
        errors.append("InteractionContractError cases are not exhaustive and payload free")

    changed = command(root, "git", "diff", "--name-status", BASE_COMMIT, "--")
    allowed_exact = {
        "AGENTS.md",
        "Package.swift",
        "Scripts/conformance.sh",
        "Tests/VoxeliaCoreFoundationTests/PA04InteractionTransactionTests.swift",
        "Tools/post_ph12_direct_presentation_check.py",
        "Tools/post_ph12_pa04_interaction_check.py",
        "Tools/Tests/test_post_ph12_pa04_interaction_check.py",
    }
    allowed_prefixes = (
        "Sources/VoxeliaInteraction/",
        "Governance/POST_PH12_PA04_INTERACTION_",
    )
    if changed.returncode:
        errors.append("PA04 interaction change inventory could not be read")
    else:
        for line in changed.stdout.decode("utf-8").splitlines():
            fields = line.split("\t")
            status, path = fields[0], fields[-1]
            if status.startswith(("D", "R")):
                errors.append(f"PA04 interaction candidate deletes or renames a path: {path}")
            if path not in allowed_exact and not path.startswith(allowed_prefixes):
                errors.append(f"PA04 interaction candidate changes unauthorized path: {path}")
    untracked = command(root, "git", "ls-files", "--others", "--exclude-standard")
    for path in untracked.stdout.decode("utf-8").splitlines():
        if path not in allowed_exact and not path.startswith(allowed_prefixes):
            errors.append(f"PA04 interaction candidate adds unauthorized path: {path}")
    return errors


def conformance_errors(root: Path = ROOT) -> list[str]:
    errors = governance_errors(root)
    errors.extend(implementation_errors(root))
    return errors


def main() -> int:
    if len(sys.argv) > 1 and sys.argv[1] != "conformance":
        print(f"unknown mode: {sys.argv[1]}", file=sys.stderr)
        return 2
    errors = conformance_errors(ROOT)
    print(json.dumps({
        "schemaVersion": "1.0.0",
        "recordType": "post_ph12_pa04_interaction_static_check",
        "repository": "Raster-Lab/VoxeliaCore",
        "check": "conformance",
        "result": "passed" if not errors else "failed",
        "errorCount": len(errors),
    }, sort_keys=True))
    for error in errors:
        print(error, file=sys.stderr)
    return 0 if not errors else 1


if __name__ == "__main__":
    raise SystemExit(main())
