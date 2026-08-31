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
    python3 "$repository_root/Tools/post_ph12_d83_core_residency_optimization_check.py" conformance >>"$log_file" 2>&1 || exit_code=$?
python3 -m unittest discover \
    -s "$repository_root/Tools/Tests" \
    -p "test_post_ph12_d83_core_residency_optimization_check.py" \
    >>"$log_file" 2>&1 || exit_code=$?
python3 -m unittest discover \
    -s "$repository_root/Tools/Tests" \
    -p "test_validate_isolated_swift_test_xunit.py" \
    >>"$log_file" 2>&1 || exit_code=$?
python3 -m unittest \
    Tools.Tests.test_post_ph12_direct_presentation_check.PostPH12DirectPresentationCheckTests.test_current_requirement_traceability_is_exact \
    Tools.Tests.test_post_ph12_direct_presentation_check.PostPH12DirectPresentationCheckTests.test_missing_verification_fails_closed \
    Tools.Tests.test_post_ph12_pa04_core_workload_admission_check.PostPH12PA04CoreWorkloadAdmissionCheckTests.test_missing_traceability_fails_closed \
    Tools.Tests.test_post_ph12_pa04_core_workload_admission_check.PostPH12PA04CoreWorkloadAdmissionCheckTests.test_refusal_substitution_fails_closed \
    Tools.Tests.test_post_ph12_pa04_core_workload_admission_check.PostPH12PA04CoreWorkloadAdmissionCheckTests.test_historical_projection_substitution_fails_closed \
    Tools.Tests.test_post_ph12_pa04_core_residency_check.PostPH12PA04CoreResidencyCheckTests.test_missing_traceability_fails_closed \
    Tools.Tests.test_post_ph12_pa04_core_residency_check.PostPH12PA04CoreResidencyCheckTests.test_refusal_substitution_fails_closed \
    Tools.Tests.test_post_ph12_pa04_core_combined_check.PostPH12PA04CoreCombinedCheckTests.test_missing_traceability_fails_closed \
    Tools.Tests.test_post_ph12_pa04_core_combined_check.PostPH12PA04CoreCombinedCheckTests.test_source_union_substitution_fails_closed \
    Tools.Tests.test_post_ph12_pa04_interaction_check.PostPH12PA04InteractionCheckTests.test_missing_verification_fails_closed \
    Tools.Tests.test_post_ph12_pa04_interaction_check.PostPH12PA04InteractionCheckTests.test_refusal_registry_is_payload_free_and_exact \
    >>"$log_file" 2>&1 || exit_code=$?

cat "$log_file"
python3 "$repository_root/Scripts/write_result.py" \
    --gate conformance \
    --command "D83 Core residency-optimization conformance with exact PA04 base replay and applicable fail-closed checker self-tests" \
    --exit-code "$exit_code" \
    --output "$result_file"
exit "$exit_code"
