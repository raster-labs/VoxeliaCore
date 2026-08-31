#!/bin/bash
# SPDX-License-Identifier: MIT

set -uo pipefail

repository_root="$(cd "$(dirname "$0")/.." && pwd)"
result_directory="$repository_root/.build/post-ph12-direct-presentation"
log_file="$result_directory/test.log"
result_file="$result_directory/test.json"
mkdir -p "$result_directory"

exit_code=0
developer_directory="${DEVELOPER_DIR:-/Applications/Xcode-26.2.app/Contents/Developer}"
superseded_tests=(
    "PA04MetalRenderSessionTests.visiblePhysicalTiming"
)
windowed_tests=(
    "PostPH12PresentationTargetTests.physicalDirectPresentation"
)
exact_xunit_tests=(
    "D86MetalResidentFrameParameterPackingTests.physicalTwoBufferAllocation"
)
skip_arguments=()
for test_name in "${superseded_tests[@]}" "${windowed_tests[@]}"; do
    skip_arguments+=(--skip "$test_name")
done

DEVELOPER_DIR="$developer_directory" swift test \
    --package-path "$repository_root" \
    "${skip_arguments[@]}" >"$log_file" 2>&1 || exit_code=1
isolated_index=0
for test_name in "${windowed_tests[@]}" "${exact_xunit_tests[@]}"; do
    isolated_index=$((isolated_index + 1))
    isolated_base="$result_directory/isolated-$isolated_index.xml"
    isolated_report="$result_directory/isolated-$isolated_index-swift-testing.xml"
    isolated_log="$result_directory/isolated-$isolated_index.log"
    DEVELOPER_DIR="$developer_directory" swift test \
        --package-path "$repository_root" \
        --filter "$test_name" \
        --xunit-output "$isolated_base" >"$isolated_log" 2>&1 || exit_code=1
    cat "$isolated_log" >>"$log_file"
    python3 "$repository_root/Tools/validate_isolated_swift_test_xunit.py" \
        "$isolated_report" "$test_name" >>"$log_file" 2>&1 || exit_code=1
done

cat "$log_file"
python3 "$repository_root/Scripts/write_result.py" \
    --gate test \
    --command "Xcode 26.2 full Swift suite with superseded PA04 four-allocation witness excluded, direct presentation isolated, and deterministic D86 physical two-buffer allocation replayed as exact xUnit" \
    --exit-code "$exit_code" \
    --output "$result_file"
exit "$exit_code"
