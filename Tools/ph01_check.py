#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Static PH-01 value and error foundation checks for VoxeliaCore."""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path
from typing import Any

import ph00_check


ROOT = Path(__file__).resolve().parents[1]
ACTIVE_TARGETS = {"VoxeliaSpatial", "VoxeliaCore"}
SCAFFOLD_TARGETS = set(ph00_check.EXPECTED_GRAPH) - ACTIVE_TARGETS
ACTIVE_FILES = {
    "VoxeliaSpatial": {
        "AffineTransform3D.swift",
        "CartesianFrame3D.swift",
        "FiniteSpatialValues.swift",
        "SpatialContractError.swift",
    },
    "VoxeliaCore": {
        "CanonicalDigest.swift",
        "CheckedArithmetic.swift",
        "CoreContractError.swift",
        "VoxeliaRefusalRegistry.swift",
    },
}
ALLOWED_IMPORTS = {
    "VoxeliaSpatial": set(),
    "VoxeliaCore": {"CryptoKit", "Foundation", "VoxeliaSpatial"},
}
REQUIRED_PUBLIC_NAMES = {
    "FinitePoint3D",
    "FiniteVector3D",
    "UnitVector3D",
    "AffineTransform3D",
    "CartesianFrame3D",
    "SpatialField",
    "FrameHandedness",
    "SpatialContractError",
    "VoxeliaDigest",
    "VoxeliaDigestDomain",
    "CanonicalDigestEncoder",
    "VoxeliaOpaqueIdentity",
    "VoxeliaCheckedArithmetic",
    "CoreContractError",
    "VoxeliaRefusalSeverity",
    "VoxeliaRefusalIdentity",
    "VoxeliaRefusalRegistry",
}
EXPECTED_REQUIREMENTS = {f"REQ-CORE-PH01-{number:03d}" for number in range(1, 11)}
EXPECTED_TESTS = {f"PH01-T{number:03d}" for number in range(1, 16)}
EXPECTED_ENTRY_GATE = {
    "acceptedAttestationSha256": "e3b1aa78da8ef3b9f116eaab0b8bb6f6dce85914c479701320aef990578323ed",
    "acceptedAttestationSignatureSha256": "c76bd40a8b5b936a4bb45e0e690a9cfef48061924280d4d6d4fe0aea4d4b9de3",
    "canonicalReplaySha256": "38e0f5495fd93e12bc650355a98e2a3c5cfe667ac89bed24c836cb62387f3605",
}
EXPECTED_REUSE = {
    "REUSE-CORE-PH01-001": {
        "sourceCommit": "cbb8eaf2b866f75288c89c795dc871a17fa6b94e",
        "sourceBlobSha256": [
            "225d1afbd80eff9500fcad1e13b86cbc003440c39970d3919312ebe2f72bb950",
            "70f4227e35c77037e6d45b04c286d2adf0d6b41a032e26cbb40fc90d7431a7ad",
        ],
    },
    "REUSE-CORE-PH01-002": {
        "sourceCommit": "bfeaf35e8d0a042753f38b5445f1b4f469530946",
        "sourceBlobSha256": "98cae42b977af20db496f613e4a141f978c8e9f9a144c9204ff42540251bcb5b",
    },
}
EXPECTED_REFUSALS = {
    "VOX-SPA-001": ("SpatialContractError", "nonFiniteValue", "safety"),
    "VOX-SPA-002": ("SpatialContractError", "invalidElementCount", "operational"),
    "VOX-SPA-003": ("SpatialContractError", "nonAffineTransform", "safety"),
    "VOX-SPA-004": ("SpatialContractError", "singularTransform", "safety"),
    "VOX-SPA-005": ("SpatialContractError", "illConditionedTransform", "safety"),
    "VOX-SPA-006": ("SpatialContractError", "inverseResidualExceeded", "safety"),
    "VOX-SPA-007": ("SpatialContractError", "zeroLengthVector", "safety"),
    "VOX-SPA-008": ("SpatialContractError", "nonUnitVector", "safety"),
    "VOX-SPA-009": ("SpatialContractError", "nonOrthonormalFrame", "safety"),
    "VOX-SPA-010": ("SpatialContractError", "unexpectedHandedness", "safety"),
    "VOX-COR-001": ("CoreContractError", "invalidDigestByteCount", "operational"),
    "VOX-COR-002": ("CoreContractError", "invalidDigestHex", "operational"),
    "VOX-COR-003": ("CoreContractError", "invalidDigestDomain", "operational"),
    "VOX-COR-004": ("CoreContractError", "nonFiniteCanonicalScalar", "safety"),
    "VOX-COR-005": ("CoreContractError", "negativeArithmeticOperand", "operational"),
    "VOX-COR-006": ("CoreContractError", "arithmeticOverflow", "operational"),
}
IMPORT_PATTERN = re.compile(r"(?m)^\s*import\s+([A-Za-z_][A-Za-z0-9_]*)")
PUBLIC_NAME_PATTERN = re.compile(
    r"(?m)^public\s+(?:struct|enum|class|actor|protocol|typealias)\s+([A-Za-z_][A-Za-z0-9_]*)"
)
DANGEROUS_SOURCE_PATTERNS = {
    "force try": re.compile(r"\btry\s*!"),
    "fatal error": re.compile(r"\bfatalError\s*\("),
    "precondition failure": re.compile(r"\bpreconditionFailure\s*\("),
    "unsafe operation": re.compile(r"\b(?:Unsafe[A-Za-z0-9_]*|withUnsafe[A-Za-z0-9_]*)\b"),
}
PROHIBITED_SOURCE_TERM = re.compile(
    r"\b(?:DICOM|Medical|Patient|Anatomical|PACS|VTK|OneRenderV2?|OneVoxeliaRender|SwiftUI|UIKit|AppKit)\b",
    re.IGNORECASE,
)


def load_json(name: str) -> Any:
    return json.loads((ROOT / name).read_text(encoding="utf-8"))


def exact_identifier_errors(actual: list[str], expected: set[str], label: str) -> list[str]:
    errors: list[str] = []
    if len(actual) != len(set(actual)):
        errors.append(f"{label} identifiers are duplicated")
    if set(actual) != expected:
        errors.append(f"{label} identifiers differ: expected {sorted(expected)}, found {sorted(actual)}")
    return errors


def source_errors(root: Path) -> list[str]:
    errors: list[str] = []
    names: set[str] = set()
    for target in sorted(ph00_check.EXPECTED_GRAPH):
        directory = root / "Sources" / target
        swift_paths = list(directory.rglob("*.swift"))
        files = {str(path.relative_to(directory)) for path in swift_paths}
        expected = ACTIVE_FILES[target] if target in ACTIVE_TARGETS else {"PH00Marker.swift"}
        if files != expected:
            errors.append(f"{target} source files differ: expected {sorted(expected)}, found {sorted(files)}")
        for path in sorted(swift_paths):
            text = path.read_text(encoding="utf-8")
            relative = path.relative_to(root)
            if not text.startswith("// SPDX-License-Identifier: MIT\n"):
                errors.append(f"{relative}: missing MIT SPDX identifier")
            if "#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))" not in text:
                errors.append(f"{relative}: missing Apple OS guard")
            if "#if !arch(arm64)" not in text:
                errors.append(f"{relative}: missing ARM64 guard")
            imports = set(IMPORT_PATTERN.findall(text))
            if target in ACTIVE_TARGETS:
                unexpected = imports - ALLOWED_IMPORTS[target]
                if unexpected:
                    errors.append(f"{relative}: imports outside PH-01 allowlist: {sorted(unexpected)}")
                names.update(PUBLIC_NAME_PATTERN.findall(text))
                for label, pattern in DANGEROUS_SOURCE_PATTERNS.items():
                    if pattern.search(text):
                        errors.append(f"{relative}: prohibited {label}")
                if PROHIBITED_SOURCE_TERM.search(text):
                    errors.append(f"{relative}: contains a domain or renderer identity outside PH-01")
            elif ph00_check.PUBLIC_DECLARATION_PATTERN.search(text):
                errors.append(f"{relative}: deferred scaffold publishes an API")
    if names != REQUIRED_PUBLIC_NAMES:
        errors.append(
            f"PH-01 public type set differs: expected {sorted(REQUIRED_PUBLIC_NAMES)}, found {sorted(names)}"
        )
    if list((root / "Sources").rglob("*.metal")):
        errors.append("PH-01 must not contain Metal shader source")
    return errors


def registry_errors(root: Path) -> list[str]:
    errors: list[str] = []
    requirements = load_json("Governance/PH01_REQUIREMENTS.json")
    requirement_rows = requirements.get("requirements", [])
    requirement_ids = [str(row.get("id", "")) for row in requirement_rows]
    errors.extend(exact_identifier_errors(requirement_ids, EXPECTED_REQUIREMENTS, "PH-01 requirement"))
    entry = requirements.get("entryGate", {})
    for key, value in EXPECTED_ENTRY_GATE.items():
        if entry.get(key) != value:
            errors.append(f"PH-01 entry gate {key} differs")
    if entry.get("status") != "verified":
        errors.append("PH-01 entry gate is not verified")

    trace = load_json("Governance/PH01_TRACEABILITY.json")
    test_rows = trace.get("tests", [])
    test_ids = [str(row.get("id", "")) for row in test_rows]
    errors.extend(exact_identifier_errors(test_ids, EXPECTED_TESTS, "PH-01 test"))
    traced_requirements = {str(row.get("requirement", "")) for row in test_rows}
    if traced_requirements != EXPECTED_REQUIREMENTS:
        errors.append("PH-01 traceability does not cover every requirement")

    registry = load_json("Governance/PH01_REFUSAL_REGISTRY.json")
    entries = registry.get("entries", [])
    actual_refusals = {
        str(row.get("code")): (
            str(row.get("type")), str(row.get("case")), str(row.get("severity"))
        )
        for row in entries
    }
    if len(actual_refusals) != len(entries):
        errors.append("PH-01 refusal codes are duplicated")
    if actual_refusals != EXPECTED_REFUSALS:
        errors.append("PH-01 refusal registry differs from its allocated contract")
    refusal_source = (root / "Sources/VoxeliaCore/VoxeliaRefusalRegistry.swift").read_text(
        encoding="utf-8"
    )
    source_codes = set(re.findall(r'"(VOX-(?:SPA|COR)-\d{3})"', refusal_source))
    if source_codes != set(EXPECTED_REFUSALS):
        errors.append("source refusal codes differ from the governance registry")
    if registry.get("legacyCodeReused") is not False or registry.get("reflectionUsed") is not False:
        errors.append("refusal registry must prove fresh codes and no reflection")

    reuse = load_json("Governance/REUSE_LEDGER.json")
    if reuse.get("sourceCopied") is not False:
        errors.append("reuse ledger claims source copying")
    rows = {str(row.get("id")): row for row in reuse.get("entries", [])}
    for identifier, expected in EXPECTED_REUSE.items():
        row = rows.get(identifier)
        if row is None:
            errors.append(f"missing reuse adjudication {identifier}")
            continue
        if row.get("sourceCopied") is not False:
            errors.append(f"{identifier} does not record sourceCopied false")
        for key, value in expected.items():
            if row.get(key) != value:
                errors.append(f"{identifier} {key} differs")

    governance = load_json("Governance/PH01_GOVERNANCE.json")
    if governance.get("phase") != "PH-01" or governance.get("acceptanceClaim") is not False:
        errors.append("PH-01 governance phase or acceptance claim differs")
    if governance.get("baseRelease", {}).get("commit") != "b7f9488f965be3665910372505461bad9d0dcf81":
        errors.append("PH-01 base release commit differs")

    allowlist = load_json("Governance/DEPENDENCY_ALLOWLIST.json")
    if allowlist.get("externalPackages") != []:
        errors.append("PH-01 dependency allowlist contains external packages")
    errors.extend(ph00_check.graph_policy_errors(allowlist.get("productionTargets", {})))

    ownership = load_json("Governance/API_OWNERSHIP.json")
    if ownership.get("publicDeclarationsImplemented") is not True:
        errors.append("API ownership does not record implemented PH-01 declarations")
    implemented_names = {
        name
        for row in ownership.get("candidateContracts", [])
        if row.get("implementationPhase") == "PH-01" and row.get("implemented") is True
        for name in row.get("publicTypes", [])
    }
    if not implemented_names.issubset(REQUIRED_PUBLIC_NAMES):
        errors.append("API ownership names are not a subset of PH-01 public types")
    return errors


def conformance_errors(root: Path) -> list[str]:
    errors = ph00_check.lint_errors(root)
    errors.extend(ph00_check.manifest_errors(root))
    errors.extend(source_errors(root))
    errors.extend(registry_errors(root))
    agent_paths = sorted(str(path.relative_to(root)) for path in root.rglob("AGENTS.md"))
    errors.extend(ph00_check.agent_instruction_errors(agent_paths))
    sensitive_inputs: dict[str, str] = {}
    for directory_name in ("Sources", "Tests"):
        for path in (root / directory_name).rglob("*"):
            if path.is_file():
                try:
                    sensitive_inputs[str(path.relative_to(root))] = path.read_text(encoding="utf-8")
                except UnicodeDecodeError:
                    sensitive_inputs[str(path.relative_to(root))] = ""
    errors.extend(ph00_check.sensitive_fixture_errors(sensitive_inputs))
    return errors


def main() -> int:
    mode = sys.argv[1] if len(sys.argv) > 1 else "conformance"
    if mode == "lint":
        errors = ph00_check.lint_errors(ROOT)
    elif mode == "conformance":
        errors = conformance_errors(ROOT)
    else:
        print(f"unknown mode: {mode}", file=sys.stderr)
        return 2
    result = {
        "schemaVersion": "1.0.0",
        "recordType": "ph01_static_check",
        "repository": "Raster-Lab/VoxeliaCore",
        "check": mode,
        "result": "passed" if not errors else "failed",
        "errorCount": len(errors),
    }
    print(json.dumps(result, sort_keys=True))
    for error in errors:
        print(error, file=sys.stderr)
    return 0 if not errors else 1


if __name__ == "__main__":
    raise SystemExit(main())
