# tests/lib/scenarios_smartsheet_and_traps.sh
# Layer 1 ATDD scenarios T-11..T-12c (Smartsheet edge cases, budgets, traps, and sentinels).

ensure_cached_smartsheet_lib() {
  local cached_lib="${WORK_ROOT}/cached-smartsheet-lib.sh"
  if [[ -s "${cached_lib}" ]]; then
    return 0
  fi
  python3 - "${EXTRACTED_DIR}/step-get-info.sh" "${cached_lib}" <<'PYEOF'
import re, sys

scr = open(sys.argv[1], encoding="utf-8").read()
m = re.search(r"cat\s+<<'LIB'\s*>\s*\"?\$\{SHARED_DIR\}/smartsheet-lib\.sh\"?\r?\n(.*?)\r?\nLIB(?:\r?\n|$)", scr, flags=re.DOTALL)
if m:
    open(sys.argv[2], "w", encoding="utf-8").write(m.group(1) + "\n")
PYEOF
}

scenario_t11_smartsheet_edge_cases_and_budgets() {
  begin_scenario "T-11: Given duplicate BundleID, missing BundleID, or malformed/missing column ID"

  # 1. Duplicate BundleID v4.21.30.rhel9-1 -> selects | last (row 4092, not 4091)
  setup_sandbox "t11_duplicate_bid"
  reset_driver_knobs
  local sha
  sha="$(seed_fbc_commit "v4.21" "candidate" "${GOLDEN_IMAGE_SHA}" "v4.21.30.rhel9-1" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "v4.21" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"
  run_step_get_info
  run_step_update_smartsheet
  assert_eq "T-11 (duplicate BundleID) exits 0" "0" "${UPDATE_SMARTSHEET_EXIT}"
  assert_result_eq "T-11 (duplicate BundleID) smartsheet-status" "smartsheet-status" "updated"
  assert_eq "T-11 (duplicate BundleID) updates last row 4092" "4092" "$(jq -r '.[0].id // empty' <<< "$(last_smartsheet_put)" 2>/dev/null || true)"

  # Save or extract real smartsheet-lib.sh for fast standalone unit subcases
  local cached_lib="${WORK_ROOT}/cached-smartsheet-lib.sh"
  if [[ -s "${SHARED_DIR}/smartsheet-lib.sh" ]]; then
    cp "${SHARED_DIR}/smartsheet-lib.sh" "${cached_lib}"
  else
    ensure_cached_smartsheet_lib
  fi

  # 2. Missing BundleID -> warn-row-not-found, zero PUTs (no fallback to 4099)
  setup_sandbox "t11_missing_bid"
  reset_driver_knobs
  [[ -f "${cached_lib}" ]] && cp "${cached_lib}" "${SHARED_DIR}/smartsheet-lib.sh"
  printf 'none' > "${TEKTON_RESULTS_DIR}/skip-reason"
  printf 'candidate' > "${TEKTON_RESULTS_DIR}/channel"
  printf 'v4.21.88.rhel9-1' > "${TEKTON_RESULTS_DIR}/hco-bundle-version"
  run_step_update_smartsheet
  assert_eq "T-11 (missing BundleID) exits 0" "0" "${UPDATE_SMARTSHEET_EXIT}"
  assert_result_eq "T-11 (missing BundleID) smartsheet-status" "smartsheet-status" "warn-row-not-found"
  assert_eq "T-11 (missing BundleID) zero PUTs" "0" "$(smartsheet_put_count)"

  # 3. Missing column & malformed non-numeric column ID -> warn-missing-column
  setup_sandbox "t11_missing_col"
  reset_driver_knobs
  [[ -f "${cached_lib}" ]] && cp "${cached_lib}" "${SHARED_DIR}/smartsheet-lib.sh"
  printf 'none' > "${TEKTON_RESULTS_DIR}/skip-reason"
  printf 'candidate' > "${TEKTON_RESULTS_DIR}/channel"
  printf 'v4.21.29.rhel9-9' > "${TEKTON_RESULTS_DIR}/hco-bundle-version"
  echo '{"data":[{"id":1001,"title":"Name"},{"id":"not-a-num","title":"BundleID"}]}' > "${SANDBOX}/fixture-smartsheet-columns.json"
  run_step_update_smartsheet
  assert_eq "T-11 (malformed/missing column) exits 0" "0" "${UPDATE_SMARTSHEET_EXIT}"
  assert_result_eq "T-11 (malformed/missing column) smartsheet-status" "smartsheet-status" "warn-missing-column"
  assert_eq "T-11 (malformed/missing column) zero PUTs" "0" "$(smartsheet_put_count)"

  # 4. Smartsheet HTTP 422 -> immediate fail-fast (1 curl call, zero retries, CR-M6)
  setup_sandbox "t11_http_422"
  reset_driver_knobs
  [[ -f "${cached_lib}" ]] && cp "${cached_lib}" "${SHARED_DIR}/smartsheet-lib.sh"
  printf 'none' > "${TEKTON_RESULTS_DIR}/skip-reason"
  printf 'candidate' > "${TEKTON_RESULTS_DIR}/channel"
  printf 'v4.21.29.rhel9-9' > "${TEKTON_RESULTS_DIR}/hco-bundle-version"
  MOCK_SMARTSHEET_COLUMNS_CODE="422" run_step_update_smartsheet
  assert_eq "T-11 (HTTP 422) exits 0" "0" "${UPDATE_SMARTSHEET_EXIT}"
  assert_result_eq "T-11 (HTTP 422) smartsheet-status=warn-api-error" "smartsheet-status" "warn-api-error"
  assert_eq "T-11 (HTTP 422) fails fast with 1 curl call" "1" "$(curl_call_count)"

  # 5. Smartsheet HTTP 429 -> retried 3x before warn-api-error (CR-M6)
  setup_sandbox "t11_http_429"
  reset_driver_knobs
  [[ -f "${cached_lib}" ]] && cp "${cached_lib}" "${SHARED_DIR}/smartsheet-lib.sh"
  printf 'none' > "${TEKTON_RESULTS_DIR}/skip-reason"
  printf 'candidate' > "${TEKTON_RESULTS_DIR}/channel"
  printf 'v4.21.29.rhel9-9' > "${TEKTON_RESULTS_DIR}/hco-bundle-version"
  SCENARIO_SMARTSHEET_BUDGET_SECS="15"
  MOCK_SMARTSHEET_COLUMNS_CODE="429" run_step_update_smartsheet
  assert_eq "T-11 (HTTP 429) exits 0" "0" "${UPDATE_SMARTSHEET_EXIT}"
  assert_result_eq "T-11 (HTTP 429) smartsheet-status=warn-api-error" "smartsheet-status" "warn-api-error"
  assert_eq "T-11 (HTTP 429) retries 3 curl calls" "3" "$(curl_call_count)"

  # 6. Absent optional FBC Stage Channel column -> PUT succeeds with 2 cells & updated status (CR-M6)
  setup_sandbox "t11_optional_chan_col_absent"
  reset_driver_knobs
  [[ -f "${cached_lib}" ]] && cp "${cached_lib}" "${SHARED_DIR}/smartsheet-lib.sh"
  printf 'none' > "${TEKTON_RESULTS_DIR}/skip-reason"
  printf 'candidate' > "${TEKTON_RESULTS_DIR}/channel"
  printf 'v4.21.29.rhel9-9' > "${TEKTON_RESULTS_DIR}/hco-bundle-version"
  cat > "${SANDBOX}/fixture-smartsheet-columns.json" <<'EOF'
{
  "data": [
    {"id": 1001, "title": "Name"},
    {"id": 1002, "title": "BundleID"},
    {"id": 1003, "title": "FBC Stage"},
    {"id": 1004, "title": "FBC Stage Run"}
  ]
}
EOF
  run_step_update_smartsheet
  assert_eq "T-11 (absent optional channel col) exits 0" "0" "${UPDATE_SMARTSHEET_EXIT}"
  assert_result_eq "T-11 (absent optional channel col) smartsheet-status=updated" "smartsheet-status" "updated"
  assert_eq "T-11 (absent optional channel col) executes 1 PUT" "1" "$(smartsheet_put_count)"
  assert_eq "T-11 (absent optional channel col) PUT has 2 cells" "2" "$(jq -r '.[0].cells | length' <<< "$(last_smartsheet_put)" 2>/dev/null || echo 0)"
  assert_not_contains "T-11 (absent optional channel col) zero ERROR lines" "ERROR:" "$(cat "${SANDBOX}/update-smartsheet.log")"

  # T-11b: SMARTSHEET_BUDGET_SECS=6 with 10s delay on first call -> curl exit 28 -> warn-api-error <=10s
  begin_scenario "T-11b: Given SMARTSHEET_BUDGET_SECS=6 and 10s first-call delay, curl exits 28 and aborts <=10s"
  setup_sandbox "t11b_budget_first_call"
  reset_driver_knobs
  [[ -f "${cached_lib}" ]] && cp "${cached_lib}" "${SHARED_DIR}/smartsheet-lib.sh"
  printf 'none' > "${TEKTON_RESULTS_DIR}/skip-reason"
  printf 'candidate' > "${TEKTON_RESULTS_DIR}/channel"
  printf 'v4.21.29.rhel9-9' > "${TEKTON_RESULTS_DIR}/hco-bundle-version"
  SCENARIO_SMARTSHEET_BUDGET_SECS="6"

  local t_start t_elapsed
  t_start=$(date +%s)
  MOCK_CURL_DELAY_COLUMNS="10" run_step_update_smartsheet
  t_elapsed=$(( $(date +%s) - t_start ))

  assert_eq "T-11b exits 0" "0" "${UPDATE_SMARTSHEET_EXIT}"
  assert_result_eq "T-11b smartsheet-status=warn-api-error" "smartsheet-status" "warn-api-error"
  if (( t_elapsed <= 10 )); then
    pass "T-11b elapsed <= 10s (${t_elapsed}s)"
  else
    fail "T-11b elapsed > 10s (${t_elapsed}s)"
  fi
  assert_not_contains "T-11b zero negative sleep errors" "sleep:" "$(cat "${SANDBOX}/update-smartsheet.log")"
  assert_contains "T-11b curl stub recorded exit 28" '"exit_code": 28' "$(cat "${SANDBOX}/curl-requests.jsonl")"

  # T-11c: SMARTSHEET_BUDGET_SECS=6 with GET /columns 0s, GET /sheet 3s, PUT 4s -> shared deadline aborts <=10s
  begin_scenario "T-11c: Given SMARTSHEET_BUDGET_SECS=6 with 0s/3s/4s delays across shared SMARTSHEET_DEADLINE"
  setup_sandbox "t11c_shared_deadline"
  reset_driver_knobs
  [[ -f "${cached_lib}" ]] && cp "${cached_lib}" "${SHARED_DIR}/smartsheet-lib.sh"
  printf 'none' > "${TEKTON_RESULTS_DIR}/skip-reason"
  printf 'candidate' > "${TEKTON_RESULTS_DIR}/channel"
  printf 'v4.21.29.rhel9-9' > "${TEKTON_RESULTS_DIR}/hco-bundle-version"
  SCENARIO_SMARTSHEET_BUDGET_SECS="6"

  t_start=$(date +%s)
  MOCK_CURL_DELAY_COLUMNS="0" MOCK_CURL_DELAY_SHEET="3" MOCK_CURL_DELAY_PUT="4" run_step_update_smartsheet
  t_elapsed=$(( $(date +%s) - t_start ))

  assert_eq "T-11c exits 0" "0" "${UPDATE_SMARTSHEET_EXIT}"
  assert_result_eq "T-11c smartsheet-status=warn-api-error" "smartsheet-status" "warn-api-error"
  if (( t_elapsed <= 10 )); then
    pass "T-11c elapsed <= 10s (${t_elapsed}s)"
  else
    fail "T-11c elapsed > 10s (${t_elapsed}s)"
  fi
  assert_not_contains "T-11c zero negative sleep errors" "sleep:" "$(cat "${SANDBOX}/update-smartsheet.log")"
}

scenario_t12_traps_sentinels_and_malformed_200() {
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
      export SHARED_DIR="${SHARED_DIR}"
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
    export SHARED_DIR="${SHARED_DIR}"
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

  # T-12b: step-update-smartsheet trap warn-unexpected, kill -9 sentinel, missing-secret, invalid-input, step budget=12
  begin_scenario "T-12b: Given step-update-smartsheet abort, SIGKILL sentinel, missing secret, invalid input, & budget=12"

  ensure_cached_smartsheet_lib
  local cached_lib="${WORK_ROOT}/cached-smartsheet-lib.sh"

  # 1. Uncaught command abort after skip guard -> exits 0 + warn-unexpected
  setup_sandbox "t12b_trap_abort"
  reset_driver_knobs
  printf 'none' > "${TEKTON_RESULTS_DIR}/skip-reason"
  printf 'candidate' > "${TEKTON_RESULTS_DIR}/channel"
  printf 'v4.21.29.rhel9-9' > "${TEKTON_RESULTS_DIR}/hco-bundle-version"
  printf 'not-applicable' > "${TEKTON_RESULTS_DIR}/smartsheet-status"
  printf 'false\n' > "${SHARED_DIR}/smartsheet-lib.sh"
  run_step_update_smartsheet
  assert_eq "T-12b (trap abort) exits 0" "0" "${UPDATE_SMARTSHEET_EXIT}"
  assert_result_eq "T-12b (trap abort) smartsheet-status" "smartsheet-status" "warn-unexpected"

  # 2. SIGKILL (kill -9 $$) after skip guard -> killed non-zero, sentinel preserves warn-unexpected
  setup_sandbox "t12b_sigkill_sentinel"
  reset_driver_knobs
  printf 'none' > "${TEKTON_RESULTS_DIR}/skip-reason"
  printf 'candidate' > "${TEKTON_RESULTS_DIR}/channel"
  printf 'v4.21.29.rhel9-9' > "${TEKTON_RESULTS_DIR}/hco-bundle-version"
  printf 'not-applicable' > "${TEKTON_RESULTS_DIR}/smartsheet-status"
  printf 'kill -9 $$\n' > "${SHARED_DIR}/smartsheet-lib.sh"
  run_step_update_smartsheet
  assert_ne "T-12b (SIGKILL) process killed non-zero" "0" "${UPDATE_SMARTSHEET_EXIT}"
  assert_result_eq "T-12b (SIGKILL) post-guard sentinel holds warn-unexpected" "smartsheet-status" "warn-unexpected"

  # 3. Missing secret -> warn-missing-secret, 0 curl calls
  setup_sandbox "t12b_missing_secret"
  reset_driver_knobs
  UNSET_SMARTSHEET_SECRET="1"
  [[ -f "${cached_lib}" ]] && cp "${cached_lib}" "${SHARED_DIR}/smartsheet-lib.sh"
  printf 'none' > "${TEKTON_RESULTS_DIR}/skip-reason"
  printf 'candidate' > "${TEKTON_RESULTS_DIR}/channel"
  printf 'v4.21.29.rhel9-9' > "${TEKTON_RESULTS_DIR}/hco-bundle-version"
  run_step_update_smartsheet
  assert_eq "T-12b (missing secret) exits 0" "0" "${UPDATE_SMARTSHEET_EXIT}"
  assert_result_eq "T-12b (missing secret) smartsheet-status" "smartsheet-status" "warn-missing-secret"
  assert_eq "T-12b (missing secret) zero curl calls" "0" "$(curl_call_count)"

  # 4. Invalid channel / hco-bundle-version -> warn-invalid-input, 0 curl calls
  setup_sandbox "t12b_invalid_input"
  reset_driver_knobs
  [[ -f "${cached_lib}" ]] && cp "${cached_lib}" "${SHARED_DIR}/smartsheet-lib.sh"
  printf 'none' > "${TEKTON_RESULTS_DIR}/skip-reason"
  printf 'invalid-chan' > "${TEKTON_RESULTS_DIR}/channel"
  printf 'not-a-version' > "${TEKTON_RESULTS_DIR}/hco-bundle-version"
  run_step_update_smartsheet
  assert_eq "T-12b (invalid input) exits 0" "0" "${UPDATE_SMARTSHEET_EXIT}"
  assert_result_eq "T-12b (invalid input) smartsheet-status" "smartsheet-status" "warn-invalid-input"
  assert_eq "T-12b (invalid input) zero curl calls" "0" "$(curl_call_count)"

  # 5. SMARTSHEET_STEP_BUDGET_SECS=12 -> warn-timeout-budget, 0 curl calls
  setup_sandbox "t12b_step_budget_12"
  reset_driver_knobs
  SCENARIO_SMARTSHEET_STEP_BUDGET_SECS="12"
  [[ -f "${cached_lib}" ]] && cp "${cached_lib}" "${SHARED_DIR}/smartsheet-lib.sh"
  printf 'none' > "${TEKTON_RESULTS_DIR}/skip-reason"
  printf 'candidate' > "${TEKTON_RESULTS_DIR}/channel"
  printf 'v4.21.29.rhel9-9' > "${TEKTON_RESULTS_DIR}/hco-bundle-version"
  run_step_update_smartsheet
  assert_eq "T-12b (SMARTSHEET_STEP_BUDGET_SECS=12) exits 0" "0" "${UPDATE_SMARTSHEET_EXIT}"
  assert_result_eq "T-12b (budget=12) smartsheet-status" "smartsheet-status" "warn-timeout-budget"
  assert_eq "T-12b (budget=12) zero curl calls" "0" "$(curl_call_count)"

  # 6. Static single-writer check on smartsheet-status across get-info, smartsheet-lib, and update-smartsheet
  local sw_out=""
  if sw_out=$(python3 - "${EXTRACTED_DIR}/step-get-info.sh" "${EXTRACTED_DIR}/step-update-smartsheet.sh" "${cached_lib}" <<'PYEOF'
import os, re, sys

gi = open(sys.argv[1], encoding="utf-8").read()
us = open(sys.argv[2], encoding="utf-8").read()
lib = open(sys.argv[3], encoding="utf-8").read() if os.path.isfile(sys.argv[3]) else ""

def count_writes(txt):
    # Matches write_result smartsheet-status ... or > .../smartsheet-status
    lines = [l.strip() for l in txt.splitlines() if not l.strip().startswith("#")]
    hits = [
        l for l in lines
        if re.search(r'write_result\s+["\']?smartsheet-status["\']?', l)
        or re.search(r'>\s*["\']?[^"\']*smartsheet-status["\']?', l)
    ]
    return hits

errs = []
if not lib:
    errs.append("smartsheet-lib.sh not generated")
elif count_writes(lib):
    errs.append(f"smartsheet-lib.sh must not write smartsheet-status directly: {count_writes(lib)}")

# Strip heredoc LIB from get-info before counting caller writes
gi_no_lib = re.sub(r"cat\s+<<'LIB'.*?^LIB$", "", gi, flags=re.DOTALL | re.MULTILINE)
gi_hits = count_writes(gi_no_lib)
if len(gi_hits) not in (1, 2):
    errs.append(f"step-get-info expected 1..2 smartsheet-status writes (init + execution_summary), found {len(gi_hits)}")

us_hits = count_writes(us)
if len(us_hits) != 2:
    errs.append(f"step-update-smartsheet expected 2 smartsheet-status writes (sentinel + execution_summary), found {len(us_hits)}")

if errs:
    print("; ".join(errs))
    sys.exit(1)
PYEOF
  ); then
    pass "T-12b single-writer smartsheet-status contract verified"
  else
    fail "T-12b single-writer check: ${sw_out}"
  fi

  # T-12c: ManagedPipelineProcessed=False with HTTP 200 non-JSON /columns body -> warn-unexpected
  begin_scenario "T-12c: Given ManagedPipelineProcessed=False and HTTP 200 non-JSON /columns body, caller pre-call warn-unexpected holds"
  setup_sandbox "t12c_malformed_200"
  reset_driver_knobs
  sha="$(seed_fbc_commit "v4.21" "candidate" "${GOLDEN_IMAGE_SHA}" "v4.21.29.rhel9-9" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "v4.21" "False" "" "empty" "timeout_attempts" "Failed"

  MOCK_SMARTSHEET_COLUMNS_RAW_BODY="<html>502 Bad Gateway disguised as 200</html>" run_step_get_info
  assert_eq "T-12c exits 1" "1" "${GET_INFO_EXIT}"
  assert_result_eq "T-12c smartsheet-status=warn-unexpected (not stale not-applicable)" "smartsheet-status" "warn-unexpected"
  assert_contains "T-12c logs WARN" "WARN:" "$(cat "${SANDBOX}/get-info.log")"
  assert_eq "T-12c zero Smartsheet PUTs" "0" "$(smartsheet_put_count)"
  assert_contains "T-12c preserves managed failure error-summary" "PipelineRunTimeout" "$(read_result_file "error-summary")"
}
