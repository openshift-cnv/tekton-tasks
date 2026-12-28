# tests/lib/scenarios_traps.sh
# Layer 1 ATDD scenario T-12 (traps, pure-ASCII <600B warn-flood tail, and mid-helper yq failure).

scenario_t12_traps_and_warn_flood() {
  begin_scenario "T-12: Given uncaught top-level/helper crash, >600B warn-flood + error, or mid-helper yq failure #5"

  # 1 & 2. Uncaught top-level and helper failures with FINAL_EXIT_CODE="" and DEBUG=true (CR-M5)
  local crash_mode
  for crash_mode in "top_level" "helper_fn"; do
    setup_sandbox "t12_${crash_mode}"
    extract_step_functions_and_traps "${EXTRACTED_DIR}/step-get-info.sh" "${SANDBOX}/funcs.sh" "${SANDBOX}/traps.sh"
    local rc=0
    set +e
    (
      export TEKTON_RESULTS_DIR="${TEKTON_RESULTS_DIR}"
      SCRIPT_START=$(date +%s)
      STEP_DEADLINE=$(( SCRIPT_START + 510 ))
      ACTION_LOG=()
      WARN_LOG=()
      ERROR_LOG=()
      FINAL_EXIT_CODE=""
      ASKPASS_SCRIPT=""
      gitfbcdir=""
      gitpayloaddir=""
      DEBUG="true"
      source "${SANDBOX}/funcs.sh"
      if ! declare -F execution_summary >/dev/null 2>&1; then
        exit 0
      fi
      write_result "error-summary" ""
      source "${SANDBOX}/traps.sh"
      set -x
      set -eo pipefail
      if [[ "${crash_mode}" == "top_level" ]]; then
        false
      else
        inner_boom() { false; }
        inner_boom
      fi
    ) > "${SANDBOX}/crash.log" 2>&1
    rc=$?
    set -e
    assert_ne "T-12 (${crash_mode}, DEBUG=true) exits non-zero" "0" "${rc}"
    assert_ascii_tail_has_error "T-12 (${crash_mode}) pure-ASCII === ERRORS tail in last 1500B" "${SANDBOX}/crash.log"
    assert_result_nonempty_under_200 "T-12 (${crash_mode}) uncaught crash populates error-summary" "error-summary"
    if [[ "${crash_mode}" == "helper_fn" ]]; then
      assert_matches "T-12 (helper_fn) error-summary starts with Uncaught failure (exit=" '^Uncaught failure \(exit=' "$(read_result_file "error-summary")"
    else
      assert_matches "T-12 (top_level) error-summary starts with Uncaught ... failure (exit=" '^Uncaught (command )?failure \(exit=' "$(read_result_file "error-summary")"
    fi
  done

  # 2b. >600B WARN_LOG flood (12 warnings of ~70 chars) + 1 critical-tail-error -> <600B ASCII tail keeps ERRORS intact (CR-H3, CR-M6)
  setup_sandbox "t12_warn_flood_error"
  extract_step_functions_and_traps "${EXTRACTED_DIR}/step-get-info.sh" "${SANDBOX}/funcs.sh" "${SANDBOX}/traps.sh"
  local wf_rc=0
  set +e
  (
    export TEKTON_RESULTS_DIR="${TEKTON_RESULTS_DIR}"
    SCRIPT_START=$(date +%s)
    STEP_DEADLINE=$(( SCRIPT_START + 510 ))
    ACTION_LOG=()
    WARN_LOG=()
    ERROR_LOG=()
    FINAL_EXIT_CODE=""
    ASKPASS_SCRIPT=""
    gitfbcdir=""
    gitpayloaddir=""
    source "${SANDBOX}/funcs.sh"
    source "${SANDBOX}/traps.sh"
    set -eo pipefail
    for w_i in $(seq 1 12); do
      record_warn "$(printf 'warning-flood-entry-%02d-padding-abcdefghijklmnopqrstuvwxyz-0123456789' "${w_i}")"
    done
    record_error "critical-tail-error"
    exit 1
  ) > "${SANDBOX}/warn-flood.log" 2>&1
  wf_rc=$?
  set -e
  assert_eq "T-12 (>600B warn-flood + error) exits 1" "1" "${wf_rc}"
  assert_ascii_tail_has_error "T-12 (>600B warn-flood) <600B pure-ASCII tail preserves === ERRORS" "${SANDBOX}/warn-flood.log"
  local wf_tail
  wf_tail=$(python3 -c 'import sys; raw=open(sys.argv[1],"rb").read()[-1500:]; idx=raw.find(b"=== WARNINGS"); print(raw[idx:].decode("ascii","replace") if idx>=0 else "")' "${SANDBOX}/warn-flood.log")
  assert_contains "T-12 (>600B warn-flood) tail preserves === ERRORS (exit=1) ===" "=== ERRORS (exit=1) ===" "${wf_tail}"
  assert_contains "T-12 (>600B warn-flood) tail preserves critical-tail-error" "critical-tail-error" "${wf_tail}"
  assert_contains "T-12 (>600B warn-flood) truncates warnings first" "more warnings" "${wf_tail}"

  # 3. Mid-helper failure in write_payload_yaml (yq fails on call #5) -> exits non-zero, 0 new commits
  setup_sandbox "t12_mid_yq_fail"
  reset_driver_knobs
  SCENARIO_DEBUG="true"
  local sha init_payload_head after_payload_head
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"
  init_payload_head="$("${REAL_GIT}" -C "${BARE_PAYLOAD_REPO}" rev-parse main)"

  YQ_FAIL_ON_PAYLOAD_CALL="5" run_step_get_info
  after_payload_head="$("${REAL_GIT}" -C "${BARE_PAYLOAD_REPO}" rev-parse main)"

  assert_ne "T-12 mid-helper yq failure #5 exits non-zero" "0" "${GET_INFO_EXIT}"
  assert_eq "T-12 mid-helper yq failure creates 0 payload commits" "${init_payload_head}" "${after_payload_head}"
  assert_ascii_tail_has_error "T-12 mid-helper failure pure-ASCII === ERRORS tail" "${SANDBOX}/get-info.log"
}
