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
    python3 "$repository_root/Tools/consolidation_check.py" conformance >>"$log_file" 2>&1 || exit_code=$?
# The immutable initial Metal-plane checker runs in exact bbe71d7 replay.
# Current source upload/lifetime contracts are checked by its residency successor.
for test_pattern in test_consolidation_check.py test_consolidation_plane_check.py test_consolidation_field_residency_check.py test_consolidation_context_check.py test_consolidation_viewport_check.py test_plane_presentation_probe.py test_volume_presentation_probe.py test_shared_context_probe.py; do
    python3 -m unittest discover \
        -s "$repository_root/Tools/Tests" \
        -p "$test_pattern" >>"$log_file" 2>&1 || exit_code=$?
done
python3 -m unittest discover \
    -s "$repository_root/Tools/Tests" \
    -p "test_validate_isolated_swift_test_xunit.py" \
    >>"$log_file" 2>&1 || exit_code=$?

cat "$log_file"
python3 "$repository_root/Scripts/write_result.py" \
    --gate conformance \
    --command "Core imaging consolidation conformance with exact predecessor replay and boundary mutation tests" \
    --exit-code "$exit_code" \
    --output "$result_file"
exit "$exit_code"
