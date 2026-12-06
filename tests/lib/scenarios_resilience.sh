# tests/lib/scenarios_resilience.sh
# Layer 1 ATDD scenarios T-7..T-10b (incl. T-7b, T-9e, T-10b).

scenario_t7_and_t7b_versions_and_golden_parity() {
  begin_scenario "T-7: Given 7 valid version shapes, 3 invalid shapes, 4 valid vs 2 invalid channels, and index_image scalar vs map"

  # 7 valid shapes: cnv_ver|bundle_ver|channel|exp_dir_ver|exp_rhel|exp_first|exp_bid
  local specs=(
    "v4.12|v4.12.39-9|stable|v4-12|null|false|v4.12.39-9"
    "v4.20|v4.20.8-rhel9.47|stable|v4-20|rhel9|false|v4.20.8.rhel9-47"
    "v5.0|v5.0.0.rhel9-119|stable|v5-0|rhel9|true|v5.0.0.rhel9-119"
    "v4.20|v4.99.0-12|dev-preview|v4-99|null|true|v4.99.0-12"
    "v4.20|v4.99.0-rhel9.2559|dev-preview|v4-99|rhel9|true|v4.99.0.rhel9-2559"
    "v5.0|v5.99.0.rhel10-3|nightly|v5-99|rhel10|true|v5.99.0.rhel10-3"
    "v5.0|v5.0.0-1|candidate|v5-0|null|true|v5.0.0-1"
  )

  local entry cnv_v b_ver ch exp_dir exp_rhel exp_first exp_bid sha rel_path p_yaml
  for entry in "${specs[@]}"; do
    IFS='|' read -r cnv_v b_ver ch exp_dir exp_rhel exp_first exp_bid <<< "${entry}"
    setup_sandbox "t7_valid_${b_ver//[^A-Za-z0-9]/_}"
    reset_driver_knobs
    SCENARIO_CNV_VERSION="${cnv_v}"
    SCENARIO_ENVIRONMENT="stage"
    sha="$(seed_fbc_commit "${cnv_v}" "${ch}" "${GOLDEN_IMAGE_SHA}" "${b_ver}" "${GOLDEN_BUNDLE_URL}")"
    write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
    write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${cnv_v}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

    run_step_get_info
    assert_eq "T-7 (${b_ver}) exits 0" "0" "${GET_INFO_EXIT}"

    rel_path="${exp_dir}/lanes/${ch}/stage/payload.yaml"
    p_yaml="$(read_pushed_payload "${rel_path}")"
    if [[ -n "${p_yaml}" ]]; then
      assert_eq "T-7 (${b_ver}) from_index uses cnv_version_raw" "registry-proxy.engineering.redhat.com/rh-osbs/iib-pub-pending:${cnv_v}" "$(yq -r '.from_index' <<< "${p_yaml}")"
      assert_eq "T-7 (${b_ver}) version=${exp_dir}" "${exp_dir}" "$(yq -r '.version' <<< "${p_yaml}")"
      assert_eq "T-7 (${b_ver}) rhelVersion=${exp_rhel}" "${exp_rhel}" "$(yq -r '.rhelVersion' <<< "${p_yaml}")"
      assert_eq "T-7 (${b_ver}) firstRelease=${exp_first}" "${exp_first}" "$(yq -r '.firstRelease' <<< "${p_yaml}")"
      assert_eq "T-7 (${b_ver}) firstRelease is YAML bool" "!!bool" "$(yq -r '.firstRelease | type' <<< "${p_yaml}")"
    else
      fail "T-7 (${b_ver}) missing payload at ${rel_path}"
    fi

    if [[ -f "${SHARED_DIR}/smartsheet-lib.sh" ]]; then
      local norm_bid=""
      norm_bid="$(bash -c 'source "$1" && smartsheet_normalize_bundle_id "$2"' _ "${SHARED_DIR}/smartsheet-lib.sh" "${b_ver}" 2>/dev/null || true)"
      assert_eq "T-7 (${b_ver}) BundleID=${exp_bid}" "${exp_bid}" "${norm_bid}"
    else
      fail "T-7 (${b_ver}) smartsheet-lib.sh missing in SHARED_DIR"
    fi
  done

  # 3 invalid version shapes (non-all-dummy) with guard-specific error-summary assertions
  local bad_ver exp_ver_sub
  for bad_ver in "dummy" "v4.20" "v4.20.8.rhel9.47"; do
    setup_sandbox "t7_badver_${bad_ver//[^A-Za-z0-9]/_}"
    reset_driver_knobs
    sha="$(seed_fbc_commit "v4.20" "stable" "${GOLDEN_IMAGE_SHA}" "${bad_ver}" "${GOLDEN_BUNDLE_URL}")"
    SCENARIO_CNV_VERSION="v4.20"
    write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
    write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "v4.20" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"
    run_step_get_info
    assert_eq "T-7 invalid version (${bad_ver}) exits 1" "1" "${GET_INFO_EXIT}"
    assert_result_nonempty_under_200 "T-7 invalid version (${bad_ver}) error-summary" "error-summary"
    exp_ver_sub="hco-bundle-version"
    [[ "${bad_ver}" == "dummy" ]] && exp_ver_sub="dummy"
    assert_contains "T-7 invalid version (${bad_ver}) error-summary mentions ${exp_ver_sub}" "${exp_ver_sub}" "$(read_result_file "error-summary")"
  done

  # 2 invalid channels
  local bad_ch
  for bad_ch in "fast" "beta"; do
    setup_sandbox "t7_badch_${bad_ch}"
    reset_driver_knobs
    sha="$(seed_fbc_commit "v4.21" "${bad_ch}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
    write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
    write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "v4.21" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"
    run_step_get_info
    assert_eq "T-7 invalid channel (${bad_ch}) exits 1" "1" "${GET_INFO_EXIT}"
    assert_result_nonempty_under_200 "T-7 invalid channel (${bad_ch}) error-summary" "error-summary"
    assert_contains "T-7 invalid channel (${bad_ch}) error-summary mentions channel" "channel" "$(read_result_file "error-summary")"
  done

  # Scalar components[0].index_image fallback (absent keyed, empty-string keyed) vs non-scalar 1-key map, 1-item array, & multi-line map (CR-M3)
  setup_sandbox "t7_comp_fallback_idx"
  reset_driver_knobs
  sha="$(seed_fbc_commit "v4.21" "candidate" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "v4.21" "True" "quay.io/fallback/idx:v4.21" "component_fallback"
  run_step_get_info
  assert_eq "T-7 components[0].index_image fallback exits 0" "0" "${GET_INFO_EXIT}"
  assert_eq "T-7 components[0].index_image recorded" "quay.io/fallback/idx:v4.21" "$(yq -r '.index_image' <<< "$(read_pushed_payload "v4-21/lanes/candidate/stage/payload.yaml")" 2>/dev/null || true)"

  setup_sandbox "t7_keyed_empty_comp_fallback"
  reset_driver_knobs
  sha="$(seed_fbc_commit "v4.21" "candidate" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "v4.21" "True" "quay.io/fallback-empty/idx:v4.21" "keyed_empty_with_comp_fallback"
  run_step_get_info
  assert_not_contains "T-7 keyed='' does not fail index_image gate" "index_image" "$(read_result_file "error-summary")"
  assert_eq "T-7 keyed='' falls back to components[0].index_image (exit 0)" "0" "${GET_INFO_EXIT}"
  assert_eq "T-7 keyed='' fallback recorded" "quay.io/fallback-empty/idx:v4.21" "$(yq -r '.index_image' <<< "$(read_pushed_payload "v4-21/lanes/candidate/stage/payload.yaml")" 2>/dev/null || true)"

  # Type-safe jq index_image fallback when .index_image is a scalar string or flat object (CR2-M1)
  setup_sandbox "t7_scalar_parent_comp_fallback"
  reset_driver_knobs
  sha="$(seed_fbc_commit "v4.21" "candidate" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "v4.21" "True" "quay.io/fallback-scalar/idx:v4.21" "scalar_parent_with_comp_fallback"
  run_step_get_info
  assert_eq "T-7 scalar .index_image parent falls back to components[0] (exit 0)" "0" "${GET_INFO_EXIT}"
  assert_eq "T-7 scalar .index_image parent fallback recorded" "quay.io/fallback-scalar/idx:v4.21" "$(yq -r '.index_image' <<< "$(read_pushed_payload "v4-21/lanes/candidate/stage/payload.yaml")" 2>/dev/null || true)"

  setup_sandbox "t7_flat_object_idx"
  reset_driver_knobs
  sha="$(seed_fbc_commit "v4.21" "candidate" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "v4.21" "True" "quay.io/flat/idx:v4.21" "flat_object"
  run_step_get_info
  assert_eq "T-7 flat .index_image.index_image object succeeds (exit 0)" "0" "${GET_INFO_EXIT}"
  assert_eq "T-7 flat .index_image.index_image recorded" "quay.io/flat/idx:v4.21" "$(yq -r '.index_image' <<< "$(read_pushed_payload "v4-21/lanes/candidate/stage/payload.yaml")" 2>/dev/null || true)"

  # Live cnv-fbc@{stage,production} schemaless OCI tag & @sha256 hco-bundle-url acceptance (CR2-H1)
  local live_oci_tag_url="quay.io/openshift-virtualization/konflux-builds/v4-21/hco-bundle-registry-rhel9:v4.21.29.rhel9-9"
  setup_sandbox "t7_oci_tag_bundle_url"
  reset_driver_knobs
  sha="$(seed_fbc_commit "v4.21" "candidate" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${live_oci_tag_url}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "v4.21" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"
  run_step_get_info
  assert_eq "T-7 schemaless OCI tag hco-bundle-url exits 0" "0" "${GET_INFO_EXIT}"
  assert_eq "T-7 schemaless OCI tag hco-bundle-url recorded verbatim" "${live_oci_tag_url}" "$(yq -r '.hco_bundle_url' <<< "$(read_pushed_payload "v4-21/lanes/candidate/stage/payload.yaml")" 2>/dev/null || true)"

  local live_oci_sha_url="quay.io/openshift-virtualization/konflux-builds/v4-21/hco-bundle-registry-rhel9@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  setup_sandbox "t7_oci_sha_bundle_url"
  reset_driver_knobs
  sha="$(seed_fbc_commit "v4.21" "candidate" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${live_oci_sha_url}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "v4.21" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"
  run_step_get_info
  assert_eq "T-7 schemaless OCI @sha256 hco-bundle-url exits 0" "0" "${GET_INFO_EXIT}"
  assert_eq "T-7 schemaless OCI @sha256 hco-bundle-url recorded verbatim" "${live_oci_sha_url}" "$(yq -r '.hco_bundle_url' <<< "$(read_pushed_payload "v4-21/lanes/candidate/stage/payload.yaml")" 2>/dev/null || true)"

  local bad_idx_mode
  for bad_idx_mode in "single_key_map" "single_item_array" "nested_map"; do
    setup_sandbox "t7_${bad_idx_mode}_idx"
    reset_driver_knobs
    sha="$(seed_fbc_commit "v4.21" "candidate" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
    write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
    write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "v4.21" "True" "" "${bad_idx_mode}"
    run_step_get_info
    assert_eq "T-7 (${bad_idx_mode}) non-string index_image rejected (exit 1)" "1" "${GET_INFO_EXIT}"
    assert_result_nonempty_under_200 "T-7 (${bad_idx_mode}) index_image error-summary" "error-summary"
    assert_contains "T-7 (${bad_idx_mode}) error-summary mentions index_image" "index_image" "$(read_result_file "error-summary")"
  done

  # T-7b: Static golden payload byte-for-byte parity (diff -u)
  begin_scenario "T-7b: Given static golden v4.21.29.rhel9-9 baseline fixture, diff -u byte-parity passes"
  setup_sandbox "t7b_golden_parity"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  run_step_get_info
  golden_payload_v4_21 > "${SANDBOX}/expected-golden.yaml"
  read_pushed_payload "v4-21/lanes/candidate/stage/payload.yaml" > "${SANDBOX}/actual-golden.yaml"

  if [[ "${GET_INFO_EXIT}" -eq 0 && -s "${SANDBOX}/actual-golden.yaml" ]] && diff -u "${SANDBOX}/expected-golden.yaml" "${SANDBOX}/actual-golden.yaml" > "${SANDBOX}/golden.diff" 2>&1; then
    pass "T-7b byte-for-byte diff -u against golden_payload_v4_21"
  else
    fail "T-7b golden payload mismatch (exit=${GET_INFO_EXIT})"
  fi
}

scenario_t8_idempotent_production_rerun() {
  begin_scenario "T-8: Given production rerun with zero git diff, push skips with WARN and Smartsheet still heals"

  setup_sandbox "t8_idempotent_rerun"
  reset_driver_knobs
  SCENARIO_CNV_VERSION="v5.0"
  SCENARIO_ENVIRONMENT="production"
  local sha
  sha="$(seed_fbc_commit "v5.0" "stable" "${GOLDEN_IMAGE_SHA}" "v5.0.0.rhel9-119" "https://example.com/b1")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "cnv-fbc-v5-0-prod" "cnv-fbc-v5-0" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "v5.0" "True" "quay.io/redhat/idx:v5.0" "keyed"

  # Run 1 seeds payload.yaml in BARE_PAYLOAD_REPO
  run_step_get_info
  local sha_after_first
  sha_after_first="$("${REAL_GIT}" -C "${BARE_PAYLOAD_REPO}" rev-parse main)"

  # Reset results & request logs for rerun against identical BARE_PAYLOAD_REPO
  rm -rf "${TEKTON_RESULTS_DIR}" "${SHARED_DIR}"
  mkdir -p "${TEKTON_RESULTS_DIR}" "${SHARED_DIR}"
  : > "${SANDBOX}/smartsheet-puts.jsonl"
  : > "${SANDBOX}/git-ops.log"

  run_step_get_info
  run_step_update_smartsheet
  local sha_after_second
  sha_after_second="$("${REAL_GIT}" -C "${BARE_PAYLOAD_REPO}" rev-parse main)"

  assert_eq "T-8 rerun get-info exits 0" "0" "${GET_INFO_EXIT}"
  assert_eq "T-8 rerun update-smartsheet exits 0" "0" "${UPDATE_SMARTSHEET_EXIT}"
  assert_contains "T-8 logs Payload already up to date" "Payload already up to date" "$(cat "${SANDBOX}/get-info.log")"
  assert_contains "T-8 logs === WARNINGS" "=== WARNINGS" "$(cat "${SANDBOX}/get-info.log")"
  assert_eq "T-8 zero new git commits on rerun" "${sha_after_first}" "${sha_after_second}"
  assert_result_eq "T-8 preserves hco-bundle-version" "hco-bundle-version" "v5.0.0.rhel9-119"
  assert_result_eq "T-8 Smartsheet heals to updated" "smartsheet-status" "updated"
  assert_eq "T-8 Smartsheet PUT executed" "1" "$(smartsheet_put_count)"
}

scenario_t9_push_race_retries_and_headroom() {
  begin_scenario "T-9: Given kubectl timeouts, concurrent git push races (diff/same lane), sync retry, low-headroom, & <5s budget"

  local sha
  # 0. step-get-info omits bare --request-timeout on in-cluster kubectl get calls & bounds run_capture to 15..30s (VMER-2552)
  setup_sandbox "t9_kubectl_timeout"
  reset_driver_knobs
  SCENARIO_RELEASE=""
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "dummy" "dummy" "dummy" "dummy")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"
  run_step_get_info
  assert_eq "T-9 step-get-info bare in-cluster kubectl get calls exit 0" "0" "${GET_INFO_EXIT}"
  assert_kubectl_calls_no_bare_rto "T-9 step-get-info kubectl get calls omit bare --request-timeout" "${SANDBOX}/kubectl-calls.jsonl" "3"

  local st_rc1=0 st_out1="" st_rc2=0 st_rc3=0 st_rc4=0
  st_out1="$(SANDBOX="${SANDBOX}" "${SANDBOX}/bin/kubectl" get release -o json --request-timeout=15s 2>&1 >/dev/null)" || st_rc1=$?
  SANDBOX="${SANDBOX}" "${SANDBOX}/bin/kubectl" get release -o json --request-timeout=0 >/dev/null 2>&1 || st_rc2=$?
  SANDBOX="${SANDBOX}" "${SANDBOX}/bin/kubectl" get release -o json --server=https://kubernetes.default.svc --request-timeout=15s >/dev/null 2>&1 || st_rc3=$?
  SANDBOX="${SANDBOX}" "${SANDBOX}/bin/kubectl" get release -o json --request-timeout >/dev/null 2>&1 || st_rc4=$?
  assert_eq "T-9.0 stub self-test bare --request-timeout=15s exits 1" "1" "${st_rc1}"
  assert_contains "T-9.0 stub self-test bare --request-timeout=15s emits localhost:8080" "localhost:8080" "${st_out1}"
  assert_eq "T-9.0 stub self-test --request-timeout=0 exits 0" "0" "${st_rc2}"
  assert_eq "T-9.0 stub self-test --server + --request-timeout=15s exits 0" "0" "${st_rc3}"
  assert_eq "T-9.0 stub self-test trailing --request-timeout exits 1" "1" "${st_rc4}"

  local kctl_rc_bounds=""
  if kctl_rc_bounds=$(python3 - "${EXTRACTED_DIR}/step-get-info.sh" <<'PYEOF'
import re, sys

scr = open(sys.argv[1], encoding="utf-8").read()
norm_scr = "\n".join(
    ln for ln in re.sub(r"\\\r?\n[ \t]*", " ", scr).splitlines()
    if not ln.lstrip().startswith("#")
)
errs = []
found_timeouts = []
for action in ("List Releases", "Fetch Snapshot", "Fetch Release"):
    m = re.search(rf'\brun_capture\s+["\']{re.escape(action)}["\']\s+["\']?([^\s"\']+)["\']?\s+\S+\s+(.+)', norm_scr)
    if not m:
        errs.append(f"missing run_capture call for {action!r}")
        continue
    raw_to, cmd_tail = m.group(1), m.group(2)
    if "kubectl get" not in cmd_tail:
        errs.append(f"run_capture {action!r} does not invoke 'kubectl get': {cmd_tail.strip()!r}")
    if not raw_to.isdigit() or not (15 <= int(raw_to) <= 30):
        errs.append(f"run_capture {action!r} timeout_secs={raw_to!r} (expected integer in 15..30)")
    else:
        found_timeouts.append(f"{action}={raw_to}s")
if errs:
    print("; ".join(errs))
    sys.exit(1)
print(", ".join(found_timeouts))
PYEOF
  ); then
    pass "T-9 step-get-info run_capture K8s calls bounded to 15..30s (${kctl_rc_bounds})"
  else
    fail "T-9 step-get-info run_capture K8s timeout_secs check: ${kctl_rc_bounds}"
  fi

  # 1. Race on push #1 -> attempt 2 fetches, resets, regenerates, and pushes cleanly
  setup_sandbox "t9_race_once"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  GIT_WRAPPER_MODE="race_once" run_step_get_info
  assert_eq "T-9 (race_once) exits 0" "0" "${GET_INFO_EXIT}"
  assert_eq "T-9 (race_once) 2 push attempts" "2" "$(cat "${SANDBOX}/git-push-attempts")"
  assert_ne "T-9 (race_once) competing commit preserved" "" "$(read_pushed_payload "other-version/README.md")"
  local raced_payload
  raced_payload="$(read_pushed_payload "v4-21/lanes/candidate/stage/payload.yaml")"
  assert_ne "T-9 (race_once) payload committed" "" "${raced_payload}"
  assert_not_contains "T-9 (race_once) zero conflict markers" "<<<<<<<" "${raced_payload}"

  # 1b. Transient Sync payload main failure on attempt 2 -> WARN + continue succeeds on attempt 3 (CR-M4)
  setup_sandbox "t9_transient_sync_fail"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  GIT_WRAPPER_MODE="race_and_transient_fetch_fail" run_step_get_info
  assert_eq "T-9 (transient sync fail) exits 0 on attempt 3" "0" "${GET_INFO_EXIT}"
  assert_eq "T-9 (transient sync fail) 2 payload fetch attempts" "2" "$(cat "${SANDBOX}/git-fetch-payload-attempts")"
  assert_eq "T-9 (transient sync fail) 2 push attempts" "2" "$(cat "${SANDBOX}/git-push-attempts")"
  assert_contains "T-9 (transient sync fail) logs WARN" "WARN:" "$(cat "${SANDBOX}/get-info.log")"
  assert_ne "T-9 (transient sync fail) payload committed" "" "$(read_pushed_payload "v4-21/lanes/candidate/stage/payload.yaml")"

  # 1c. Same-lane race downgrade refusal: remote advances to v4.21.30.rhel9-1 > local v4.21.29.rhel9-9 (CR-M4)
  setup_sandbox "t9_race_same_lane_downgrade"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  GIT_WRAPPER_MODE="race_same_lane" \
  RACE_LANE_PATH="v4-21/lanes/candidate/stage/payload.yaml" \
  RACE_REMOTE_BUNDLE_VERSION="v4.21.30.rhel9-1" \
  run_step_get_info
  assert_eq "T-9 (race_same_lane downgrade) exits 1" "1" "${GET_INFO_EXIT}"
  assert_eq "T-9 (race_same_lane downgrade) refuses 2nd push (1 attempt)" "1" "$(cat "${SANDBOX}/git-push-attempts")"
  local dg_err
  dg_err="$(read_result_file "error-summary")"
  assert_contains "T-9 (race_same_lane downgrade) error-summary mentions downgrade" "downgrade" "$(printf '%s' "${dg_err}" | tr '[:upper:]' '[:lower:]')"
  assert_contains "T-9 (race_same_lane downgrade) error-summary mentions remote v4.21.30.rhel9-1" "v4.21.30.rhel9-1" "${dg_err}"
  assert_eq "T-9 (race_same_lane downgrade) preserves remote v4.21.30.rhel9-1" "v4.21.30.rhel9-1" "$(yq -r '.hco_bundle_version' <<< "$(read_pushed_payload "v4-21/lanes/candidate/stage/payload.yaml")" 2>/dev/null || true)"

  # 1d. Same-lane race upgrade over older concurrent build: remote has v4.21.28.rhel9-1 < local v4.21.29.rhel9-9 (CR-M4)
  setup_sandbox "t9_race_same_lane_upgrade"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  GIT_WRAPPER_MODE="race_same_lane" \
  RACE_LANE_PATH="v4-21/lanes/candidate/stage/payload.yaml" \
  RACE_REMOTE_BUNDLE_VERSION="v4.21.28.rhel9-1" \
  run_step_get_info
  assert_eq "T-9 (race_same_lane upgrade) exits 0" "0" "${GET_INFO_EXIT}"
  assert_contains "T-9 (race_same_lane upgrade) logs WARN" "WARN:" "$(cat "${SANDBOX}/get-info.log")"
  assert_eq "T-9 (race_same_lane upgrade) advances lane to v4.21.29.rhel9-9" "v4.21.29.rhel9-9" "$(yq -r '.hco_bundle_version' <<< "$(read_pushed_payload "v4-21/lanes/candidate/stage/payload.yaml")" 2>/dev/null || true)"

  # 2. Always-reject -> exits 1 after 5 attempts
  setup_sandbox "t9_always_reject"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  GIT_WRAPPER_MODE="always_reject" run_step_get_info
  assert_eq "T-9 (always_reject) exits 1" "1" "${GET_INFO_EXIT}"
  assert_eq "T-9 (always_reject) 5 push attempts" "5" "$(cat "${SANDBOX}/git-push-attempts")"
  assert_contains "T-9 (always_reject) error-summary" "git push failed after 5 attempts" "$(read_result_file "error-summary")"

  # 3. Low-headroom (GETINFO_STEP_BUDGET_SECS=25 + 12s push #1 -> attempt 2 refused at <15s headroom, reporting 1 completed attempt, CR-M4)
  setup_sandbox "t9_low_headroom"
  reset_driver_knobs
  SCENARIO_GETINFO_STEP_BUDGET_SECS="25"
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  GIT_WRAPPER_MODE="low_headroom" run_step_get_info
  assert_eq "T-9 (low_headroom) exits 1" "1" "${GET_INFO_EXIT}"
  assert_eq "T-9 (low_headroom) attempt 2 refused (only 1 git push)" "1" "$(cat "${SANDBOX}/git-push-attempts")"
  assert_contains "T-9 (low_headroom) error-summary reports 1 completed attempt" "git push failed after 1 attempts" "$(read_result_file "error-summary")"

  # 4. Direct exec_action call with STEP_DEADLINE=$((now + 4)) -> returns 124 + preserves first-error-wins budget-exhausted:<action> (CR-M5)
  setup_sandbox "t9_direct_exec_action_budget"
  extract_step_functions_and_traps "${EXTRACTED_DIR}/step-get-info.sh" "${SANDBOX}/funcs.sh" "${SANDBOX}/traps.sh"
  local direct_rc=0
  set +e
  (
    export TEKTON_RESULTS_DIR="${TEKTON_RESULTS_DIR}"
    export SHARED_DIR="${SHARED_DIR}"
    SCRIPT_START=$(date +%s)
    STEP_DEADLINE=$(( SCRIPT_START + 4 ))
    ACTION_LOG=()
    WARN_LOG=()
    ERROR_LOG=()
    FINAL_EXIT_CODE=""
    source "${SANDBOX}/funcs.sh"
    if ! declare -F exec_action >/dev/null 2>&1; then
      exit 99
    fi
    rc_inner=0
    exec_action "probe-budget" 30 "touch '${SANDBOX}/should-not-exist'" || rc_inner=$?
    record_error "outer-wrapper-generic-failure"
    exit "${rc_inner}"
  ) > "${SANDBOX}/direct-exec.log" 2>&1
  direct_rc=$?
  set -e
  assert_eq "T-9 direct exec_action <5s returns 124" "124" "${direct_rc}"
  assert_eq "T-9 direct exec_action skipped command" "false" "$([[ -e "${SANDBOX}/should-not-exist" ]] && echo true || echo false)"
  assert_contains "T-9 direct exec_action preserves budget-exhausted root cause" "budget-exhausted:probe-budget" "$(read_result_file "error-summary")"

  # T-9e: Attempt-1 pre-clone lane downgrade guard, allow_lane_downgrade, mixed-shape comparison, & push_attempts counter (CR2-H2)
  begin_scenario "T-9e: Given pre-seeded newer/mixed-shape lane before clone, allow_lane_downgrade, & persistent sync failure"

  # T-9e.1: Pre-seeded newer v4.21.30.rhel9-1 before clone with default ALLOW_LANE_DOWNGRADE=false -> refused on Attempt 1 (0 pushes)
  setup_sandbox "t9e1_preseeded_downgrade_refused"
  reset_driver_knobs
  seed_payload_lane_commit "v4-21/lanes/candidate/stage/payload.yaml" "v4.21.30.rhel9-1" "candidate" "v4-21"
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  run_step_get_info
  assert_eq "T-9e.1 (pre-seeded newer lane) exits 1" "1" "${GET_INFO_EXIT}"
  assert_eq "T-9e.1 (pre-seeded newer lane) makes 0 git push attempts" "0" "$(cat "${SANDBOX}/git-push-attempts")"
  local t9e1_err
  t9e1_err="$(read_result_file "error-summary")"
  assert_contains "T-9e.1 error-summary mentions downgrade" "downgrade" "$(printf '%s' "${t9e1_err}" | tr '[:upper:]' '[:lower:]')"
  assert_contains "T-9e.1 error-summary mentions v4.21.30.rhel9-1" "v4.21.30.rhel9-1" "${t9e1_err}"
  assert_eq "T-9e.1 preserves remote v4.21.30.rhel9-1" "v4.21.30.rhel9-1" "$(yq -r '.hco_bundle_version' <<< "$(read_pushed_payload "v4-21/lanes/candidate/stage/payload.yaml")" 2>/dev/null || true)"

  # T-9e.2: Repeat with SCENARIO_ALLOW_LANE_DOWNGRADE="true" -> warns and intentionally rolls lane back to v4.21.29.rhel9-9
  setup_sandbox "t9e2_allow_lane_downgrade_true"
  reset_driver_knobs
  SCENARIO_ALLOW_LANE_DOWNGRADE="true"
  seed_payload_lane_commit "v4-21/lanes/candidate/stage/payload.yaml" "v4.21.30.rhel9-1" "candidate" "v4-21"
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  run_step_get_info
  assert_eq "T-9e.2 (ALLOW_LANE_DOWNGRADE=true) exits 0" "0" "${GET_INFO_EXIT}"
  assert_contains "T-9e.2 logs WARN on intentional lane downgrade" "WARN:" "$(cat "${SANDBOX}/get-info.log")"
  assert_eq "T-9e.2 updates remote lane to v4.21.29.rhel9-9" "v4.21.29.rhel9-9" "$(yq -r '.hco_bundle_version' <<< "$(read_pushed_payload "v4-21/lanes/candidate/stage/payload.yaml")" 2>/dev/null || true)"

  # T-9e.3: Mixed shape -M (v4.20.8-50) vs .rhelN-M (v4.20.8.rhel9-47) at same X.Y.Z refused; higher X.Y.Z (v4.20.9.rhel9-1) allowed
  setup_sandbox "t9e3a_mixed_shape_same_xyz"
  reset_driver_knobs
  SCENARIO_CNV_VERSION="v4.20"
  seed_payload_lane_commit "v4-20/lanes/stable/stage/payload.yaml" "v4.20.8-50" "stable" "v4-20"
  sha="$(seed_fbc_commit "v4.20" "stable" "${GOLDEN_IMAGE_SHA}" "v4.20.8.rhel9-47" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "v4.20" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  run_step_get_info
  assert_eq "T-9e.3a mixed shape at same X.Y.Z (v4.20.8.rhel9-47 vs v4.20.8-50) exits 1" "1" "${GET_INFO_EXIT}"
  assert_eq "T-9e.3a mixed shape makes 0 git push attempts" "0" "$(cat "${SANDBOX}/git-push-attempts")"
  assert_eq "T-9e.3a preserves remote v4.20.8-50" "v4.20.8-50" "$(yq -r '.hco_bundle_version' <<< "$(read_pushed_payload "v4-20/lanes/stable/stage/payload.yaml")" 2>/dev/null || true)"

  setup_sandbox "t9e3b_mixed_shape_higher_xyz"
  reset_driver_knobs
  SCENARIO_CNV_VERSION="v4.20"
  seed_payload_lane_commit "v4-20/lanes/stable/stage/payload.yaml" "v4.20.8-50" "stable" "v4-20"
  sha="$(seed_fbc_commit "v4.20" "stable" "${GOLDEN_IMAGE_SHA}" "v4.20.9.rhel9-1" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "v4.20" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  run_step_get_info
  assert_eq "T-9e.3b higher X.Y.Z across shapes (v4.20.9.rhel9-1 > v4.20.8-50) exits 0" "0" "${GET_INFO_EXIT}"
  assert_eq "T-9e.3b advances lane to v4.20.9.rhel9-1" "v4.20.9.rhel9-1" "$(yq -r '.hco_bundle_version' <<< "$(read_pushed_payload "v4-20/lanes/stable/stage/payload.yaml")" 2>/dev/null || true)"

  # T-9e.4: push_attempts counter when push #1 rejects and sync fails on attempts 2..5
  setup_sandbox "t9e4_push_attempts_counter"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  GIT_WRAPPER_MODE="race_once_then_all_fetch_fail" run_step_get_info
  assert_eq "T-9e.4 (persistent sync fail after 1 push) exits 1" "1" "${GET_INFO_EXIT}"
  assert_eq "T-9e.4 executed 1 actual git push" "1" "$(cat "${SANDBOX}/git-push-attempts")"
  assert_contains "T-9e.4 error-summary reports 1 real push attempt" "git push failed after 1 attempts" "$(read_result_file "error-summary")"
}

scenario_t10_and_t10b_secret_hygiene_and_askpass() {
  begin_scenario "T-10: Given DEBUG=true and all 4 secrets (+ glob chars & curl error), zero secrets or sheet rows leak"

  local sec_gh="secret_tok_123"
  local sec_sm="sm_tok_456"
  local sec_sm_glob="sm_tok_[0-9]*?"
  local sec_sheet="9876543210987654"
  local sec_wh="https://hooks.example/secret_wh_789"
  local sec_wh_id="secret_wh_789"

  # Run A: valid stage run (exercises git clone/push + smartsheet-lib heredoc + update-smartsheet curl)
  setup_sandbox "t10_debug_stage"
  reset_driver_knobs
  SCENARIO_DEBUG="true"
  SCENARIO_GITHUB_TOKEN="${sec_gh}"
  SCENARIO_SMARTSHEET_TOKEN="${sec_sm}"
  SCENARIO_SHEET_ID="${sec_sheet}"
  SCENARIO_WEBHOOK_URL="${sec_wh}"
  local sha
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  run_step_get_info
  run_step_update_smartsheet
  local box_a="${SANDBOX}"
  local gi_a_exit="${GET_INFO_EXIT}"
  local puts_a
  puts_a="$(smartsheet_put_count)"

  # Run B: managed failure run (exercises get-info Smartsheet + slack webhook curl under DEBUG=true)
  setup_sandbox "t10_debug_failed"
  reset_driver_knobs
  SCENARIO_DEBUG="true"
  SCENARIO_GITHUB_TOKEN="${sec_gh}"
  SCENARIO_SMARTSHEET_TOKEN="${sec_sm_glob}"
  SCENARIO_SHEET_ID="${sec_sheet}"
  SCENARIO_WEBHOOK_URL="${sec_wh}"
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "False" "" "empty" "timeout_attempts" "Failed"

  run_step_get_info
  run_finally_slack
  local box_b="${SANDBOX}"
  local b_slack_posts
  b_slack_posts="$(slack_post_count)"

  # Run C: forced Smartsheet curl error + direct record_error glob-metacharacter redaction under DEBUG=true (CR-M2)
  setup_sandbox "t10_debug_curl_and_glob_redact"
  reset_driver_knobs
  SCENARIO_DEBUG="true"
  SCENARIO_GITHUB_TOKEN="${sec_gh}"
  SCENARIO_SMARTSHEET_TOKEN="${sec_sm_glob}"
  SCENARIO_SHEET_ID="${sec_sheet}"
  SCENARIO_WEBHOOK_URL="${sec_wh}"
  SCENARIO_SMARTSHEET_BUDGET_SECS="5"
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "False" "" "empty" "timeout_attempts" "Failed"

  MOCK_CURL_STDERR_LEAK_PROBE="1" run_step_get_info
  local box_c="${SANDBOX}"
  local c_curls
  c_curls="$(curl_call_count)"

  extract_step_functions_and_traps "${EXTRACTED_DIR}/step-get-info.sh" "${box_c}/funcs.sh" "${box_c}/traps.sh"
  mkdir -p "${box_c}/glob-results"
  (
    export TEKTON_RESULTS_DIR="${box_c}/glob-results"
    ERROR_LOG=()
    FINAL_EXIT_CODE=""
    github_token="${sec_gh}"
    SMARTSHEET_TOKEN="${sec_sm_glob}"
    SHEET_ID="${sec_sheet}"
    source "${box_c}/funcs.sh"
    set -x
    record_error "probe record_error xtrace suppression"
    { set +x; } 2>/dev/null
    ERROR_LOG=()
    record_error "Smartsheet failure tok=${sec_sm_glob}"
  ) > "${box_c}/glob-redact.log" 2>&1
  local glob_es
  glob_es="$(cat "${box_c}/glob-results/error-summary" 2>/dev/null || true)"
  assert_contains "T-10 glob-char secret redacted to [REDACTED] in error-summary" "[REDACTED]" "${glob_es}"
  assert_not_contains "T-10 glob-char secret not left raw in error-summary" "${sec_sm_glob}" "${glob_es}"

  # Run D: kubelet $(WEBHOOK_URL) expansion attempt in SNAPSHOT param for finally.slack (CR-H2)
  setup_sandbox "t10_kubelet_var_expansion"
  reset_driver_knobs
  SCENARIO_SNAPSHOT='$(WEBHOOK_URL)'
  SCENARIO_WEBHOOK_URL="${sec_wh}"
  run_finally_slack
  local box_d="${SANDBOX}"
  local d_slack_posts
  d_slack_posts="$(slack_post_count)"

  assert_eq "T-10 stage get-info executed cleanly" "0" "${gi_a_exit}"
  assert_eq "T-10 stage update-smartsheet executed PUT" "1" "${puts_a}"
  assert_eq "T-10 captured .git/config exists" "true" "$([[ -s "${box_a}/captured-git-config" ]] && echo true || echo false)"
  assert_eq "T-10 slack executed POST" "1" "${b_slack_posts}"
  if (( c_curls >= 1 )); then
    pass "T-10 curl leak-probe executed >=1 Smartsheet call (${c_curls})"
  else
    fail "T-10 curl leak-probe executed 0 Smartsheet calls"
  fi
  assert_eq "T-10 kubelet expansion probe executed 1 Slack POST" "1" "${d_slack_posts}"
  assert_contains "T-10 kubelet expansion probe kept literal \$(WEBHOOK_URL)" '$(WEBHOOK_URL)' "$(cat "${box_d}/slack-posts.jsonl" 2>/dev/null || true)"

  local leaked=0 s target
  for s in "${sec_gh}" "${sec_sm}" "${sec_sm_glob}" "${sec_wh_id}" "${sec_sheet}"; do
    for target in \
      "${box_a}/captured-git-config" "${box_a}/shared" "${box_a}/results" "${box_a}/get-info.log" "${box_a}/update-smartsheet.log" \
      "${box_b}/shared" "${box_b}/results" "${box_b}/get-info.log" "${box_b}/slack.log" "${box_b}/slack-posts.jsonl" \
      "${box_c}/shared" "${box_c}/results" "${box_c}/get-info.log" "${box_c}/glob-results" "${box_c}/glob-redact.log" \
      "${box_d}/slack.log" "${box_d}/slack-posts.jsonl"; do
      if [[ -e "${target}" ]] && grep -rnqF "${s}" "${target}" 2>/dev/null; then
        leaked=1
      fi
    done
  done
  assert_eq "T-10 zero matches for all 4 secrets (+ glob token & SHEET_ID) across git/shared/results/logs" "0" "${leaked}"

  local rows_dumped=0 log_f
  for log_f in "${box_a}/get-info.log" "${box_a}/update-smartsheet.log" "${box_b}/get-info.log"; do
    if [[ -f "${log_f}" ]] && grep -Fq '"rows"' "${log_f}" 2>/dev/null; then
      rows_dumped=1
    fi
  done
  assert_eq "T-10 zero '\"rows\"' JSON sheet dumps in DEBUG=true logs" "0" "${rows_dumped}"

  local tok_flags
  tok_flags="$(grep -c -- '--token' "${PIPELINE_FILE}" 2>/dev/null || true)"
  assert_eq "T-10 zero --token CLI flags in fbc/fbc-post-release.yaml" "0" "${tok_flags}"

  # T-10b: Verify exported GIT_ASKPASS returns secret_tok_123 in child git process and cleans up on EXIT
  begin_scenario "T-10b: Given stub git invoking exported GIT_ASKPASS, token is returned and temp script deleted on EXIT"
  setup_sandbox "t10b_askpass"
  reset_driver_knobs
  SCENARIO_GITHUB_TOKEN="${sec_gh}"
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  GIT_WRAPPER_MODE="verify_askpass" EXPECTED_GITHUB_TOKEN="${sec_gh}" run_step_get_info
  if [[ -s "${SANDBOX}/askpass-check.json" ]]; then
    assert_eq "T-10b exported GIT_ASKPASS returned token" "true" "$(jq -r '.askpass_verified' "${SANDBOX}/askpass-check.json")"
    assert_eq "T-10b GIT_TERMINAL_PROMPT=0 exported" "true" "$(jq -r '.terminal_prompt_zero' "${SANDBOX}/askpass-check.json")"
    assert_eq "T-10b GIT_ASKPASS mode 700" "true" "$(jq -r '.mode_700' "${SANDBOX}/askpass-check.json")"
    local ap_file
    ap_file="$(jq -r '.askpass_path' "${SANDBOX}/askpass-check.json")"
    assert_eq "T-10b ephemeral GIT_ASKPASS cleaned on EXIT" "false" "$([[ -n "${ap_file}" && -e "${ap_file}" ]] && echo true || echo false)"
  else
    fail "T-10b askpass-check.json was not written (payload clone did not run)"
  fi
}
