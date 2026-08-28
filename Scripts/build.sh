#!/bin/bash
# SPDX-License-Identifier: MIT

set -uo pipefail

repository_root="$(cd "$(dirname "$0")/.." && pwd)"
result_directory="$repository_root/.build/post-ph12-direct-presentation"
log_file="$result_directory/build.log"
result_file="$result_directory/build.json"
mkdir -p "$result_directory"

set +e
DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode-26.2.app/Contents/Developer}" \
    swift build --package-path "$repository_root" >"$log_file" 2>&1
exit_code=$?
set -e

cat "$log_file"
python3 "$repository_root/Scripts/write_result.py" \
    --gate build \
    --command "Xcode 26.2 swift build --package-path <repository>" \
    --exit-code "$exit_code" \
    --output "$result_file"
exit "$exit_code"
