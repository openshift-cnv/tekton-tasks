# tests/lib/scenarios_resilience.sh
# Layer 1 ATDD scenarios T-7..T-12c (incl. T-7b, T-10b, T-11b, T-11c, T-12b, T-12c).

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
  # 0. step-get-info passes --request-timeout=15s on all 3 kubectl get calls (CR-M4)
  setup_sandbox "t9_kubectl_timeout"
  reset_driver_knobs
  SCENARIO_RELEASE=""
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "dummy" "dummy" "dummy" "dummy")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"
  run_step_get_info
  local kctl_to_check=""
  if kctl_to_check=$(python3 - "${SANDBOX}/kubectl-calls.jsonl" <<'PYEOF'
import json, sys

rows = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8") if l.strip()]
if len(rows) != 3:
    print(f"expected 3 kubectl get calls, got {len(rows)}")
    sys.exit(1)
for idx, r in enumerate(rows):
    args = r.get("args") or []
    has_15s = "--request-timeout=15s" in args or (
        "--request-timeout" in args and args.index("--request-timeout") + 1 < len(args) and args[args.index("--request-timeout") + 1] == "15s"
    )
    if not has_15s:
        print(f"call[{idx}] {r.get('pos')} missing --request-timeout=15s: {args}")
        sys.exit(1)
print("all 3 calls have --request-timeout=15s")
PYEOF
  ); then
    pass "T-9 step-get-info kubectl get calls pass --request-timeout=15s (${kctl_to_check})"
  else
    fail "T-9 step-get-info kubectl timeout check: ${kctl_to_check}"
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
