#!/bin/bash
# SPDX-License-Identifier: MIT

set -uo pipefail

repository_root="$(cd "$(dirname "$0")/.." && pwd)"
result_directory="$repository_root/.build/post-ph12-direct-presentation"
probe_directory="$result_directory/platform-probes"
log_file="$result_directory/platform-probes.log"
result_file="$result_directory/platform-probes.json"
developer_directory="${DEVELOPER_DIR:-/Applications/Xcode-26.2.app/Contents/Developer}"
mkdir -p "$probe_directory"
: >"$log_file"

exit_code=0
run_probe() {
    name="$1"
    sdk="$2"
    triple="$3"
    sdk_path="$(DEVELOPER_DIR="$developer_directory" /usr/bin/xcrun --sdk "$sdk" --show-sdk-path)"
    DEVELOPER_DIR="$developer_directory" /usr/bin/swift build \
        --package-path "$repository_root" \
        --scratch-path "$probe_directory/$name-scratch" \
        --triple "$triple" \
        --sdk "$sdk_path" >>"$log_file" 2>&1 || exit_code=1
}

run_probe macos macosx arm64-apple-macosx15.0
run_probe ios iphoneos arm64-apple-ios18.0
run_probe ios-simulator iphonesimulator arm64-apple-ios18.0-simulator
run_probe tvos appletvos arm64-apple-tvos18.0
run_probe visionos xros arm64-apple-xros2.0

cat "$log_file"
python3 "$repository_root/Scripts/write_result.py" \
    --gate platform-probes \
    --command "Xcode 26.2 ARM64 macOS 15, iOS 18, tvOS 18 and visionOS 2 swift builds" \
    --exit-code "$exit_code" \
    --components "macos,ios,tvos,visionos" \
    --output "$result_file"
exit "$exit_code"
