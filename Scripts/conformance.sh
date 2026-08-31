#!/bin/bash
# SPDX-License-Identifier: MIT

set -uo pipefail

repository_root="$(cd "$(dirname "$0")/.." && pwd)"
result_directory="$repository_root/.build/post-ph12-direct-presentation"
log_file="$result_directory/conformance.log"
result_file="$result_directory/conformance.json"
mkdir -p "$result_directory"
: >"$log_file"

exit_code=0
DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode-26.2.app/Contents/Developer}" \
    python3 "$repository_root/Tools/post_ph12_d86_resident_frame_parameter_packing_check.py" conformance >>"$log_file" 2>&1 || exit_code=$?
python3 -m unittest discover \
    -s "$repository_root/Tools/Tests" \
    -p "test_post_ph12_d86_resident_frame_parameter_packing_check.py" \
    >>"$log_file" 2>&1 || exit_code=$?
python3 -m unittest discover \
    -s "$repository_root/Tools/Tests" \
    -p "test_validate_isolated_swift_test_xunit.py" \
    >>"$log_file" 2>&1 || exit_code=$?

cat "$log_file"
python3 "$repository_root/Scripts/write_result.py" \
    --gate conformance \
    --command "D86 resident-frame parameter-packing conformance with exact D83 base replay and fail-closed checker self-tests" \
    --exit-code "$exit_code" \
    --output "$result_file"
exit "$exit_code"
