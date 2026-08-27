#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Write one machine-readable local PH-07 gate result."""

from __future__ import annotations

import argparse
import json
import subprocess
from datetime import datetime, timezone
from pathlib import Path


def git_value(root: Path, arguments: list[str]) -> str | None:
    completed = subprocess.run(
        ["git", *arguments],
        cwd=root,
        text=True,
        capture_output=True,
        check=False,
    )
    return completed.stdout.strip() if completed.returncode == 0 else None


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--gate", required=True)
    parser.add_argument("--command", required=True)
    parser.add_argument("--exit-code", required=True, type=int)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--components", default="")
    arguments = parser.parse_args()

    root = Path(__file__).resolve().parents[1]
    commit = git_value(root, ["rev-parse", "HEAD"])
    status = git_value(root, ["status", "--porcelain=v1", "--untracked-files=all"])
    components = [item for item in arguments.components.split(",") if item]
    result = "passed" if arguments.exit_code == 0 else "failed"
    document = {
        "schemaVersion": "1.0.0",
        "recordType": "local_gate_result",
        "repository": "Raster-Lab/VoxeliaCore",
        "phase": "PH-07",
        "gate": arguments.gate,
        "command": arguments.command,
        "executedAtUtc": datetime.now(timezone.utc).isoformat().replace("+00:00", "Z"),
        "executed": True,
        "result": result,
        "exitCode": arguments.exit_code,
        "truthState": "executed_passed" if result == "passed" else "executed_failed",
        "components": components,
        "sourceState": {
            "commit": commit,
            "workingTreeClean": status == "",
        },
        "acceptanceClaim": False,
    }
    arguments.output.parent.mkdir(parents=True, exist_ok=True)
    arguments.output.write_text(
        json.dumps(document, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
