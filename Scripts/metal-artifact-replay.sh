#!/bin/bash
# SPDX-License-Identifier: MIT

set -uo pipefail

repository_root="$(cd "$(dirname "$0")/.." && pwd)"
result_directory="$repository_root/.build/post-ph12-direct-presentation"
log_file="$result_directory/metal-artifact-replay.log"
result_file="$result_directory/metal-artifact-replay.json"
developer_directory="${DEVELOPER_DIR:-/Applications/Xcode-26.2.app/Contents/Developer}"
temporary_directory="$(mktemp -d /tmp/voxelia-metal-artifact-replay.XXXXXX)"
mkdir -p "$result_directory"
: >"$log_file"

cleanup() {
    rm -rf "$temporary_directory"
}
trap cleanup EXIT

exit_code=0
compile_and_compare() {
    platform="$1"
    sdk="$2"
    triple="$3"
    air="$temporary_directory/VoxeliaVolume-$platform.air"
    metallib="$temporary_directory/VoxeliaVolume-$platform.metallib"
    staged="$repository_root/Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-$platform.metallib"
    DEVELOPER_DIR="$developer_directory" /usr/bin/xcrun --sdk "$sdk" metal \
        -std=metal3.2 -Wall -Werror -target "$triple" \
        -c "$repository_root/Shaders/VoxeliaVolume.metal" -o "$air" >>"$log_file" 2>&1 || {
            exit_code=1
            return
        }
    DEVELOPER_DIR="$developer_directory" /usr/bin/xcrun --sdk "$sdk" metallib \
        "$air" -o "$metallib" >>"$log_file" 2>&1 || {
            exit_code=1
            return
        }
    if ! /usr/bin/cmp -s "$metallib" "$staged"; then
        echo "$platform metallib replay differs from the staged artifact" >>"$log_file"
        /usr/bin/shasum -a 256 "$metallib" "$staged" >>"$log_file"
        exit_code=1
    fi
}

compile_and_compare macos macosx air64-apple-macos15.0
compile_and_compare ios iphoneos air64-apple-ios18.0
compile_and_compare ios-simulator iphonesimulator air64-apple-ios18.0-simulator
compile_and_compare tvos appletvos air64-apple-tvos18.0
compile_and_compare visionos xros air64-apple-xros2.0

cat "$log_file"
python3 "$repository_root/Scripts/write_result.py" \
    --gate metal-artifact-replay \
    --command "Xcode 26.2 deterministic Metal 3.2 artifact replay for four ARM64 platforms" \
    --exit-code "$exit_code" \
    --components "macos,ios,tvos,visionos" \
    --output "$result_file"
exit "$exit_code"
