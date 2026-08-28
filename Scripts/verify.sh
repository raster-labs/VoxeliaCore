#!/bin/bash
# SPDX-License-Identifier: MIT

set -uo pipefail

repository_root="$(cd "$(dirname "$0")/.." && pwd)"
result_directory="$repository_root/.build/post-ph12-direct-presentation"
log_file="$result_directory/verify.log"
result_file="$result_directory/verify.json"
mkdir -p "$result_directory"
: >"$log_file"

exit_code=0
for gate in lint conformance build test platform-probes metal-artifact-replay; do
    "$repository_root/Scripts/$gate.sh" >>"$log_file" 2>&1
    component_code=$?
    if [ "$component_code" -ne 0 ]; then
        exit_code=1
    fi
done

cat "$log_file"
python3 "$repository_root/Scripts/write_result.py" \
    --gate verify \
    --command "Scripts/lint.sh; Scripts/conformance.sh; Scripts/build.sh; Scripts/test.sh; Scripts/platform-probes.sh; Scripts/metal-artifact-replay.sh" \
    --exit-code "$exit_code" \
    --components "lint,conformance,build,test,platform-probes,metal-artifact-replay" \
    --output "$result_file"
exit "$exit_code"
