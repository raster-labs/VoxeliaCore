#!/bin/bash
# SPDX-License-Identifier: MIT

set -uo pipefail

repository_root="$(cd "$(dirname "$0")/.." && pwd)"
result_directory="$repository_root/.build/ph05"
log_file="$result_directory/lint.log"
result_file="$result_directory/lint.json"
mkdir -p "$result_directory"

set +e
python3 "$repository_root/Tools/ph05_check.py" lint >"$log_file" 2>&1
exit_code=$?
set -e

cat "$log_file"
python3 "$repository_root/Scripts/write_result.py" \
    --gate lint \
    --command "python3 Tools/ph05_check.py lint" \
    --exit-code "$exit_code" \
    --output "$result_file"
exit "$exit_code"
