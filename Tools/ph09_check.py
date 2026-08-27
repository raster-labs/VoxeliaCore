#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Fail-closed PH-09 consolidated Core acceptance checks."""

from __future__ import annotations

import hashlib
import json
import re
import sys
from pathlib import Path
from typing import Any

import ph00_check
import ph08_check
import ph08_metal_check


ROOT = Path(__file__).resolve().parents[1]
ACCEPTED_CORE_COMMIT = "816d49b14ffbbfd386a4d84efd91935d2a07145d"
ACCEPTED_VALIDATION_COMMIT = "48625eba284b94d0d136f55d0af8ee578a2fae0b"
ACCEPTED_CORE_TREE = "9a58bb659dffd5ed39511914c4a8ae80b08453e4"
PH08_ACCEPTANCE_SHA256 = "6030afbbfefd5204c215c49c6641510273b3f21ceb2cf4e53934628c7c88da35"
PH08_SEALED_MANIFEST_SHA256 = "515d6a21f3009a8fd9e654a7cf574949d758bf2b13f6717101f67104495da7b3"
PH08_CANONICAL_REPLAY_SHA256 = "0b10770f243c8e6c62976afc327592ecd0af854363c1391c0a531f81533ca756"
EXPECTED_SOURCE_FILE_COUNT = 48
EXPECTED_SOURCE_MANIFEST_SHA256 = "0014dc8b586ac42d67e1f269cf01d4c95af8f26b9f3e86554f80471f60fe7790"
EXPECTED_PUBLIC_DECLARATION_COUNT = 127
EXPECTED_PUBLIC_INVENTORY_SHA256 = "acc01c64a63ad2902364c5fcd9627b6a719a343bfd169351ff7a91348d6c2483"
EXPECTED_PUBLIC_BY_TARGET = {
    "VoxeliaCPU": 12, "VoxeliaCompression": 0, "VoxeliaCore": 9,
    "VoxeliaExecution": 13, "VoxeliaGeometry": 6, "VoxeliaImaging": 16,
    "VoxeliaInteraction": 0, "VoxeliaMetal": 6, "VoxeliaPhotorealistic": 0,
    "VoxeliaRendering": 46, "VoxeliaSpatial": 8, "VoxeliaStorage": 11,
}
EXPECTED_REQUIREMENTS = {f"REQ-CORE-PH09-{number:03d}" for number in range(1, 9)}
EXPECTED_TESTS = {f"PH09-T{number:03d}" for number in range(1, 14)}
EXPECTED_PRIOR_REQUIREMENT_COUNT = 86
EXPECTED_PRIOR_TEST_COUNT = 159
EXPECTED_REFUSAL_COUNT = 127
IMPLEMENTATION_COMMIT = "64f9ee4a55c31689e07444bb21938891889e8fde"
IMPLEMENTATION_TREE = "1326e9a9bf50a3e24bb092cd7e176740ebf3ec6e"
PUBLIC_PATTERN = re.compile(
    r"(?m)^public\s+(?:(?:final\s+)?(?:struct|enum|class|actor|protocol|typealias)|"
    r"(?:static\s+)?(?:func|var|let)|init)\s*([A-Za-z_][A-Za-z0-9_]*)?"
)


def load_json(relative: str, root: Path = ROOT) -> Any:
    return json.loads((root / relative).read_text(encoding="utf-8"))


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def source_inventory(root: Path = ROOT) -> dict[str, Any]:
    files = sorted((root / "Sources").rglob("*.swift"))
    manifest_rows: list[str] = []
    public_rows: list[str] = []
    by_target = {target: 0 for target in EXPECTED_PUBLIC_BY_TARGET}
    for item in files:
        relative = str(item.relative_to(root))
        data = item.read_bytes()
        manifest_rows.append(f"{relative}\0{sha256(data)}\n")
        for match in PUBLIC_PATTERN.finditer(data.decode("utf-8")):
            name = match.group(1) or "init"
            public_rows.append(f"{relative}:{name}")
            by_target[relative.split("/")[1]] += 1
    return {
        "sourceFileCount": len(files),
        "sourceManifestSha256": sha256("".join(manifest_rows).encode("utf-8")),
        "publicDeclarationCount": len(public_rows),
        "publicInventorySha256": sha256(("\n".join(public_rows) + "\n").encode("utf-8")),
        "publicDeclarationsByTarget": by_target,
    }


def source_freeze_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    actual = source_inventory(root)
    expected = {
        "sourceFileCount": EXPECTED_SOURCE_FILE_COUNT,
        "sourceManifestSha256": EXPECTED_SOURCE_MANIFEST_SHA256,
        "publicDeclarationCount": EXPECTED_PUBLIC_DECLARATION_COUNT,
        "publicInventorySha256": EXPECTED_PUBLIC_INVENTORY_SHA256,
        "publicDeclarationsByTarget": EXPECTED_PUBLIC_BY_TARGET,
    }
    if actual != expected:
        errors.append("PH-09 accepted source or public API freeze differs")
    frozen = load_json("Governance/PH09_PUBLIC_API_FREEZE.json", root)
    for key, value in expected.items():
        if frozen.get(key) != value:
            errors.append(f"PH-09 public API freeze field differs: {key}")
    if frozen.get("baseAcceptedCommit") != ACCEPTED_CORE_COMMIT:
        errors.append("PH-09 public API freeze accepted commit differs")
    if frozen.get("baseAcceptedTree") != ACCEPTED_CORE_TREE:
        errors.append("PH-09 public API freeze accepted tree differs")
    if frozen.get("runtimeContractChangePermitted") is not False:
        errors.append("PH-09 public API freeze permits runtime contract change")
    return errors


def prior_phase_audit_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    requirement_files = sorted((root / "Governance").glob("PH*_REQUIREMENTS.json"))
    traceability_files = sorted((root / "Governance").glob("PH*_TRACEABILITY.json"))
    requirement_files = [item for item in requirement_files if "PH09" not in item.name]
    traceability_files = [item for item in traceability_files if "PH09" not in item.name]
    requirements: set[str] = set()
    tests: set[str] = set()
    requirement_total = 0
    test_total = 0
    for item in requirement_files:
        rows = json.loads(item.read_text(encoding="utf-8")).get("requirements", [])
        ids = [str(row.get("id", "")) for row in rows]
        requirement_total += len(ids)
        if len(ids) != len(set(ids)) or requirements & set(ids):
            errors.append(f"{item.name}: prior requirement identifiers are duplicated")
        requirements.update(ids)
    covered: set[str] = set()
    for item in traceability_files:
        rows = json.loads(item.read_text(encoding="utf-8")).get("tests", [])
        ids = [str(row.get("id", "")) for row in rows]
        test_total += len(ids)
        if len(ids) != len(set(ids)) or tests & set(ids):
            errors.append(f"{item.name}: prior test identifiers are duplicated")
        tests.update(ids)
        covered.update(str(row.get("requirement", "")) for row in rows)
    if requirement_total != EXPECTED_PRIOR_REQUIREMENT_COUNT:
        errors.append("PH-09 prior requirement count differs")
    if test_total != EXPECTED_PRIOR_TEST_COUNT:
        errors.append("PH-09 prior traceability count differs")
    if covered != requirements:
        errors.append("PH-09 prior requirements are not exactly covered")
    refusal_codes: list[str] = []
    for item in sorted((root / "Governance").glob("PH*_REFUSAL_REGISTRY.json")):
        refusal_codes.extend(
            str(row.get("code", ""))
            for row in json.loads(item.read_text(encoding="utf-8")).get("entries", [])
        )
    refusal_codes.extend(sorted(ph08_metal_check.EXPECTED_REFUSALS))
    if len(refusal_codes) != EXPECTED_REFUSAL_COUNT or len(set(refusal_codes)) != EXPECTED_REFUSAL_COUNT:
        errors.append("PH-09 consolidated refusal identities differ or are duplicated")
    audit = load_json("Governance/PH09_CONSOLIDATED_AUDIT.json", root)
    expected_audit = {
        "requirementCount": EXPECTED_PRIOR_REQUIREMENT_COUNT,
        "traceabilityTestCount": EXPECTED_PRIOR_TEST_COUNT,
        "governedRefusalIdentityCount": EXPECTED_REFUSAL_COUNT,
        "refusalIdentitiesUnique": True,
        "requirementsFullyCovered": True,
        "sourceTestsCopied": False,
        "patientDerivedMaterialUsed": False,
        "legacyRuntimeDependencyUsed": False,
        "acceptanceClaim": False,
    }
    for key, value in expected_audit.items():
        if audit.get(key) != value:
            errors.append(f"PH-09 consolidated audit field differs: {key}")
    return errors


def registry_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    controlled = load_json("Docs/CONTROLLED_INPUT.json", root)
    entry = controlled.get("ph08EntryGate", {})
    expected_entry = {
        "releaseTrainId": "PH08-2026-08-27-resource-performance-001",
        "acceptedRecordSha256": PH08_ACCEPTANCE_SHA256,
        "sealedManifestSha256": PH08_SEALED_MANIFEST_SHA256,
        "canonicalReplaySha256": PH08_CANONICAL_REPLAY_SHA256,
        "actualDeviceMeasurementSha256": "b9c1813f4cdd25b3b1cb49ce5374fab5c093afba97591e5d3515ebd3b199d840",
        "coreCommit": ACCEPTED_CORE_COMMIT,
        "validationCommit": ACCEPTED_VALIDATION_COMMIT,
        "status": "verified",
    }
    if controlled.get("phase") != "PH-09" or entry != expected_entry:
        errors.append("PH-09 controlled input accepted PH-08 binding differs")
    requirements = load_json("Governance/PH09_REQUIREMENTS.json", root)
    requirement_rows = requirements.get("requirements", [])
    requirement_ids = [str(row.get("id", "")) for row in requirement_rows]
    if len(requirement_ids) != len(set(requirement_ids)) or set(requirement_ids) != EXPECTED_REQUIREMENTS:
        errors.append("PH-09 requirement identifiers differ")
    trace_rows = load_json("Governance/PH09_TRACEABILITY.json", root).get("tests", [])
    test_ids = [str(row.get("id", "")) for row in trace_rows]
    if len(test_ids) != len(set(test_ids)) or set(test_ids) != EXPECTED_TESTS:
        errors.append("PH-09 traceability identifiers differ")
    if {str(row.get("requirement", "")) for row in trace_rows} != EXPECTED_REQUIREMENTS:
        errors.append("PH-09 traceability does not cover every requirement")
    governance = load_json("Governance/PH09_GOVERNANCE.json", root)
    if governance.get("implementationCommit") != IMPLEMENTATION_COMMIT:
        errors.append("PH-09 governance implementation commit differs")
    if governance.get("implementationTree") != IMPLEMENTATION_TREE:
        errors.append("PH-09 governance implementation tree differs")
    if governance.get("acceptanceClaim") is not False:
        errors.append("PH-09 governance makes an acceptance claim")
    scope = governance.get("implementationScope", {})
    if scope.get("newRuntimeContracts") is not False or scope.get("publicAPIExpansion") is not False:
        errors.append("PH-09 governance expands runtime scope")
    if scope.get("boundaryOnlyTargets") != ["VoxeliaCompression"]:
        errors.append("PH-09 Compression boundary differs")
    if scope.get("deferredTargets") != ["VoxeliaInteraction", "VoxeliaPhotorealistic"]:
        errors.append("PH-09 deferred targets differ")
    qualification_path = root / "Governance/PH09_LOCAL_QUALIFICATION.json"
    if governance.get("localQualificationComplete") is True:
        if not qualification_path.is_file():
            errors.append("PH-09 completed local qualification record is absent")
        else:
            qualification = json.loads(qualification_path.read_text(encoding="utf-8"))
            if qualification.get("implementationCommit") != IMPLEMENTATION_COMMIT:
                errors.append("PH-09 qualification implementation commit differs")
            if qualification.get("implementationTree") != IMPLEMENTATION_TREE:
                errors.append("PH-09 qualification implementation tree differs")
            if qualification.get("qualificationSourceCommit") != "ccf92ecf243d5795c375c38cf9ad654b919208ae":
                errors.append("PH-09 qualification source commit differs")
            if qualification.get("acceptanceClaim") is not False:
                errors.append("PH-09 qualification makes an acceptance claim")
            gates = qualification.get("gates", [])
            if {str(row.get("name")) for row in gates} != {
                "lint", "conformance", "build", "test", "platform-probes", "verify",
            } or any(row.get("result") != "passed" for row in gates):
                errors.append("PH-09 local qualification gate set differs")
            platforms = qualification.get("platforms", [])
            if {str(row.get("name")) for row in platforms} != {
                "macOS", "iOS", "tvOS", "visionOS",
            } or any(row.get("architecture") != "arm64" or row.get("result") != "passed" for row in platforms):
                errors.append("PH-09 local qualification platform matrix differs")
            if qualification.get("testSummary") != {
                "swiftTests": 119, "swiftSuites": 25,
                "staticNegativeTests": 53, "ph09CrossPhaseTests": 3,
            }:
                errors.append("PH-09 local qualification test summary differs")
            if qualification.get("sourceStateCleanAtQualification") is not True:
                errors.append("PH-09 local qualification source state was not clean")
            if qualification.get("actualDeviceQualification") != "pending_independent_validation_replay":
                errors.append("PH-09 Core claims an actual-device qualification")
    errors.extend(source_freeze_errors(root))
    errors.extend(prior_phase_audit_errors(root))
    return errors


def conformance_errors(root: Path = ROOT) -> list[str]:
    errors = ph08_check.conformance_errors(root)
    errors.extend(registry_errors(root))
    return errors


def main() -> int:
    mode = sys.argv[1] if len(sys.argv) > 1 else "conformance"
    if mode not in {"lint", "conformance"}:
        print(f"unknown mode: {mode}", file=sys.stderr)
        return 2
    errors = ph00_check.lint_errors(ROOT) if mode == "lint" else conformance_errors(ROOT)
    print(json.dumps({
        "schemaVersion": "1.0.0", "recordType": "ph09_static_check",
        "repository": "Raster-Lab/VoxeliaCore", "check": mode,
        "result": "passed" if not errors else "failed", "errorCount": len(errors),
    }, sort_keys=True))
    for error in errors:
        print(error, file=sys.stderr)
    return 0 if not errors else 1


if __name__ == "__main__":
    raise SystemExit(main())
