#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Fail-closed checks for the D87 optimized-Release correctness successor."""

from __future__ import annotations

import hashlib
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
BASE_COMMIT = "75da49e31575a1a047a0ebe5669270be52c7f9e8"
BASE_TREE = "dc70312a45c0d64ba24008521e3b4f64ed69c0e3"
D83_COMMIT = "f55edafcd2fced8b5132c1717597e71abf3da010"
D83_TREE = "e5f5f60e36b46900fee7e2b9b2fdee6bb8460e24"
SOURCE_PATH = "Sources/VoxeliaMetal/MetalVolumeExecutor.swift"
D86_TEST_PATH = (
    "Tests/VoxeliaCoreFoundationTests/"
    "D86MetalResidentFrameParameterPackingTests.swift"
)
D87_TEST_PATH = (
    "Tests/VoxeliaCoreFoundationTests/"
    "D87MetalResidentReleaseLifetimeTests.swift"
)
PA04_TEST_PATH = (
    "Tests/VoxeliaCoreFoundationTests/PA04MetalRenderSessionTests.swift"
)
REQUIREMENTS_PATH = (
    "Governance/POST_PH12_D87_RELEASE_LIFETIME_CORRECTNESS_REQUIREMENTS.json"
)
TRACEABILITY_PATH = (
    "Governance/POST_PH12_D87_RELEASE_LIFETIME_CORRECTNESS_TRACEABILITY.json"
)
REQUIREMENTS_SHA256 = (
    "8b8bf482fadaaf2f6a4d93989d868e04f9152a0e198f035b176fa90888f6bbab"
)
TRACEABILITY_SHA256 = (
    "54fe2a8f43377900e42350c8760273366b4ec68a563a16a8739a5268c30c1839"
)
D87_TEST_SHA256 = "c1977ee0529ad5dbd127d45bc82a8b0230167a391fad2829292a6ec3ecca1220"
TEST_SCRIPT_SHA256 = "62064d05e471ab883166e52939e9d16473a8e2a0b522982a00dc01d4522e18e3"
SOURCE_SHA256 = "65d14eee1d18ffc4b4ebbc45c1ad8addef83414436c2f8a4f15ae2be378397e3"
D86_HISTORICAL_PATHS = (
    "Governance/POST_PH12_D86_RESIDENT_FRAME_PARAMETER_PACKING_GOVERNANCE.json",
    "Governance/POST_PH12_D86_RESIDENT_FRAME_PARAMETER_PACKING_REQUIREMENTS.json",
    "Governance/POST_PH12_D86_RESIDENT_FRAME_PARAMETER_PACKING_TRACEABILITY.json",
    "Tools/post_ph12_d86_resident_frame_parameter_packing_check.py",
    "Tools/Tests/test_post_ph12_d86_resident_frame_parameter_packing_check.py",
)
D83_EXACT_BLOCK_MARKERS = (
    "  private final class PreparedPresentationFrame: @unchecked Sendable",
    "  private struct ResidentPresentationAllocationShape",
    "  public func executeResidentPresentation(",
    "  private func performResidentPresentationWork(",
    "  private func residentPresentationAllocationShape(",
    "  private func modeledResidentFrameResourceBytes(",
    "  private func renderResidentForPresentation(",
    "  private func present(\n",
)
D86_MODEL_ANNOTATION = '''  @Test(
    "resident preflight independently models exactly two allocations",
    .disabled("Superseded by D87 four-buffer Release-correctness rollback")
  )'''
D86_MODEL_ORIGINAL = (
    '  @Test("resident preflight independently models exactly two allocations")'
)
D86_PHYSICAL_ANNOTATION = '''  @Test(
    "physical Metal topology owns and releases exactly two buffer objects",
    .disabled("Superseded by D87 four-buffer Release-correctness rollback")
  )'''
D86_PHYSICAL_ORIGINAL = (
    '  @Test("physical Metal topology owns and releases exactly two buffer objects")'
)
D86_COPY_CONDITIONAL = '''#if !DEBUG
  @Test(
    "packed Metal bytes preserve all three typed parameter regions",
    .disabled(
      "Superseded by D87 four-buffer Release-correctness rollback under optimized builds"
    )
  )
#else
  @Test("packed Metal bytes preserve all three typed parameter regions")
#endif'''
D86_COPY_ORIGINAL = (
    '  @Test("packed Metal bytes preserve all three typed parameter regions")'
)
EXPECTED_INVENTORY = {
    ("M", "AGENTS.md"),
    ("M", "Scripts/conformance.sh"),
    ("M", "Scripts/lint.sh"),
    ("M", "Scripts/test.sh"),
    ("M", SOURCE_PATH),
    ("M", D86_TEST_PATH),
    ("A", D87_TEST_PATH),
    ("M", PA04_TEST_PATH),
    ("A", REQUIREMENTS_PATH),
    ("A", TRACEABILITY_PATH),
    ("A", "Tools/post_ph12_d87_release_lifetime_correctness_check.py"),
    ("A", "Tools/Tests/test_post_ph12_d87_release_lifetime_correctness_check.py"),
}


def command(root: Path, *arguments: str) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run(arguments, cwd=root, capture_output=True, check=False)


def revision_bytes(root: Path, revision: str, relative: str) -> bytes | None:
    result = command(root, "git", "show", f"{revision}:{relative}")
    return None if result.returncode else result.stdout


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def extract_block(source: str, marker: str) -> str | None:
    start = source.find(marker)
    if start < 0:
        return None
    opening = source.find("{", start)
    if opening < 0:
        return None
    depth = 0
    for index in range(opening, len(source)):
        character = source[index]
        if character == "{":
            depth += 1
        elif character == "}":
            depth -= 1
            if depth == 0:
                return source[start : index + 1]
    return None


def governance_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    expected = (
        (REQUIREMENTS_PATH, REQUIREMENTS_SHA256, "requirements"),
        (TRACEABILITY_PATH, TRACEABILITY_SHA256, "traceability"),
    )
    for relative, expected_hash, label in expected:
        path = root / relative
        if not path.is_file():
            errors.append(f"D87 {label} record is missing")
            continue
        data = path.read_bytes()
        if sha256(data) != expected_hash:
            errors.append(f"D87 {label} record differs")
            continue
        try:
            payload = json.loads(data)
        except json.JSONDecodeError:
            errors.append(f"D87 {label} record is invalid JSON")
            continue
        for key in ("acceptanceClaim", "releaseClaim"):
            if payload.get(key) is not False:
                errors.append(f"D87 {label} {key} differs")
    agents = root / "AGENTS.md"
    if not agents.is_file():
        return errors + ["D87 AGENTS authority is missing"]
    text = agents.read_text(encoding="utf-8")
    required = (
        "## D87 optimized-Release lifetime-correctness successor",
        BASE_COMMIT,
        BASE_TREE,
        "exact D83 live resident-frame topology",
        "fixed count of four",
        "manual ARC",
        "broad D86 suite disable is forbidden",
        "disposable checkout at exact commit",
        "canonical consumer regression",
        "No tag, release",
    )
    for token in required:
        if token not in text:
            errors.append(f"D87 AGENTS authority token is missing: {token}")
    if text.count("## D87 optimized-Release lifetime-correctness successor") != 1:
        errors.append("D87 AGENTS authority count differs")
    return errors


def base_binding_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    for label, revision, expected_tree in (
        ("D87 base", BASE_COMMIT, BASE_TREE),
        ("D83 control", D83_COMMIT, D83_TREE),
    ):
        result = command(root, "git", "rev-parse", f"{revision}^{{tree}}")
        if result.returncode or result.stdout.decode().strip() != expected_tree:
            errors.append(f"{label} commit/tree differs")
        if command(root, "git", "merge-base", "--is-ancestor", revision, "HEAD").returncode:
            errors.append(f"HEAD does not retain {label}")
    return errors


def source_errors(source: str, d83_source: str) -> list[str]:
    errors: list[str] = []
    for marker in D83_EXACT_BLOCK_MARKERS:
        observed = extract_block(source, marker)
        expected = extract_block(d83_source, marker)
        if observed is None or expected is None or observed != expected:
            errors.append(f"D87 live D83 block differs: {marker.strip()}")
    render = extract_block(source, "  private func renderResidentForPresentation(") or ""
    frame = extract_block(
        source, "  private final class PreparedPresentationFrame: @unchecked Sendable"
    ) or ""
    present = extract_block(source, "  private func present(\n") or ""
    execute_resident = extract_block(
        source, "  public func executeResidentPresentation("
    ) or ""
    perform_resident = extract_block(
        source, "  private func performResidentPresentationWork("
    ) or ""
    required_render = (
        "let controlBuffer = unsafe makeBuffer(prepared.controlRows)",
        "let vectorBuffer = unsafe makeBuffer(prepared.vectors)",
        "let countBuffer = unsafe makeBuffer(prepared.counts)",
        "controlBuffer, vectorBuffer, countBuffer, outputBuffer",
        "encoder.setBuffer(controlBuffer, offset: 0, index: 1)",
        "encoder.setBuffer(vectorBuffer, offset: 0, index: 2)",
        "encoder.setBuffer(countBuffer, offset: 0, index: 3)",
        "retainedBuffers: [controlBuffer, vectorBuffer]",
        "trackedAllocationCount: 4",
    )
    for token in required_render:
        if token not in render:
            errors.append(f"D87 four-buffer render token is missing: {token}")
    for forbidden in (
        "parameterBuffer",
        "countBufferOffset",
        "trackedAllocationCount: 2",
        "trackedAllocationCount: 3",
        "Unmanaged",
        "RetainedAsyncFailure",
    ):
        if any(
            forbidden in block
            for block in (render, frame, execute_resident, perform_resident)
        ):
            errors.append(f"D87 stale packed/ownership token remains: {forbidden}")
    if "encoder.setFragmentBuffer(frame.countBuffer, offset: 0, index: 1)" not in present:
        errors.append("D87 dedicated fragment count binding differs")
    witness = "func residentPresentationTransientAllocationWitness("
    witness_index = source.find(witness)
    if witness_index < 0:
        errors.append("D86 internal allocation witness is missing")
    elif "#if DEBUG" in source[max(0, witness_index - 120) : witness_index]:
        errors.append("D86 internal allocation witness is unavailable in Release")
    return errors


def source_file_errors(root: Path = ROOT) -> list[str]:
    current = root / SOURCE_PATH
    d83 = revision_bytes(root, D83_COMMIT, SOURCE_PATH)
    if not current.is_file() or d83 is None:
        return ["D87 source or D83 control source is unavailable"]
    errors = source_errors(
        current.read_text(encoding="utf-8"), d83.decode("utf-8")
    )
    if sha256(current.read_bytes()) != SOURCE_SHA256:
        errors.append("D87 MetalVolumeExecutor source hash differs")
    return errors


def d86_projection_errors(base: str, current: str) -> list[str]:
    errors: list[str] = []
    if ".disabled(" in current and current.count(".disabled(") != 3:
        errors.append("D87 D86 witness has a broad or extra disabled trait")
    if "@Suite(" in current:
        suite_end = current.find("struct D86MetalResidentFrameParameterPackingTests")
        if ".disabled(" in current[:suite_end]:
            errors.append("D87 broadly disables the D86 suite")
    projected = current
    for annotation, original, label in (
        (D86_COPY_CONDITIONAL, D86_COPY_ORIGINAL, "optimized copy/read"),
        (D86_MODEL_ANNOTATION, D86_MODEL_ORIGINAL, "model"),
        (D86_PHYSICAL_ANNOTATION, D86_PHYSICAL_ORIGINAL, "physical"),
    ):
        if projected.count(annotation) != 1:
            errors.append(f"D87 D86 {label} supersession annotation differs")
        projected = projected.replace(annotation, original, 1)
    if projected != base:
        errors.append("D87 D86 witness projection differs beyond narrow annotations")
    return errors


def witness_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    d86_base = revision_bytes(root, BASE_COMMIT, D86_TEST_PATH)
    d86_path = root / D86_TEST_PATH
    if d86_base is None or not d86_path.is_file():
        errors.append("D87 D86 witness projection is unavailable")
    else:
        errors.extend(
            d86_projection_errors(
                d86_base.decode("utf-8"), d86_path.read_text(encoding="utf-8")
            )
        )
    pa04_base = revision_bytes(root, D83_COMMIT, PA04_TEST_PATH)
    pa04_path = root / PA04_TEST_PATH
    if pa04_base is None or not pa04_path.is_file() or pa04_path.read_bytes() != pa04_base:
        errors.append("D87 active PA04 visible witness differs from D83 control")
    d87_path = root / D87_TEST_PATH
    if not d87_path.is_file():
        return errors + ["D87 Release regression witness is missing"]
    if sha256(d87_path.read_bytes()) != D87_TEST_SHA256:
        errors.append("D87 Release regression witness hash differs")
    d87 = d87_path.read_text(encoding="utf-8")
    required = (
        '@Suite("D87 optimized Release resident-frame lifetime", .serialized)',
        '@Test("inactive error survives child-task unwind and transient ownership releases")',
        "Task { @MainActor in",
        "try await submission.value",
        "catch let error as MetalContractError",
        "error == .presentationTargetInactive",
        "failed.residency.livePhysicalAllocationCount",
        "before.residency.livePhysicalAllocationCount",
        "failed.residency.lifetimePhysicalAllocationCount",
        "before.residency.lifetimePhysicalAllocationCount",
        "failed.residency.lifetimePhysicalReleaseCount",
        "before.residency.lifetimePhysicalReleaseCount",
        "cumulativeReleasedBytes.addingReportingOverflow",
        "closed.resources.cumulativeReservedBytes == closed.resources.cumulativeReleasedBytes",
        "closed.residency.livePhysicalAllocationCount == 0",
    )
    for token in required:
        if token not in d87:
            errors.append(f"D87 Release witness token is missing: {token}")
    if ".disabled(" in d87 or "#if DEBUG" in d87:
        errors.append("D87 Release witness is disabled or Debug-only")
    return errors


def historical_d86_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    for relative in D86_HISTORICAL_PATHS:
        base = revision_bytes(root, BASE_COMMIT, relative)
        current = root / relative
        if base is None or not current.is_file() or current.read_bytes() != base:
            errors.append(f"D87 historical D86 record differs: {relative}")
    return errors


def effective_inventory(root: Path) -> tuple[set[tuple[str, str]], list[str]]:
    statuses: dict[str, str] = {}
    errors: list[str] = []

    def record(status: str, path: str) -> None:
        normalized = status[0]
        if normalized in {"D", "R", "C"}:
            errors.append(f"D87 inventory deletes, renames or copies: {path}")
            return
        previous = statuses.get(path)
        if previous is None or previous == normalized:
            statuses[path] = normalized
        elif {previous, normalized} == {"A", "M"}:
            statuses[path] = "A"
        else:
            errors.append(f"D87 inventory status conflicts: {path}")

    for arguments in (
        ("git", "diff", "--name-status", BASE_COMMIT, "HEAD"),
        ("git", "diff", "--cached", "--name-status"),
        ("git", "diff", "--name-status"),
    ):
        result = command(root, *arguments)
        if result.returncode:
            errors.append("D87 inventory is unavailable")
            continue
        for line in result.stdout.decode().splitlines():
            fields = line.split("\t")
            if len(fields) >= 2:
                record(fields[0], fields[-1])
    untracked = command(root, "git", "ls-files", "--others", "--exclude-standard")
    if untracked.returncode:
        errors.append("D87 untracked inventory is unavailable")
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
            errors.append(f"D87 inventory missing: {missing}")
        if unexpected:
            errors.append(f"D87 inventory unexpected: {unexpected}")
    return errors


def scope_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    changed = command(root, "git", "diff", "--name-only", BASE_COMMIT, "--", "Package.swift", "Sources", "Shaders")
    if changed.returncode:
        return ["D87 protected source inventory is unavailable"]
    if set(changed.stdout.decode().splitlines()) != {SOURCE_PATH}:
        errors.append("D87 package/source/shader scope differs")
    diff = command(root, "git", "diff", "--unified=0", BASE_COMMIT, "--", SOURCE_PATH)
    if diff.returncode:
        errors.append("D87 source diff is unavailable")
    else:
        added = [
            line
            for line in diff.stdout.decode().splitlines()
            if line.startswith("+") and not line.startswith("+++")
        ]
        if any("public " in line or "package " in line for line in added):
            errors.append("D87 public or package declaration delta is present")
    return errors


def script_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    expected = {
        "Scripts/lint.sh": (
            "post_ph12_d87_release_lifetime_correctness_check.py\" lint",
        ),
        "Scripts/conformance.sh": (
            "post_ph12_d87_release_lifetime_correctness_check.py\" conformance",
            "test_post_ph12_d87_release_lifetime_correctness_check.py",
        ),
        "Scripts/test.sh": (
            "PA04MetalRenderSessionTests.visiblePhysicalTiming",
            "PostPH12PresentationTargetTests.physicalDirectPresentation",
            "D87MetalResidentReleaseLifetimeTests.inactiveErrorEscapesChildTask",
            "/Applications/Xcode.app/Contents/Developer",
            "--configuration release",
            "validate_isolated_swift_test_xunit.py",
        ),
    }
    for relative, tokens in expected.items():
        path = root / relative
        if not path.is_file():
            errors.append(f"D87 script is missing: {relative}")
            continue
        text = path.read_text(encoding="utf-8")
        for token in tokens:
            if token not in text:
                errors.append(f"D87 script token is missing in {relative}: {token}")
    test_script = (root / "Scripts/test.sh").read_text(encoding="utf-8")
    if sha256((root / "Scripts/test.sh").read_bytes()) != TEST_SCRIPT_SHA256:
        errors.append("D87 active test gate hash differs")
    for forbidden in (
        "superseded_tests",
        "D86MetalResidentFrameParameterPackingTests.physicalTwoBufferAllocation",
    ):
        if forbidden in test_script:
            errors.append(f"D87 active test gate retains stale topology: {forbidden}")
    return errors


def historical_replay_errors(root: Path = ROOT) -> list[str]:
    with tempfile.TemporaryDirectory(prefix="voxelia-d87-d86-base-replay-") as directory:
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
            return ["D87 historical D86 disposable clone failed"]
        checkout = command(replay, "git", "checkout", "--quiet", "--detach", BASE_COMMIT)
        if checkout.returncode:
            return ["D87 historical D86 exact checkout failed"]
        result = command(replay, "./Scripts/conformance.sh")
        if result.returncode:
            detail = (result.stdout + result.stderr).decode("utf-8", errors="replace")[-2000:]
            return [f"D87 historical D86 conformance replay failed:\n{detail}"]
    return []


def all_errors(root: Path = ROOT, include_replay: bool = False) -> list[str]:
    errors: list[str] = []
    for check in (
        governance_errors,
        base_binding_errors,
        source_file_errors,
        witness_errors,
        historical_d86_errors,
        inventory_errors,
        scope_errors,
        script_errors,
    ):
        errors.extend(check(root))
    if include_replay:
        errors.extend(historical_replay_errors(root))
    return errors


def main() -> int:
    mode = sys.argv[1] if len(sys.argv) > 1 else "conformance"
    if mode not in {"lint", "conformance"}:
        print("usage: post_ph12_d87_release_lifetime_correctness_check.py [lint|conformance]")
        return 2
    errors = all_errors(include_replay=mode == "conformance")
    if errors:
        for error in errors:
            print(f"error: {error}")
        return 1
    print(f"D87 optimized-Release correctness {mode} passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
