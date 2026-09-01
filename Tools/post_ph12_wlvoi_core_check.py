#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Fail-closed checks for the WLVOI-00/01/02 Core successor."""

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
BASE_COMMIT = "a9e8248ddf88110da70a59d08558c221bcd4a9ce"
BASE_TREE = "72f5b519f7928c3806d62a20f7a75e89171ddadd"
D87_COMMIT = "2592f0b1a49ff7706918451cebadfc07c219679a"
D87_TREE = "4e98d045ba88ff78678a1a2bba1436a0bb728470"
CONTROL_ID = "WLVOI-2026-09-01-ownership-001"
RECORD_ID = "POST-PH12-WLVOI-CORE-001"
ARCHITECTURE_SHA256 = "643ae389ea0541b12cf5a6eadea58b233fe7d8e6bf47ccfd051a511cc1df7511"

GOVERNANCE_FILES = {
    "Governance/POST_PH12_WLVOI_CORE_API_OWNERSHIP.json": (
        "0579392c0e813b78ac45220b4901603c080d1f18d81f08e1d15c567731853f10"
    ),
    "Governance/POST_PH12_WLVOI_CORE_GOVERNANCE.json": (
        "c668e3efb79cfbd08183381624aaca560bda358caf4372e47237cb6caaf8d5cb"
    ),
    "Governance/POST_PH12_WLVOI_CORE_REFUSAL_REGISTRY.json": (
        "9a4baf27893873a5e0712d9baa8eabb2d158b30c396a1d212a25c1508c8c0e79"
    ),
    "Governance/POST_PH12_WLVOI_CORE_REQUIREMENTS.json": (
        "574fbe63fe67d86f288d536e5e09e4fefa41515658fe8a6e1fc94fc35cb86cb9"
    ),
    "Governance/POST_PH12_WLVOI_CORE_TRACEABILITY.json": (
        "59cb6ef197a223b4d98ef283f11182463147b2fc71db7a4dc7f7f2afc17070bb"
    ),
}

SOURCE_FILES = {
    "Sources/VoxeliaCore/ScalarValueDomain.swift",
    "Sources/VoxeliaImaging/ScalarValueTransform.swift",
    "Sources/VoxeliaRendering/ScalarDisplayMapping.swift",
    "Sources/VoxeliaRendering/ScalarPresentationAuthority.swift",
    "Sources/VoxeliaRendering/ScalarPresentationMapping.swift",
}
TEST_FILES = {
    "Tests/VoxeliaCoreFoundationTests/WLVOI01ScalarDisplayMappingTests.swift",
    "Tests/VoxeliaCoreFoundationTests/WLVOI01ScalarPresentationMappingTests.swift",
    "Tests/VoxeliaCoreFoundationTests/WLVOI01ScalarValueTransformTests.swift",
    "Tests/VoxeliaCoreFoundationTests/WLVOI02ScalarPresentationAuthorityTests.swift",
}
HISTORICAL_D87_FILES = {
    "Governance/POST_PH12_D87_RELEASE_LIFETIME_CORRECTNESS_REQUIREMENTS.json",
    "Governance/POST_PH12_D87_RELEASE_LIFETIME_CORRECTNESS_TRACEABILITY.json",
    "Tests/VoxeliaCoreFoundationTests/D87MetalResidentReleaseLifetimeTests.swift",
    "Tools/post_ph12_d87_release_lifetime_correctness_check.py",
    "Tools/Tests/test_post_ph12_d87_release_lifetime_correctness_check.py",
}
EXPECTED_INVENTORY = {
    ("M", "AGENTS.md"),
    ("M", "Scripts/conformance.sh"),
    ("M", "Scripts/lint.sh"),
    *(("A", path) for path in GOVERNANCE_FILES),
    *(("A", path) for path in SOURCE_FILES),
    *(("A", path) for path in TEST_FILES),
    ("A", "Tools/post_ph12_wlvoi_core_check.py"),
    ("A", "Tools/Tests/test_post_ph12_wlvoi_core_check.py"),
}
REQUIREMENTS = {f"REQ-CORE-WLVOI-{number:03d}" for number in range(1, 7)}
TESTS = {f"WLVOI-CORE-T{number:03d}" for number in range(1, 9)}
REFUSALS = [
    ("VOX-SVT-001", "ScalarValueTransformContractError", "nonFiniteAffineTransform"),
    ("VOX-SVT-002", "ScalarValueTransformContractError", "zeroAffineScale"),
    ("VOX-SVT-003", "ScalarValueTransformContractError", "emptyLookupTable"),
    (
        "VOX-SVT-004",
        "ScalarValueTransformContractError",
        "lookupTableEntryLimitExceeded",
    ),
    ("VOX-SVT-005", "ScalarValueTransformContractError", "invalidLookupInputStep"),
    ("VOX-SVT-006", "ScalarValueTransformContractError", "nonFiniteLookupValue"),
    ("VOX-SVT-007", "ScalarValueTransformContractError", "nonFiniteTransformInput"),
    ("VOX-SVT-008", "ScalarValueTransformContractError", "nonFiniteTransformedValue"),
    (
        "VOX-SVT-009",
        "ScalarValueTransformContractError",
        "invertedStoredValueExclusion",
    ),
    ("VOX-SPM-001", "ScalarPresentationContractError", "nonFiniteWindow"),
    ("VOX-SPM-002", "ScalarPresentationContractError", "invalidWindowWidth"),
    ("VOX-SPM-003", "ScalarPresentationContractError", "invalidOutputRange"),
    ("VOX-SPM-004", "ScalarPresentationContractError", "nonFiniteMappingInput"),
    (
        "VOX-SPM-005",
        "ScalarPresentationContractError",
        "tooFewScalarTransferControlPoints",
    ),
    (
        "VOX-SPM-006",
        "ScalarPresentationContractError",
        "nonFiniteScalarTransferControlPoint",
    ),
    (
        "VOX-SPM-007",
        "ScalarPresentationContractError",
        "scalarTransferOutputOutOfRange",
    ),
    (
        "VOX-SPM-008",
        "ScalarPresentationContractError",
        "scalarTransferScalarsNotStrictlyIncreasing",
    ),
    ("VOX-SPM-009", "ScalarPresentationContractError", "lookupOutputOutOfRange"),
    (
        "VOX-SPM-010",
        "ScalarPresentationContractError",
        "windowRelativeMaterialRequiresWindow",
    ),
    (
        "VOX-SPM-011",
        "ScalarPresentationContractError",
        "windowRelativeMaterialFunctionMismatch",
    ),
    (
        "VOX-SPM-012",
        "ScalarPresentationContractError",
        "nonFiniteResolvedMaterialControlPoint",
    ),
    (
        "VOX-SPM-013",
        "ScalarPresentationContractError",
        "invalidPresentationGeneration",
    ),
    (
        "VOX-SPM-014",
        "ScalarPresentationContractError",
        "presentationGenerationOverflow",
    ),
    ("VOX-SPM-015", "ScalarPresentationContractError", "presentationTargetMismatch"),
    (
        "VOX-SPM-016",
        "ScalarPresentationContractError",
        "presentationTransactionMismatch",
    ),
    (
        "VOX-SPM-017",
        "ScalarPresentationContractError",
        "presentationTransactionAlreadyActive",
    ),
]
PUBLIC_TYPES = {
    "ScalarValueDomainIdentity",
    "ScalarUnitIdentity",
    "ScalarProvenanceIdentity",
    "ScalarValueDomainDescriptor",
    "ScalarValueTransformContractError",
    "ScalarValueTransformRefusalRegistry",
    "ScalarAffineValueTransform",
    "ScalarLookupInterpolation",
    "ScalarLookupTable",
    "ScalarValueTransform",
    "ScalarStoredValueExclusion",
    "ScalarValuePipeline",
    "ScalarPresentationContractError",
    "ScalarPresentationRefusalRegistry",
    "ScalarOutputRange",
    "WindowFunction",
    "PresentationPolarity",
    "WindowMapping",
    "ScalarLookupDisplayMapping",
    "ScalarTransferControlPoint",
    "ScalarTransferFunction",
    "ScalarDisplayMapping",
    "PresentationMappingOriginClassification",
    "PresentationMappingFidelity",
    "PresentationMappingOrigin",
    "RenderMaterialScalarBinding",
    "RenderMaterialMapping",
    "ScalarPresentationMapping",
    "ScalarPresentationTargetIdentity",
    "ScalarPresentationTransactionIdentity",
    "ScalarPresentationGeneration",
    "ScalarPresentationSnapshot",
    "ScalarPresentationTransaction",
    "ScalarPresentationSuppressionReason",
    "ScalarPresentationBeginDecision",
    "ScalarPresentationMutationDecision",
    "ScalarPresentationAuthoritySnapshot",
    "ScalarPresentationAuthority",
}


def command(root: Path, *arguments: str) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run(arguments, cwd=root, capture_output=True, check=False)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def load_json(relative: str, root: Path = ROOT) -> Any:
    return json.loads((root / relative).read_text(encoding="utf-8"))


def revision_bytes(root: Path, revision: str, relative: str) -> bytes | None:
    result = command(root, "git", "show", f"{revision}:{relative}")
    return None if result.returncode else result.stdout


def governance_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    for relative, expected_hash in GOVERNANCE_FILES.items():
        path = root / relative
        if not path.is_file():
            errors.append(f"WLVOI governance record is missing: {relative}")
            continue
        if sha256(path.read_bytes()) != expected_hash:
            errors.append(f"WLVOI governance record differs: {relative}")
            continue
        try:
            payload = load_json(relative, root)
        except json.JSONDecodeError:
            errors.append(f"WLVOI governance record is invalid JSON: {relative}")
            continue
        if payload.get("programmeControlId") != CONTROL_ID:
            errors.append(f"WLVOI control identifier differs: {relative}")
        if payload.get("recordId") != RECORD_ID:
            errors.append(f"WLVOI record identifier differs: {relative}")
        for key in ("acceptanceClaim", "releaseClaim"):
            if payload.get(key) is not False:
                errors.append(f"WLVOI {relative} {key} differs")

    governance = load_json(
        "Governance/POST_PH12_WLVOI_CORE_GOVERNANCE.json", root
    )
    if governance.get("entryBase") != {"commit": BASE_COMMIT, "tree": BASE_TREE}:
        errors.append("WLVOI entry base differs")
    architecture = governance.get("architecture", {})
    if architecture.get("adoptedSha256") != ARCHITECTURE_SHA256:
        errors.append("WLVOI adopted architecture digest differs")
    historical = governance.get("historicalClosure", {})
    if historical.get("historicalD87Commit") != D87_COMMIT:
        errors.append("WLVOI historical D87 commit differs")
    if historical.get("historicalD87Tree") != D87_TREE:
        errors.append("WLVOI historical D87 tree differs")

    requirements = load_json(
        "Governance/POST_PH12_WLVOI_CORE_REQUIREMENTS.json", root
    ).get("requirements", [])
    traceability = load_json(
        "Governance/POST_PH12_WLVOI_CORE_TRACEABILITY.json", root
    ).get("tests", [])
    requirement_ids = [str(row.get("id", "")) for row in requirements]
    test_ids = [str(row.get("id", "")) for row in traceability]
    if set(requirement_ids) != REQUIREMENTS or len(requirement_ids) != len(REQUIREMENTS):
        errors.append("WLVOI requirement identifiers differ or duplicate")
    if set(test_ids) != TESTS or len(test_ids) != len(TESTS):
        errors.append("WLVOI traceability identifiers differ or duplicate")
    traced: dict[str, set[str]] = {identifier: set() for identifier in REQUIREMENTS}
    for row in traceability:
        test_id = str(row.get("id", ""))
        for requirement in row.get("requirements", []):
            if requirement not in traced:
                errors.append(f"{test_id}: unknown WLVOI requirement {requirement}")
            else:
                traced[requirement].add(test_id)
    for row in requirements:
        identifier = str(row.get("id", ""))
        if identifier in traced and set(row.get("verification", [])) != traced[identifier]:
            errors.append(f"{identifier}: declared and traced verification differ")
    if any(not value for value in traced.values()):
        errors.append("WLVOI requirements are not fully covered")

    refusal_rows = load_json(
        "Governance/POST_PH12_WLVOI_CORE_REFUSAL_REGISTRY.json", root
    ).get("entries", [])
    observed_refusals = [
        (row.get("code"), row.get("type"), row.get("case")) for row in refusal_rows
    ]
    if observed_refusals != REFUSALS:
        errors.append("WLVOI refusal registry differs")

    ownership = load_json(
        "Governance/POST_PH12_WLVOI_CORE_API_OWNERSHIP.json", root
    )
    owned = {
        public_type
        for row in ownership.get("owners", [])
        for public_type in row.get("publicTypes", [])
    }
    if owned != PUBLIC_TYPES:
        errors.append("WLVOI public API ownership differs")

    agents = root / "AGENTS.md"
    if not agents.is_file():
        return errors + ["WLVOI AGENTS authority is missing"]
    agent_text = agents.read_text(encoding="utf-8")
    required_tokens = (
        "## WLVOI-00/01/02 generic scalar presentation successor",
        CONTROL_ID,
        ARCHITECTURE_SHA256,
        BASE_COMMIT,
        BASE_TREE,
        "post-display-mapping",
        "restores the begin snapshot as a successor generation",
        "source mutation, re-import, re-decode",
        "disposable `--no-local` checkout at exact commit",
        D87_COMMIT,
        "no renderer-default, performance, clinical, patient-use",
    )
    for token in required_tokens:
        if token not in agent_text:
            errors.append(f"WLVOI AGENTS authority token is missing: {token}")
    if agent_text.count("## WLVOI-00/01/02 generic scalar presentation successor") != 1:
        errors.append("WLVOI AGENTS authority count differs")
    return errors


def base_and_history_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    for label, revision, expected_tree in (
        ("WLVOI entry base", BASE_COMMIT, BASE_TREE),
        ("historical D87", D87_COMMIT, D87_TREE),
    ):
        observed = command(root, "git", "rev-parse", f"{revision}^{{tree}}")
        if observed.returncode or observed.stdout.decode().strip() != expected_tree:
            errors.append(f"{label} commit/tree differs")
        if command(root, "git", "merge-base", "--is-ancestor", revision, "HEAD").returncode:
            errors.append(f"HEAD does not retain {label}")
    base_package = revision_bytes(root, BASE_COMMIT, "Package.swift")
    package = root / "Package.swift"
    if base_package is None or not package.is_file() or package.read_bytes() != base_package:
        errors.append("WLVOI package graph differs from entry base")
    protected = command(
        root,
        "git",
        "diff",
        "--name-only",
        BASE_COMMIT,
        "--",
        "Package.swift",
        "Shaders",
        "Sources/VoxeliaMetal/Resources",
    )
    if protected.returncode or protected.stdout.decode().splitlines():
        errors.append("WLVOI package, shader or Metal resource scope differs")
    for relative in HISTORICAL_D87_FILES:
        historical = revision_bytes(root, D87_COMMIT, relative)
        current = root / relative
        if historical is None or not current.is_file() or current.read_bytes() != historical:
            errors.append(f"WLVOI historical D87 record differs: {relative}")
    return errors


def source_contract_errors(sources: dict[str, str]) -> list[str]:
    errors: list[str] = []
    if set(sources) != SOURCE_FILES:
        errors.append("WLVOI production source set differs")
        return errors
    forbidden = re.compile(
        r"\b(?:DICOM|Medical|anatomy|anatomical|Bone|Lung|patient|workflow|gesture|menu|VTK|RasterOneImage|OneRender)\b",
        re.IGNORECASE,
    )
    for relative, source in sources.items():
        if not source.startswith("// SPDX-License-Identifier: MIT\n"):
            errors.append(f"WLVOI source lacks MIT SPDX: {relative}")
        for token in (
            "#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))",
            "#if !arch(arm64)",
        ):
            if token not in source:
                errors.append(f"WLVOI source guard is missing in {relative}: {token}")
        match = forbidden.search(source)
        if match:
            errors.append(f"WLVOI domain-specific source token is present: {match.group(0)}")

    domain = sources.get("Sources/VoxeliaCore/ScalarValueDomain.swift", "")
    for token in (
        "public struct ScalarValueDomainIdentity",
        "public struct ScalarUnitIdentity",
        "public struct ScalarProvenanceIdentity",
        "public struct ScalarValueDomainDescriptor",
    ):
        if token not in domain:
            errors.append(f"WLVOI scalar domain token is missing: {token}")

    transform = sources.get("Sources/VoxeliaImaging/ScalarValueTransform.swift", "")
    for token in (
        "case identity",
        "case affine(ScalarAffineValueTransform)",
        "case lookupTable(ScalarLookupTable)",
        "public static let maximumEntryCount = 1_048_576",
        "public struct ScalarStoredValueExclusion",
        "guard !storedValueExclusion.excludes(storedValue) else { return nil }",
        "return try transform.apply(toStoredValue: storedValue)",
    ):
        if token not in transform:
            errors.append(f"WLVOI scalar transform token is missing: {token}")
    exclusion_index = transform.find("guard !storedValueExclusion.excludes(storedValue)")
    transform_index = transform.find(
        "return try transform.apply(toStoredValue: storedValue)", exclusion_index
    )
    if exclusion_index < 0 or transform_index < exclusion_index:
        errors.append("WLVOI stored-value exclusion no longer precedes transformation")

    display = sources.get("Sources/VoxeliaRendering/ScalarDisplayMapping.swift", "")
    for token in (
        "case linear = 0",
        "case linearExact = 1",
        "case sigmoid = 2",
        "guard width >= 1",
        "guard width > 0",
        "centre - 0.5 - (width - 1) / 2",
        "normalized = (input - (centre - 0.5)) / (width - 1) + 0.5",
        "normalized = (input - centre) / width + 0.5",
        "let exponent = 4 * (input - centre) / width",
        "Foundation.exp(-exponent)",
        "case window(WindowMapping)",
        "case lookupTable(ScalarLookupDisplayMapping)",
        "case transferFunction(ScalarTransferFunction)",
        "Post-display-mapping polarity",
        "bridges must not pre-invert data",
        "bridges must normalise encoded LUT entries",
    ):
        if token not in display:
            errors.append(f"WLVOI display mapping token is missing: {token}")

    composite = sources.get(
        "Sources/VoxeliaRendering/ScalarPresentationMapping.swift", ""
    )
    for token in (
        "public let displayMapping: ScalarDisplayMapping",
        "public let materialMapping: RenderMaterialMapping?",
        "case calibratedValue",
        "case windowRelative(reference: WindowMapping)",
        "let scale = active.width / reference.width",
        "active.centre + (point.scalar - reference.centre) * scale",
        "public let origin: PresentationMappingOrigin",
        "public let fidelity: PresentationMappingFidelity",
    ):
        if token not in composite:
            errors.append(f"WLVOI composite mapping token is missing: {token}")

    authority = sources.get(
        "Sources/VoxeliaRendering/ScalarPresentationAuthority.swift", ""
    )
    for token in (
        "public actor ScalarPresentationAuthority",
        "public nonisolated let targetIdentity",
        "public func begin(",
        "public func update(",
        "public func commit(",
        "public func cancel(",
        "public func reset(",
        "public func close()",
        "case stale(",
        "case committed",
        "case cancelled",
        "case superseded",
        "case closed",
        "generation: current.generation.advanced()",
        "mapping: transaction.beginMapping",
    ):
        if token not in authority:
            errors.append(f"WLVOI presentation authority token is missing: {token}")
    return errors


def source_errors(root: Path = ROOT) -> list[str]:
    sources: dict[str, str] = {}
    for relative in SOURCE_FILES:
        path = root / relative
        if path.is_file():
            sources[relative] = path.read_text(encoding="utf-8")
    errors = source_contract_errors(sources)
    declared = {
        match.group(1)
        for source in sources.values()
        for match in re.finditer(
            r"(?m)^public\s+(?:actor|enum|struct)\s+([A-Za-z_][A-Za-z0-9_]*)",
            source,
        )
    }
    if declared != PUBLIC_TYPES:
        errors.append("WLVOI public type declarations and ownership differ")
    return errors


def witness_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    for relative in TEST_FILES:
        path = root / relative
        if not path.is_file():
            errors.append(f"WLVOI witness is missing: {relative}")
            continue
        text = path.read_text(encoding="utf-8")
        if not text.startswith("// SPDX-License-Identifier: MIT\n"):
            errors.append(f"WLVOI witness lacks MIT SPDX: {relative}")
        if ".disabled(" in text or ".skipped(" in text:
            errors.append(f"WLVOI witness is disabled or skipped: {relative}")
    combined = "\n".join(
        (root / relative).read_text(encoding="utf-8")
        for relative in TEST_FILES
        if (root / relative).is_file()
    )
    required = (
        'Suite("WLVOI-01 scalar value transformation")',
        'Suite("WLVOI-01 scalar display mapping")',
        'Suite("WLVOI-01 composite scalar presentation mapping")',
        'Suite("WLVOI-02 target-scoped presentation authority", .serialized)',
        "width-one threshold",
        "LUT entries must be normalized",
        "output range and polarity are applied exactly once",
        "window-relative material rebinds scalar coordinates",
        "reset(",
        ".suppressed(.committed)",
        ".suppressed(.cancelled)",
        ".suppressed(.closed)",
        "volume.storage.contentDigest == storageIdentity",
    )
    for token in required:
        if token not in combined:
            errors.append(f"WLVOI witness token is missing: {token}")
    return errors


def effective_inventory(root: Path) -> tuple[set[tuple[str, str]], list[str]]:
    statuses: dict[str, str] = {}
    errors: list[str] = []

    def record(status: str, path: str) -> None:
        normalized = status[0]
        if normalized in {"D", "R", "C"}:
            errors.append(f"WLVOI inventory deletes, renames or copies: {path}")
            return
        previous = statuses.get(path)
        if previous is None or previous == normalized:
            statuses[path] = normalized
        elif {previous, normalized} == {"A", "M"}:
            statuses[path] = "A"
        else:
            errors.append(f"WLVOI inventory status conflicts: {path}")

    for arguments in (
        ("git", "diff", "--name-status", BASE_COMMIT, "HEAD"),
        ("git", "diff", "--cached", "--name-status"),
        ("git", "diff", "--name-status"),
    ):
        result = command(root, *arguments)
        if result.returncode:
            errors.append("WLVOI inventory is unavailable")
            continue
        for line in result.stdout.decode().splitlines():
            fields = line.split("\t")
            if len(fields) >= 2:
                record(fields[0], fields[-1])
    untracked = command(root, "git", "ls-files", "--others", "--exclude-standard")
    if untracked.returncode:
        errors.append("WLVOI untracked inventory is unavailable")
    else:
        for path in untracked.stdout.decode().splitlines():
            record("A", path)
    return {(status, path) for path, status in statuses.items()}, errors


def inventory_errors(root: Path = ROOT) -> list[str]:
    observed, errors = effective_inventory(root)
    if observed != EXPECTED_INVENTORY:
        missing = sorted(EXPECTED_INVENTORY - observed)
        unexpected = sorted(observed - EXPECTED_INVENTORY)
        if missing:
            errors.append(f"WLVOI inventory missing: {missing}")
        if unexpected:
            errors.append(f"WLVOI inventory unexpected: {unexpected}")
    return errors


def script_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    expected = {
        "Scripts/lint.sh": (
            'post_ph12_wlvoi_core_check.py" lint',
            "WLVOI-00/01/02 successor lint",
        ),
        "Scripts/conformance.sh": (
            'post_ph12_wlvoi_core_check.py" conformance',
            "test_post_ph12_wlvoi_core_check.py",
            "exact historical D87 replay",
        ),
    }
    for relative, tokens in expected.items():
        path = root / relative
        if not path.is_file():
            errors.append(f"WLVOI script is missing: {relative}")
            continue
        text = path.read_text(encoding="utf-8")
        for token in tokens:
            if token not in text:
                errors.append(f"WLVOI script token is missing in {relative}: {token}")
        if "post_ph12_d87_release_lifetime_correctness_check.py" in text:
            errors.append(f"WLVOI script still applies the live D87 checker: {relative}")
    return errors


def historical_d87_replay_errors(root: Path = ROOT) -> list[str]:
    with tempfile.TemporaryDirectory(prefix="voxelia-wlvoi-d87-replay-") as directory:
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
            return ["WLVOI historical D87 disposable clone failed"]
        checkout = command(replay, "git", "checkout", "--quiet", "--detach", D87_COMMIT)
        if checkout.returncode:
            return ["WLVOI historical D87 exact checkout failed"]
        result = command(replay, "./Scripts/conformance.sh")
        if result.returncode:
            detail = (result.stdout + result.stderr).decode(
                "utf-8", errors="replace"
            )[-3000:]
            return [f"WLVOI exact historical D87 replay failed:\n{detail}"]
    return []


def all_errors(root: Path = ROOT, include_replay: bool = False) -> list[str]:
    errors = ph00_check.lint_errors(root)
    for check in (
        governance_errors,
        base_and_history_errors,
        source_errors,
        witness_errors,
        inventory_errors,
        script_errors,
    ):
        errors.extend(check(root))
    if include_replay:
        errors.extend(historical_d87_replay_errors(root))
    return errors


def main() -> int:
    mode = sys.argv[1] if len(sys.argv) > 1 else "conformance"
    if mode not in {"lint", "conformance"}:
        print("usage: post_ph12_wlvoi_core_check.py [lint|conformance]")
        return 2
    errors = all_errors(include_replay=mode == "conformance")
    if errors:
        for error in errors:
            print(f"error: {error}")
        return 1
    print(f"WLVOI-00/01/02 Core successor {mode} passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
