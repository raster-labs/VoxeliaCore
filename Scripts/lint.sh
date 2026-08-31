#!/bin/bash
# SPDX-License-Identifier: MIT

set -uo pipefail

repository_root="$(cd "$(dirname "$0")/.." && pwd)"
result_directory="$repository_root/.build/post-ph12-direct-presentation"
log_file="$result_directory/lint.log"
result_file="$result_directory/lint.json"
mkdir -p "$result_directory"

set +e
python3 "$repository_root/Tools/post_ph12_d86_resident_frame_parameter_packing_check.py" lint >"$log_file" 2>&1
exit_code=$?
set -e

cat "$log_file"
python3 "$repository_root/Scripts/write_result.py" \
    --gate lint \
    --command "python3 Tools/post_ph12_d86_resident_frame_parameter_packing_check.py lint" \
    --exit-code "$exit_code" \
    --output "$result_file"
exit "$exit_code"
