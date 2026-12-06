#!/usr/bin/env bash
# tests/test_fbc_post_release.sh
# @ai-rules:
# 1. [Architecture]: Offline 4-layer ATDD suite for fbc/fbc-post-release.yaml (VMER-2552).
#    Layer 1: Business scenarios T-1..T-14 (tests/lib/scenarios_*.sh)
#    Layer 2: Domain DSL assertions & golden payload (tests/lib/assertions.sh, golden_payload.sh)
#    Layer 3: Offline sandbox & PATH stubs kubectl/curl/git/yq (tests/lib/stubs.sh, fixtures.sh, driver.sh)
#    Layer 4: Runtime YAML script/function extraction (tests/lib/extractor.sh)
# 2. [Constraint]: Non-aborting runner -- every SUT step executes in an isolated subshell so
#    RED baseline runs execute all T-1..T-14 scenarios and report total pass/fail counts.
# 3. [Constraint]: 100% offline -- GIT_CONFIG_GLOBAL rewrites remotes to local bare git repos
#    and the git PATH wrapper blocks any unmapped network URL.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PIPELINE_FILE="${REPO_ROOT}/fbc/fbc-post-release.yaml"
LIB_DIR="${REPO_ROOT}/tests/lib"

if [[ ! -f "${PIPELINE_FILE}" ]]; then
  echo "FAIL: SUT pipeline not found: ${PIPELINE_FILE}"
  exit 1
fi

WORK_ROOT="$(mktemp -d)"
EXTRACTED_DIR="${WORK_ROOT}/extracted"
cleanup_work_root() {
  rm -rf "${WORK_ROOT}"
}
trap cleanup_work_root EXIT

# Source modular 4-layer ATDD libraries
# shellcheck source=tests/lib/golden_payload.sh
source "${LIB_DIR}/golden_payload.sh"
# shellcheck source=tests/lib/assertions.sh
source "${LIB_DIR}/assertions.sh"
# shellcheck source=tests/lib/extractor.sh
source "${LIB_DIR}/extractor.sh"
# shellcheck source=tests/lib/fixtures.sh
source "${LIB_DIR}/fixtures.sh"
# shellcheck source=tests/lib/stubs.sh
source "${LIB_DIR}/stubs.sh"
# shellcheck source=tests/lib/driver.sh
source "${LIB_DIR}/driver.sh"
# shellcheck source=tests/lib/scenarios_acceptance.sh
source "${LIB_DIR}/scenarios_acceptance.sh"
# shellcheck source=tests/lib/scenarios_resilience.sh
source "${LIB_DIR}/scenarios_resilience.sh"
# shellcheck source=tests/lib/scenarios_smartsheet_and_traps.sh
source "${LIB_DIR}/scenarios_smartsheet_and_traps.sh"
# shellcheck source=tests/lib/scenarios_static_and_fallbacks.sh
source "${LIB_DIR}/scenarios_static_and_fallbacks.sh"

# Layer 4: Extract live step scripts from fbc/fbc-post-release.yaml
extract_fbc_pipeline_artifacts "${PIPELINE_FILE}" "${EXTRACTED_DIR}"

# Layer 1: Execute all executable specifications T-1..T-14
scenario_t1_valid_stage_and_allowlist
scenario_t2_valid_production_channels
scenario_t3_and_t3b_all_dummy_skip
scenario_t4_metadata_and_input_validation
scenario_t5_managed_failures_and_subcases
scenario_t6_managed_failed_with_dummy
scenario_t7_and_t7b_versions_and_golden_parity
scenario_t8_idempotent_production_rerun
scenario_t9_push_race_retries_and_headroom
scenario_t10_and_t10b_secret_hygiene_and_askpass
scenario_t11_smartsheet_edge_cases_and_budgets
scenario_t12_traps_sentinels_and_malformed_200
scenario_t13_static_ci_and_sibling_suites
scenario_t14_strenv_and_slack_fallbacks

echo "--- ${PASS_COUNT} passed, ${FAIL_COUNT} failed ---"
[[ "${FAIL_COUNT}" -eq 0 ]]
