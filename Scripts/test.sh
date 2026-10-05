#!/bin/bash
# SPDX-License-Identifier: MIT

set -uo pipefail

repository_root="$(cd "$(dirname "$0")/.." && pwd)"
result_directory="$repository_root/.build/post-ph12-direct-presentation"
log_file="$result_directory/test.log"
result_file="$result_directory/test.json"
mkdir -p "$result_directory"
scratch_root="$(mktemp -d "${TMPDIR:-/tmp}/voxelia-d87-test.XXXXXX")"
trap 'rm -rf -- "$scratch_root"' EXIT
support_scratch="$scratch_root/support"
reproducer_scratch="$scratch_root/reproducer"

exit_code=0
developer_directory="${DEVELOPER_DIR:-/Applications/Xcode-26.2.app/Contents/Developer}"
reproducer_developer_directory="${D87_REPRODUCER_DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
windowed_tests=(
    "MetalPresentationEvidenceTests.physicalStrictSession"
    "MetalPresentationEvidenceTests.physicalScheduledSession"
    "PostPH12PresentationTargetTests.physicalDirectPresentation"
    "MetalScalarPlanePresentationTests.physicalPlanePresentation"
    "MetalScalarRasterPresentationTests.physicalRasterPresentation"
    "RenderPresentationPipelineNativeTests.physicalPipeline"
)
release_tests=(
    "D87MetalResidentReleaseLifetimeTests.inactiveErrorEscapesChildTask"
    "RenderPresentationPipelineLifetimeTests.cancelAndCloseBoth"
)
skip_arguments=()
for test_name in "${windowed_tests[@]}"; do
    skip_arguments+=(--skip "$test_name")
done

DEVELOPER_DIR="$developer_directory" swift test \
    --package-path "$repository_root" \
    --scratch-path "$support_scratch" \
    "${skip_arguments[@]}" >"$log_file" 2>&1 || exit_code=1
isolated_index=0
for test_name in "${windowed_tests[@]}"; do
    isolated_index=$((isolated_index + 1))
    isolated_base="$result_directory/isolated-$isolated_index.xml"
    isolated_report="$result_directory/isolated-$isolated_index-swift-testing.xml"
    isolated_log="$result_directory/isolated-$isolated_index.log"
    DEVELOPER_DIR="$developer_directory" swift test \
        --package-path "$repository_root" \
        --scratch-path "$support_scratch" \
        --filter "$test_name" \
        --xunit-output "$isolated_base" >"$isolated_log" 2>&1 || exit_code=1
    cat "$isolated_log" >>"$log_file"
    python3 "$repository_root/Tools/validate_isolated_swift_test_xunit.py" \
        "$isolated_report" "$test_name" >>"$log_file" 2>&1 || exit_code=1
done
for release_variant in primary reproducer; do
    if [[ "$release_variant" == primary ]]; then
        release_developer_directory="$developer_directory"
        release_scratch="$support_scratch"
        release_driver=(swift)
    else
        release_developer_directory="$reproducer_developer_directory"
        release_scratch="$reproducer_scratch"
        release_driver=("$repository_root/Scripts/d87-reproducer-swift.sh")
    fi
    for test_name in "${release_tests[@]}"; do
        isolated_index=$((isolated_index + 1))
        isolated_base="$result_directory/isolated-$isolated_index.xml"
        isolated_report="$result_directory/isolated-$isolated_index-swift-testing.xml"
        isolated_log="$result_directory/isolated-$isolated_index.log"
        DEVELOPER_DIR="$release_developer_directory" "${release_driver[@]}" test \
            --package-path "$repository_root" \
            --scratch-path "$release_scratch" \
            --configuration release \
            --filter "$test_name" \
            --xunit-output "$isolated_base" >"$isolated_log" 2>&1 || exit_code=1
        cat "$isolated_log" >>"$log_file"
        python3 "$repository_root/Tools/validate_isolated_swift_test_xunit.py" \
            "$isolated_report" "$test_name" >>"$log_file" 2>&1 || exit_code=1
    done
done

cat "$log_file"
python3 "$repository_root/Scripts/write_result.py" \
    --gate test \
    --command "Full Swift suite under $developer_directory with all AppKit witnesses isolated, including the packaged plane probe; D87 child-task regression replayed as exact optimized-Release xUnit under $developer_directory and $reproducer_developer_directory (explicit secondary toolchain: ${D87_REPRODUCER_TOOLCHAIN_ROOT:-default Xcode})" \
    --exit-code "$exit_code" \
    --output "$result_file"
exit "$exit_code"
