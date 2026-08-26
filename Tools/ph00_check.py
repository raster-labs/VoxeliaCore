#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Static PH-00 lint and architecture checks for VoxeliaCore."""

from __future__ import annotations

import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parents[1]

EXPECTED_GRAPH = {
    "VoxeliaSpatial": [],
    "VoxeliaCore": ["VoxeliaSpatial"],
    "VoxeliaStorage": ["VoxeliaCore"],
    "VoxeliaExecution": ["VoxeliaStorage"],
    "VoxeliaImaging": ["VoxeliaExecution"],
    "VoxeliaCompression": ["VoxeliaCore"],
    "VoxeliaGeometry": ["VoxeliaCore", "VoxeliaSpatial"],
    "VoxeliaRendering": ["VoxeliaImaging", "VoxeliaGeometry"],
    "VoxeliaInteraction": ["VoxeliaRendering"],
    "VoxeliaCPU": ["VoxeliaImaging", "VoxeliaGeometry", "VoxeliaExecution"],
    "VoxeliaMetal": ["VoxeliaExecution", "VoxeliaRendering"],
    "VoxeliaPhotorealistic": ["VoxeliaCore", "VoxeliaRendering"],
}

EXPECTED_PRODUCTS = {name: [name] for name in EXPECTED_GRAPH}
EXPECTED_TEST_TARGET = "VoxeliaCoreFoundationTests"
EXPECTED_TEST_DEPENDENCIES = list(EXPECTED_GRAPH)
EXPECTED_PLATFORMS = {
    "macos": "15.0",
    "ios": "18.0",
    "tvos": "18.0",
    "visionos": "2.0",
}
BLUEPRINT_SHA256 = "1d0629b57dadc372406b6b7b38d1abc03057006ee18df71099e2f198f7559c1c"
ACCEPTANCE_SHA256 = "22399329a81e7a6361db3b36c86ca05b862828cffdeb7fc57430a18f0f54c9ba"
LICENSE_SHA256 = "744cf02040db2b51c4615804aceb0c8b812f8fc753369615a5d5c240f07bbdcf"

REQUIRED_AUTHORITY_IDS = {
    "RENDER-AUTH-POLICY",
    "RENDER-AUTH-VIEWPORT-SESSION",
    "RENDER-AUTH-GENERATION",
    "RENDER-AUTH-RESOURCES",
    "RENDER-AUTH-PRESENTATION",
    "RENDER-AUTH-SHADERS",
    "RENDER-AUTH-TELEMETRY",
}

PROHIBITED_IMPORTS = {
    "AppKit",
    "DICOMAdapter",
    "DICOMKit",
    "OneRender",
    "OneRenderV2",
    "OneVoxeliaRender",
    "SwiftUI",
    "UIKit",
    "VoxeliaMedical",
    "VoxeliaValidation",
    "VTK",
}

PROHIBITED_CONCEPT_PATTERN = re.compile(
    r"\b(?:anatom(?:y|ical)|clinical|DICOM|modality|PACS|patient|workflow)\b",
    re.IGNORECASE,
)
PUBLIC_DECLARATION_PATTERN = re.compile(
    r"(?m)^\s*(?:@inlinable\s+|@_spi\([^)]*\)\s+)*(?:open|package|public)\b"
)
IMPORT_PATTERN = re.compile(r"(?m)^\s*(?:@testable\s+)?import\s+([A-Za-z_][A-Za-z0-9_]*)")
SENSITIVE_CONTENT_PATTERNS = (
    re.compile(r"\bPatientName\b", re.IGNORECASE),
    re.compile(r"\bPatientID\b", re.IGNORECASE),
    re.compile(r"\(0010\s*,\s*00(?:10|20)\)", re.IGNORECASE),
    re.compile(r"\b[A-Z][a-z]+\^[A-Z][a-z]+\b"),
)
SENSITIVE_SUFFIXES = {
    ".dcm",
    ".dicom",
    ".ima",
    ".mha",
    ".mhd",
    ".nii",
    ".nrrd",
    ".raw",
}


def load_json(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def duplicate_values(values: list[str]) -> list[str]:
    return sorted({value for value in values if values.count(value) > 1})


def graph_policy_errors(graph: dict[str, list[str]]) -> list[str]:
    errors: list[str] = []
    if set(graph) != set(EXPECTED_GRAPH):
        errors.append(
            f"PH00-T001 production targets differ: expected {sorted(EXPECTED_GRAPH)}, "
            f"found {sorted(graph)}"
        )
    for target in sorted(set(graph) | set(EXPECTED_GRAPH)):
        actual = sorted(graph.get(target, []))
        expected = sorted(EXPECTED_GRAPH.get(target, []))
        if actual != expected:
            errors.append(
                f"PH00-T001 target {target} dependencies differ: "
                f"expected {expected}, found {actual}"
            )
        if "VoxeliaValidation" in actual:
            errors.append(f"PH00-T017 target {target} depends on VoxeliaValidation")
    return errors


def platform_policy_errors(platforms: dict[str, str], arm64_required: bool) -> list[str]:
    errors: list[str] = []
    if platforms != EXPECTED_PLATFORMS:
        errors.append(
            f"PH00-T019 platforms differ: expected {EXPECTED_PLATFORMS}, found {platforms}"
        )
    if not arm64_required:
        errors.append("PH00-T019 ARM64 compile refusal is absent")
    return errors


def source_policy_errors(text: str, relative_path: str, production: bool = True) -> list[str]:
    errors: list[str] = []
    if not text.startswith("// SPDX-License-Identifier: MIT\n"):
        errors.append(f"{relative_path}: missing first-line MIT SPDX identifier")
    imports = set(IMPORT_PATTERN.findall(text))
    prohibited = sorted(imports & PROHIBITED_IMPORTS)
    if prohibited:
        errors.append(f"PH00-T002 {relative_path}: prohibited imports {prohibited}")
    if production and imports:
        errors.append(f"{relative_path}: PH-00 production marker imports modules {sorted(imports)}")
    if production and PUBLIC_DECLARATION_PATTERN.search(text):
        errors.append(f"PH00-T002 {relative_path}: public or package declaration found")
    if production and PROHIBITED_CONCEPT_PATTERN.search(text):
        errors.append(f"PH00-T002 {relative_path}: prohibited domain concept found")
    return errors


def sensitive_fixture_errors(paths_and_text: dict[str, str]) -> list[str]:
    errors: list[str] = []
    for relative_path, text in paths_and_text.items():
        lower_name = relative_path.lower()
        path = Path(lower_name)
        if path.suffix in SENSITIVE_SUFFIXES or lower_name.endswith(".nii.gz"):
            errors.append(f"PH00-T015 prohibited imaging-data path: {relative_path}")
        for pattern in SENSITIVE_CONTENT_PATTERNS:
            if pattern.search(text):
                errors.append(f"PH00-T015 patient identifier pattern in {relative_path}")
                break
    return errors


def agent_instruction_errors(relative_paths: list[str]) -> list[str]:
    if relative_paths != ["AGENTS.md"]:
        return [
            "PH00-T005 agent instructions must contain only canonical root AGENTS.md; "
            f"found {relative_paths}"
        ]
    return []


def ownership_card_errors(cards: list[dict[str, Any]]) -> list[str]:
    errors: list[str] = []
    ids = [str(card.get("authorityId", "")) for card in cards]
    duplicates = duplicate_values(ids)
    if duplicates:
        errors.append(f"PH00-T020 duplicate renderer authority identifiers: {duplicates}")
    if set(ids) != REQUIRED_AUTHORITY_IDS:
        errors.append(
            "PH00-T020 renderer authority set differs: "
            f"expected {sorted(REQUIRED_AUTHORITY_IDS)}, found {sorted(ids)}"
        )
    for card in cards:
        if not card.get("contractOwner"):
            errors.append(f"PH00-T020 authority {card.get('authorityId')} has no contract owner")
    shader_cards = [card for card in cards if card.get("authorityId") == "RENDER-AUTH-SHADERS"]
    if len(shader_cards) == 1:
        shader = shader_cards[0]
        if shader.get("runtimeSourceCompilationPermittedInAcceptedRelease") is not False:
            errors.append("PH00-T024 runtime shader source compilation is not refused")
        if shader.get("authoritativeArtifactIdentityCount") != 1:
            errors.append("PH00-T024 shader artifact authority is not singular")
    return errors


def dependency_name(entry: Any) -> str:
    if isinstance(entry, str):
        return entry
    if not isinstance(entry, dict):
        return repr(entry)
    for key in ("byName", "target", "product"):
        if key not in entry:
            continue
        value = entry[key]
        if isinstance(value, list) and value:
            return str(value[0])
        if isinstance(value, dict):
            return str(value.get("name", value))
        return str(value)
    return repr(entry)


def manifest_errors(root: Path) -> list[str]:
    errors: list[str] = []
    manifest_path = root / "Package.swift"
    manifest = manifest_path.read_text(encoding="utf-8")
    if not manifest.startswith("// swift-tools-version: 6.2\n"):
        errors.append("Package.swift does not declare swift-tools-version 6.2")
    if "swiftLanguageModes: [.v6]" not in manifest:
        errors.append("Package.swift does not declare Swift 6 language mode")
    if manifest.count(".strictMemorySafety()") != 13:
        errors.append("Every twelve production targets and the test target must enable strictMemorySafety")
    if ".package(" in manifest or "url:" in manifest:
        errors.append("PH00-T001 Package.swift declares an external dependency")
    if "dependencies: []" not in manifest:
        errors.append("Package.swift must explicitly declare an empty package dependency list")

    completed = subprocess.run(
        ["swift", "package", "dump-package"],
        cwd=root,
        text=True,
        capture_output=True,
        check=False,
    )
    if completed.returncode != 0:
        errors.append(f"swift package dump-package failed: {completed.stderr.strip()}")
        return errors
    try:
        package = json.loads(completed.stdout)
    except json.JSONDecodeError as error:
        errors.append(f"swift package dump-package returned invalid JSON: {error}")
        return errors

    if package.get("dependencies"):
        errors.append(f"PH00-T001 resolved manifest dependencies are not empty: {package['dependencies']}")

    products = {
        product.get("name"): list(product.get("targets", []))
        for product in package.get("products", [])
    }
    if products != EXPECTED_PRODUCTS:
        errors.append(f"PH00-T001 product map differs: expected {EXPECTED_PRODUCTS}, found {products}")

    graph: dict[str, list[str]] = {}
    test_targets: dict[str, list[str]] = {}
    for target in package.get("targets", []):
        name = str(target.get("name"))
        dependencies = [dependency_name(item) for item in target.get("dependencies", [])]
        if target.get("type") == "test":
            test_targets[name] = dependencies
        else:
            graph[name] = dependencies
    errors.extend(graph_policy_errors(graph))
    expected_test = {EXPECTED_TEST_TARGET: EXPECTED_TEST_DEPENDENCIES}
    if test_targets != expected_test:
        errors.append(
            f"local test target map differs: expected {expected_test}, found {test_targets}"
        )

    platforms = {
        str(item.get("platformName", "")).lower(): str(item.get("version", ""))
        for item in package.get("platforms", [])
    }
    errors.extend(platform_policy_errors(platforms, arm64_required=True))
    return errors


def source_tree_errors(root: Path) -> list[str]:
    errors: list[str] = []
    sources = root / "Sources"
    actual_targets = sorted(path.name for path in sources.iterdir() if path.is_dir())
    if actual_targets != sorted(EXPECTED_GRAPH):
        errors.append(
            f"source target directories differ: expected {sorted(EXPECTED_GRAPH)}, "
            f"found {actual_targets}"
        )
    for target in EXPECTED_GRAPH:
        directory = sources / target
        files = sorted(path.name for path in directory.iterdir() if path.is_file()) if directory.is_dir() else []
        if files != ["PH00Marker.swift"]:
            errors.append(f"{target} must contain only PH00Marker.swift; found {files}")
            continue
        marker = directory / "PH00Marker.swift"
        text = marker.read_text(encoding="utf-8")
        errors.extend(source_policy_errors(text, str(marker.relative_to(root))))
        if "#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))" not in text:
            errors.append(f"PH00-T019 {target} lacks the Apple OS compile guard")
        if "#if !arch(arm64)" not in text:
            errors.append(f"PH00-T019 {target} lacks the ARM64 compile guard")
    compression = (sources / "VoxeliaCompression/PH00Marker.swift").read_text(encoding="utf-8")
    if 'disposition = "boundary-only"' not in compression:
        errors.append("VoxeliaCompression is not marked boundary-only")
    photorealistic = (sources / "VoxeliaPhotorealistic/PH00Marker.swift").read_text(
        encoding="utf-8"
    )
    if 'disposition = "deferred"' not in photorealistic:
        errors.append("VoxeliaPhotorealistic is not marked deferred")
    if list(sources.rglob("*.metal")):
        errors.append("PH00-T024 PH-00 must not contain Metal shader source")
    return errors


def registry_errors(root: Path) -> list[str]:
    errors: list[str] = []
    required = [
        "PH00_GOVERNANCE.json",
        "DEPENDENCY_ALLOWLIST.json",
        "REQUIREMENTS.json",
        "API_OWNERSHIP.json",
        "REUSE_LEDGER.json",
        "RENDERER_KNOWLEDGE_DISPOSITION.json",
        "RENDERER_OWNERSHIP_CARDS.json",
    ]
    documents: dict[str, Any] = {}
    for name in required:
        path = root / "Governance" / name
        if not path.is_file():
            errors.append(f"missing governance registry: Governance/{name}")
            continue
        try:
            documents[name] = load_json(path)
        except (OSError, json.JSONDecodeError) as error:
            errors.append(f"Governance/{name} is invalid JSON: {error}")

    allowlist = documents.get("DEPENDENCY_ALLOWLIST.json", {})
    if allowlist.get("externalPackages") != []:
        errors.append("PH00-T001 dependency allowlist contains an external package")
    errors.extend(graph_policy_errors(allowlist.get("productionTargets", {})))
    if allowlist.get("products") != EXPECTED_PRODUCTS:
        errors.append("PH00-T001 dependency allowlist product map differs")
    if allowlist.get("umbrellaProductPermitted") is not False:
        errors.append("PH00-T001 umbrella product is not explicitly prohibited")

    requirements = documents.get("REQUIREMENTS.json", {}).get("requirements", [])
    requirement_ids = [str(item.get("id", "")) for item in requirements]
    if not requirement_ids or duplicate_values(requirement_ids):
        errors.append(f"requirement identifiers are absent or duplicated: {requirement_ids}")

    ownership = documents.get("API_OWNERSHIP.json", {})
    api_records = ownership.get("moduleIdentities", []) + ownership.get("candidateContracts", [])
    api_ids = [str(item.get("id", "")) for item in api_records]
    if duplicate_values(api_ids):
        errors.append(f"API identifiers are duplicated: {duplicate_values(api_ids)}")
    if ownership.get("publicDeclarationsImplemented") is not False:
        errors.append("API register improperly claims public declarations are implemented")
    allowed_dispositions = {
        "preserve",
        "port_with_review",
        "compatibility_adapter",
        "approved_rename",
        "retire",
        "defer",
        "reject",
    }
    for record in api_records:
        if record.get("disposition") not in allowed_dispositions:
            errors.append(f"API {record.get('id')} has an invalid disposition")

    reuse = documents.get("REUSE_LEDGER.json", {})
    if reuse.get("sourceCopied") is not False:
        errors.append("reuse ledger improperly claims source was copied")
    reuse_ids = [str(item.get("id", "")) for item in reuse.get("entries", [])]
    if duplicate_values(reuse_ids):
        errors.append(f"reuse identifiers are duplicated: {duplicate_values(reuse_ids)}")

    knowledge = documents.get("RENDERER_KNOWLEDGE_DISPOSITION.json", {})
    if knowledge.get("implementationAuthorised") is not False:
        errors.append("renderer knowledge register improperly authorises implementation")
    disposition_ids = [str(item.get("id", "")) for item in knowledge.get("dispositions", [])]
    if duplicate_values(disposition_ids):
        errors.append(
            f"renderer knowledge disposition identifiers are duplicated: {duplicate_values(disposition_ids)}"
        )

    cards = documents.get("RENDERER_OWNERSHIP_CARDS.json", {}).get("cards", [])
    errors.extend(ownership_card_errors(cards))

    controlled = load_json(root / "Docs/CONTROLLED_INPUT.json")
    blueprint = controlled.get("blueprint", {})
    if blueprint.get("sha256") != BLUEPRINT_SHA256:
        errors.append("controlled-input blueprint digest differs")
    if blueprint.get("acceptanceRecordSha256") != ACCEPTANCE_SHA256:
        errors.append("controlled-input acceptance-record digest differs")
    return errors


def lint_errors(root: Path) -> list[str]:
    errors: list[str] = []
    text_suffixes = {".json", ".md", ".py", ".sh", ".swift"}
    text_names = {"AGENTS.md", "LICENSE", "Makefile", "Package.swift", "PRIVACY.md", "README.md", "SECURITY.md"}
    for path in sorted(root.rglob("*")):
        if not path.is_file() or any(part in {".git", ".build"} for part in path.parts):
            continue
        if path.suffix not in text_suffixes and path.name not in text_names:
            continue
        data = path.read_bytes()
        relative = str(path.relative_to(root))
        if b"\r\n" in data or b"\r" in data:
            errors.append(f"{relative}: line endings must be LF")
        if data and not data.endswith(b"\n"):
            errors.append(f"{relative}: final newline is missing")
        try:
            text = data.decode("utf-8")
        except UnicodeDecodeError:
            errors.append(f"{relative}: text is not UTF-8")
            continue
        for number, line in enumerate(text.splitlines(), start=1):
            if line.rstrip(" \t") != line:
                errors.append(f"{relative}:{number}: trailing whitespace")
        if path.suffix == ".json":
            try:
                json.loads(text)
            except json.JSONDecodeError as error:
                errors.append(f"{relative}: invalid JSON: {error}")
        if (
            path.suffix == ".swift"
            and path.name != "Package.swift"
            and not text.startswith("// SPDX-License-Identifier: MIT\n")
        ):
            errors.append(f"{relative}: Swift source lacks first-line MIT SPDX identifier")
        if path.suffix in {".py", ".sh"} and "# SPDX-License-Identifier: MIT" not in text.splitlines()[:2]:
            errors.append(f"{relative}: script lacks a leading MIT SPDX identifier")
    license_digest = hashlib.sha256((root / "LICENSE").read_bytes()).hexdigest()
    if license_digest != LICENSE_SHA256:
        errors.append(f"LICENSE digest differs: {license_digest}")
    return errors


def conformance_errors(root: Path) -> list[str]:
    errors = lint_errors(root)
    errors.extend(manifest_errors(root))
    errors.extend(source_tree_errors(root))
    errors.extend(registry_errors(root))
    agent_paths = sorted(str(path.relative_to(root)) for path in root.rglob("AGENTS.md"))
    errors.extend(agent_instruction_errors(agent_paths))

    sensitive_inputs: dict[str, str] = {}
    for directory_name in ("Sources", "Tests"):
        for path in (root / directory_name).rglob("*"):
            if path.is_file():
                try:
                    sensitive_inputs[str(path.relative_to(root))] = path.read_text(encoding="utf-8")
                except UnicodeDecodeError:
                    sensitive_inputs[str(path.relative_to(root))] = ""
    errors.extend(sensitive_fixture_errors(sensitive_inputs))

    required_scripts = {"build.sh", "test.sh", "lint.sh", "conformance.sh", "verify.sh"}
    actual_scripts = {path.name for path in (root / "Scripts").glob("*.sh")}
    if not required_scripts.issubset(actual_scripts):
        errors.append(f"required local scripts are missing: {sorted(required_scripts - actual_scripts)}")
    for name in required_scripts:
        path = root / "Scripts" / name
        if path.is_file() and not path.stat().st_mode & 0o111:
            errors.append(f"Scripts/{name} is not executable")
    if (root / ".github/workflows").exists():
        errors.append("GitHub Actions workflows are prohibited during initial PH-00")
    return errors


def main() -> int:
    mode = sys.argv[1] if len(sys.argv) > 1 else "conformance"
    if mode == "lint":
        errors = lint_errors(ROOT)
    elif mode == "conformance":
        errors = conformance_errors(ROOT)
    else:
        print(f"unknown mode: {mode}", file=sys.stderr)
        return 2

    result = {
        "schemaVersion": "1.0.0",
        "recordType": "ph00_static_check",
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
