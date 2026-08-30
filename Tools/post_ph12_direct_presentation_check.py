#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Fail-closed checks for authorized post-PH12 direct presentation work."""

from __future__ import annotations

import hashlib
import io
import json
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path
from typing import Any

import ph00_check


ROOT = Path(__file__).resolve().parents[1]
BASE_ACCEPTED_COMMIT = "8a7844864709b02219db86b994a5eaf99c1d38fa"
ENTRY_REQUEST_SHA256 = "a2bfb4370ab4bee2a4d14fda7a13835423849a61c0a1cb4a57ee24c92f473658"
CONTROL_ID = "POST-PH12-2026-08-28-rasteroneimage-adoption-entry-001"
SOURCE_SHA256 = "140ec99d8458390c1acf8e8673ad4b28e89d5b1fef3f4a079759d395c4d06400"
ENTRY_POINTS = [
    "voxeliaVolumeRaycast",
    "voxeliaPresentationVertex",
    "voxeliaPresentationFragment",
]
ARTIFACTS = {
    "macos": ("4d436b15f8b71cda23643110b77b78dd62a4732875567b15b0a6aadd3eefb14b", "air64-apple-macos15.0"),
    "ios": ("8645ee6108b17f8b3c83ab128479b3b07a0767a7dbd9de597178883dc129098b", "air64-apple-ios18.0"),
    "tvos": ("9b417e9f978df50ce24cc0c4b87dd918b37c2eecf9dc5f47112247aecdc5591e", "air64-apple-tvos18.0"),
    "visionos": ("5c34d39d899436b709b28a6ba0917c99be5dcc563c6395dee462468ca569e64e", "air64-apple-xros2.0"),
}
REQUIREMENTS = {f"REQ-CORE-POST-PH12-DP-{number:03d}" for number in range(1, 10)}
TESTS = {f"POST-PH12-DP-T{number:03d}" for number in range(1, 16)}
REFUSALS = [
    ("VOX-REN-046", "presentationTargetViewportMismatch"),
    ("VOX-REN-047", "presentationTargetProfileMismatch"),
    ("VOX-REN-048", "presentationTargetRequiresPresentationOnly"),
    ("VOX-REN-049", "presentationAlreadyCommitted"),
    ("VOX-REN-050", "presentationCommitMismatch"),
    ("VOX-MTL-016", "presentationPipelineUnavailable"),
    ("VOX-MTL-017", "presentationTargetInactive"),
    ("VOX-MTL-018", "presentationTargetBusy"),
    ("VOX-MTL-019", "presentationTargetDescriptorMismatch"),
    ("VOX-MTL-020", "presentationDeviceMismatch"),
    ("VOX-MTL-021", "drawableUnavailable"),
    ("VOX-MTL-022", "drawableIdentifierOverflow"),
    ("VOX-MTL-023", "drawableTextureMismatch"),
    ("VOX-MTL-024", "drawableLeaseMismatch"),
    ("VOX-MTL-025", "presentationCommandEncodingFailed"),
    ("VOX-MTL-026", "presentedTimeUnavailable"),
    ("VOX-MTL-027", "presentationTimeout"),
]
NEW_PUBLIC_TYPES = {
    "RenderPresentationCommitDecision",
    "RenderPresentationTargetDescriptor",
    "RenderPresentationTargetLeaseDescriptor",
    "MetalDirectPresentationObservation",
    "MetalDirectPresentationDecision",
    "MetalLayerPresentationTarget",
}


def load_json(relative: str, root: Path = ROOT) -> Any:
    return json.loads((root / relative).read_text(encoding="utf-8"))


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def command(root: Path, *arguments: str) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run(arguments, cwd=root, capture_output=True, check=False)


def requirements_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    requirements = load_json("Governance/POST_PH12_DIRECT_PRESENTATION_REQUIREMENTS.json", root)
    traceability = load_json("Governance/POST_PH12_DIRECT_PRESENTATION_TRACEABILITY.json", root)
    requirement_rows = requirements.get("requirements", [])
    test_rows = traceability.get("tests", [])
    requirement_ids = [str(row.get("id", "")) for row in requirement_rows]
    test_ids = [str(row.get("id", "")) for row in test_rows]
    if requirements.get("controlId") != CONTROL_ID:
        errors.append("post-PH12 requirement control identifier differs")
    if set(requirement_ids) != REQUIREMENTS or len(requirement_ids) != len(REQUIREMENTS):
        errors.append("post-PH12 requirement identifiers differ or duplicate")
    if traceability.get("controlId") != CONTROL_ID:
        errors.append("post-PH12 traceability control identifier differs")
    if set(test_ids) != TESTS or len(test_ids) != len(TESTS):
        errors.append("post-PH12 traceability identifiers differ or duplicate")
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
    if any(not value for value in traced.values()):
        errors.append("post-PH12 requirements are not fully covered")
    return errors


def governance_errors(root: Path = ROOT) -> list[str]:
    errors = requirements_errors(root)
    governance = load_json("Governance/POST_PH12_DIRECT_PRESENTATION_GOVERNANCE.json", root)
    expected = {
        "controlId": CONTROL_ID,
        "entryRequestSha256": ENTRY_REQUEST_SHA256,
        "baseAcceptedCommit": BASE_ACCEPTED_COMMIT,
        "implementationBranch": "codex/post-ph12-direct-presentation",
        "truthState": "locally_qualified_candidate_ready_for_validation_not_accepted",
        "implementationCommit": "53a3a75c292dd6bb87149e969f5b386aa3ec6f54",
        "implementationTree": "39ae397b81d8d8feb2573849d506d4b4d8ed2d55",
        "runtimeShaderCompilationPermitted": False,
        "directPresentationCPUReadbackPermitted": False,
        "offscreenReadbackRemainsExplicitAndSeparate": True,
        "sourceRepositoriesUsedAsRuntimeDependencies": [],
        "patientDerivedMaterialUsed": False,
        "shaderSourceSha256": SOURCE_SHA256,
        "artifactSha256": {name: value[0] for name, value in ARTIFACTS.items()},
        "localQualificationRecord": "Governance/POST_PH12_DIRECT_PRESENTATION_LOCAL_QUALIFICATION.json",
        "acceptanceClaim": False,
        "releaseClaim": False,
    }
    for key, value in expected.items():
        if governance.get(key) != value:
            errors.append(f"post-PH12 governance field differs: {key}")
    refusal_rows = load_json(
        "Governance/POST_PH12_DIRECT_PRESENTATION_REFUSAL_REGISTRY.json", root
    ).get("entries", [])
    if [(row.get("code"), row.get("case")) for row in refusal_rows] != REFUSALS:
        errors.append("post-PH12 governed refusal registry differs")
    ownership = load_json("Governance/API_OWNERSHIP.json", root)
    if ownership.get("phase") != "POST-PH12-PA-01":
        errors.append("API ownership phase differs")
    owned = {
        value
        for row in ownership.get("candidateContracts", [])
        for value in row.get("publicTypes", [])
    }
    if not NEW_PUBLIC_TYPES.issubset(owned):
        errors.append("post-PH12 public types are not fully owned")
    qualification = load_json(
        "Governance/POST_PH12_DIRECT_PRESENTATION_LOCAL_QUALIFICATION.json", root
    )
    if qualification.get("implementationCommit") != expected["implementationCommit"]:
        errors.append("post-PH12 qualification implementation commit differs")
    if qualification.get("implementationTree") != expected["implementationTree"]:
        errors.append("post-PH12 qualification implementation tree differs")
    if qualification.get("qualificationSourceCommit") != (
        "b5692ec567109901ef962147f982b67444e2616a"
    ):
        errors.append("post-PH12 qualification source commit differs")
    if qualification.get("qualificationSourceTree") != (
        "5ea1f40a7762ef9a61183d719831d856f032cd2d"
    ):
        errors.append("post-PH12 qualification source tree differs")
    if qualification.get("sourceStateCleanAtQualification") is not True:
        errors.append("post-PH12 qualification was not replayed from clean source")
    if qualification.get("actualVisibleCompositorCallbackQualification") != (
        "pending_voxelia_validation_application_host"
    ):
        errors.append("post-PH12 Core makes an invalid visible-compositor claim")
    if qualification.get("acceptanceClaim") is not False:
        errors.append("post-PH12 qualification makes an acceptance claim")
    return errors


def baseline_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    if command(root, "git", "cat-file", "-e", f"{BASE_ACCEPTED_COMMIT}^{{commit}}").returncode:
        return ["accepted post-PH12 base commit is unavailable"]
    if command(root, "git", "merge-base", "--is-ancestor", BASE_ACCEPTED_COMMIT, "HEAD").returncode:
        errors.append("candidate HEAD does not descend from the accepted base")
    for item in sorted((root / "Governance").glob("PH*.json")):
        relative = str(item.relative_to(root))
        accepted = command(root, "git", "show", f"{BASE_ACCEPTED_COMMIT}:{relative}")
        if accepted.returncode or accepted.stdout != item.read_bytes():
            errors.append(f"accepted historical governance differs: {relative}")
    archived = command(root, "git", "archive", BASE_ACCEPTED_COMMIT)
    if archived.returncode:
        errors.append("accepted base archive could not be created")
        return errors
    with tempfile.TemporaryDirectory(prefix="voxelia-core-accepted-") as directory:
        with tarfile.open(fileobj=io.BytesIO(archived.stdout), mode="r:") as archive:
            for member in archive.getmembers():
                if member.name.startswith("/") or ".." in Path(member.name).parts:
                    errors.append("accepted base archive contains an unsafe path")
                    return errors
            archive.extractall(directory)
        replay = subprocess.run(
            [sys.executable, str(Path(directory) / "Tools/ph09_check.py"), "conformance"],
            cwd=directory,
            capture_output=True,
            check=False,
        )
        if replay.returncode:
            errors.append("accepted PH-09 canonical conformance replay failed")
        checker_tests = subprocess.run(
            [
                sys.executable,
                "-m",
                "unittest",
                "discover",
                "-s",
                str(Path(directory) / "Tools/Tests"),
                "-p",
                "test_*.py",
            ],
            cwd=directory,
            capture_output=True,
            check=False,
        )
        if checker_tests.returncode:
            errors.append("accepted static-checker self-test replay failed")
    return errors


def implementation_errors(root: Path = ROOT) -> list[str]:
    errors: list[str] = []
    package = (root / "Package.swift").read_text(encoding="utf-8")
    if package.count(".library(") != 12 or "dependencies: []" not in package:
        errors.append("twelve-product or zero-external-dependency boundary differs")
    for token in [".macOS(.v15)", ".iOS(.v18)", ".tvOS(.v18)", ".visionOS(.v2)",
                  "swiftLanguageModes: [.v6]"]:
        if token not in package:
            errors.append(f"package platform or Swift mode token absent: {token}")
    source_text = "\n".join(
        item.read_text(encoding="utf-8") for item in sorted((root / "Sources").rglob("*.swift"))
    )
    for forbidden in ["import OneRender", "import RasterOneImage", "import VTK", "makeLibrary(source:"]:
        if forbidden in source_text:
            errors.append(f"forbidden runtime dependency or compilation token present: {forbidden}")
    executor = (root / "Sources/VoxeliaMetal/MetalVolumeExecutor.swift").read_text(encoding="utf-8")
    direct = executor[executor.index("public func executePresentation"):executor.index("private func validate(")]
    ordered = [
        "validatePresentation(request)",
        "executionGate.admissionDecision",
        "ledger.reserve",
        "executionGate.completionDecision",
        "executionGate.outputDecision",
        "presentationAuthority.admit",
        "target.acquire",
        "presentationAuthority.commitForPresentation",
        "unsafe present(",
        "presentationAuthority.recordPresented",
        "ledger.release",
    ]
    position = -1
    for token in ordered:
        next_position = direct.find(token, position + 1)
        if next_position < 0:
            errors.append(f"direct presentation sequence token absent or out of order: {token}")
            break
        position = next_position
    render = executor[
        executor.index("private func renderPreparedForPresentation"):
        executor.index("private func present(")
    ]
    if ".storageModePrivate" not in render or ".contents()" in render:
        errors.append("direct render buffer is not private GPU-only storage")
    for token in ["addPresentedHandler", "presentedTime", "presentationTimeout"]:
        if token not in executor:
            errors.append(f"actual presentation callback token absent: {token}")
    target = (root / "Sources/VoxeliaMetal/MetalLayerPresentationTarget.swift").read_text(
        encoding="utf-8"
    )
    for token in ["framebufferOnly = true", "outstandingDrawableID", "texture.usage.contains(.renderTarget)"]:
        if token not in target:
            errors.append(f"single-use drawable target token absent: {token}")
    shader = root / "Shaders/VoxeliaVolume.metal"
    if sha256(shader) != SOURCE_SHA256:
        errors.append("post-PH12 shader source digest differs")
    for platform, (artifact_digest, target_triple) in ARTIFACTS.items():
        prefix = root / f"Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-{platform}"
        manifest = json.loads(prefix.with_suffix(".manifest.json").read_text(encoding="utf-8"))
        if sha256(prefix.with_suffix(".metallib")) != artifact_digest:
            errors.append(f"{platform} post-PH12 metallib digest differs")
        expected_manifest = {
            "schemaVersion": "1.0.0",
            "sourceSha256": SOURCE_SHA256,
            "metallibSha256": artifact_digest,
            "compiler": "Apple metal 32023.864 (Metal Toolchain 17C7003j)",
            "target": target_triple,
            "entryPoints": ENTRY_POINTS,
        }
        if manifest != expected_manifest:
            errors.append(f"{platform} post-PH12 metallib manifest differs")
    changed = command(root, "git", "diff", "--name-status", BASE_ACCEPTED_COMMIT, "--")
    if changed.returncode:
        errors.append("candidate change inventory could not be read")
    else:
        allowed = (
            "AGENTS.md", "Package.swift", "Shaders/", "Sources/VoxeliaInteraction/",
            "Sources/VoxeliaMetal/", "Sources/VoxeliaRendering/",
            "Tests/", "Governance/API_OWNERSHIP.json", "Governance/POST_PH12_", "Scripts/",
            "Tools/post_ph12_", "Tools/Tests/test_post_ph12_",
        )
        for line in changed.stdout.decode("utf-8").splitlines():
            fields = line.split("\t")
            status, path = fields[0], fields[-1]
            if status.startswith(("D", "R")):
                errors.append(f"candidate deletes or renames an accepted path: {path}")
            if not any(path == prefix or path.startswith(prefix) for prefix in allowed):
                errors.append(f"candidate changes an unauthorized path: {path}")
        untracked = command(root, "git", "ls-files", "--others", "--exclude-standard")
        for path in untracked.stdout.decode("utf-8").splitlines():
            if not any(path == prefix or path.startswith(prefix) for prefix in allowed):
                errors.append(f"candidate adds an unauthorized path: {path}")
    agent = (root / "AGENTS.md").read_text(encoding="utf-8")
    if ENTRY_REQUEST_SHA256 not in agent:
        errors.append("entry authorization digest is absent from AGENTS.md")
    return errors


def conformance_errors(root: Path = ROOT) -> list[str]:
    errors = baseline_errors(root)
    errors.extend(governance_errors(root))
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
        "recordType": "post_ph12_direct_presentation_static_check",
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
