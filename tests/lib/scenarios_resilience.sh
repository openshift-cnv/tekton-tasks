# tests/lib/scenarios_resilience.sh
# @ai-rules:
# 1. [Scope]: Layer 1 ATDD scenarios T-7..T-10b, T-15 (incl. T-7b, T-9e, T-10b, T-15a..T-15j).
# 2. [Constraint]: Combined raw script byte budget (<65536B) is owned solely by T-13.3.
# 3. [Constraint]: Keep offline fault-injection tests deterministic and secret-free in logs/results.

scenario_t7_and_t7b_versions_and_golden_parity() {
  begin_scenario "T-7: Given 7 valid version shapes, 3 invalid shapes, 4 valid vs 2 invalid channels, and index_image scalar vs map"

  # 7 valid shapes: cnv_ver|bundle_ver|channel|exp_dir_ver|exp_rhel|exp_first
  local specs=(
    "v4.12|v4.12.39-9|stable|v4-12|null|false"
    "v4.20|v4.20.8-rhel9.47|stable|v4-20|rhel9|false"
    "v5.0|v5.0.0.rhel9-119|stable|v5-0|rhel9|true"
    "v4.20|v4.99.0-12|dev-preview|v4-99|null|true"
    "v4.20|v4.99.0-rhel9.2559|dev-preview|v4-99|rhel9|true"
    "v5.0|v5.99.0.rhel10-3|nightly|v5-99|rhel10|true"
    "v5.0|v5.0.0-1|candidate|v5-0|null|true"
  )

  local entry cnv_v b_ver ch exp_dir exp_rhel exp_first sha rel_path p_yaml
  for entry in "${specs[@]}"; do
    IFS='|' read -r cnv_v b_ver ch exp_dir exp_rhel exp_first <<< "${entry}"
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
  begin_scenario "T-8: Given production rerun with zero git diff, push skips with WARN and preserves results"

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
  rm -rf "${TEKTON_RESULTS_DIR}"
  mkdir -p "${TEKTON_RESULTS_DIR}"
  : > "${SANDBOX}/git-ops.log"

  run_step_get_info
  local sha_after_second
  sha_after_second="$("${REAL_GIT}" -C "${BARE_PAYLOAD_REPO}" rev-parse main)"

  assert_eq "T-8 rerun get-info exits 0" "0" "${GET_INFO_EXIT}"
  assert_contains "T-8 logs Payload already up to date" "Payload already up to date" "$(cat "${SANDBOX}/get-info.log")"
  assert_contains "T-8 logs === WARNINGS" "=== WARNINGS" "$(cat "${SANDBOX}/get-info.log")"
  assert_eq "T-8 zero new git commits on rerun" "${sha_after_first}" "${sha_after_second}"
  assert_result_eq "T-8 preserves hco-bundle-version" "hco-bundle-version" "v5.0.0.rhel9-119"
  assert_result_eq "T-8 preserves channel" "channel" "stable"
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
  begin_scenario "T-10: Given DEBUG=true and secrets (+ glob chars), zero secrets leak"

  local sec_gh="secret_tok_123"
  local sec_gh_glob="ghp_tok_[0-9]*?"
  local sec_wh="https://hooks.example/secret_wh_789"
  local sec_wh_id="secret_wh_789"

  # Run A: valid stage run (exercises git clone/push under DEBUG=true)
  setup_sandbox "t10_debug_stage"
  reset_driver_knobs
  SCENARIO_DEBUG="true"
  SCENARIO_GITHUB_TOKEN="${sec_gh}"
  SCENARIO_WEBHOOK_URL="${sec_wh}"
  local sha
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  run_step_get_info
  local box_a="${SANDBOX}"
  local gi_a_exit="${GET_INFO_EXIT}"

  # Run B: managed failure run (exercises slack webhook curl under DEBUG=true)
  setup_sandbox "t10_debug_failed"
  reset_driver_knobs
  SCENARIO_DEBUG="true"
  SCENARIO_GITHUB_TOKEN="${sec_gh}"
  SCENARIO_WEBHOOK_URL="${sec_wh}"
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "False" "" "empty" "timeout_attempts" "Failed"

  run_step_get_info
  run_finally_slack
  local box_b="${SANDBOX}"
  local b_slack_posts
  b_slack_posts="$(slack_post_count)"

  # Run C: direct record_error glob-metacharacter redaction under DEBUG=true (CR-M2)
  setup_sandbox "t10_debug_glob_redact"
  reset_driver_knobs
  local box_c="${SANDBOX}"

  extract_step_functions_and_traps "${EXTRACTED_DIR}/step-get-info.sh" "${box_c}/funcs.sh" "${box_c}/traps.sh"
  mkdir -p "${box_c}/glob-results"
  (
    export TEKTON_RESULTS_DIR="${box_c}/glob-results"
    ERROR_LOG=()
    FINAL_EXIT_CODE=""
    github_token="${sec_gh_glob}"
    source "${box_c}/funcs.sh"
    set -x
    record_error "probe record_error xtrace suppression"
    { set +x; } 2>/dev/null
    ERROR_LOG=()
    record_error "Git failure tok=${sec_gh_glob}"
  ) > "${box_c}/glob-redact.log" 2>&1
  local glob_es
  glob_es="$(cat "${box_c}/glob-results/error-summary" 2>/dev/null || true)"
  assert_contains "T-10 glob-char secret redacted to [REDACTED] in error-summary" "[REDACTED]" "${glob_es}"
  assert_not_contains "T-10 glob-char secret not left raw in error-summary" "${sec_gh_glob}" "${glob_es}"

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
  assert_eq "T-10 captured .git/config exists" "true" "$([[ -s "${box_a}/captured-git-config" ]] && echo true || echo false)"
  assert_eq "T-10 slack executed POST" "1" "${b_slack_posts}"
  assert_eq "T-10 kubelet expansion probe executed 1 Slack POST" "1" "${d_slack_posts}"
  assert_contains "T-10 kubelet expansion probe kept literal \$(WEBHOOK_URL)" '$(WEBHOOK_URL)' "$(cat "${box_d}/slack-posts.jsonl" 2>/dev/null || true)"

  local leaked=0 s target
  for s in "${sec_gh}" "${sec_gh_glob}" "${sec_wh_id}"; do
    for target in \
      "${box_a}/captured-git-config" "${box_a}/results" "${box_a}/get-info.log" \
      "${box_b}/results" "${box_b}/get-info.log" "${box_b}/slack.log" "${box_b}/slack-posts.jsonl" \
      "${box_c}/glob-results" "${box_c}/glob-redact.log" \
      "${box_d}/slack.log" "${box_d}/slack-posts.jsonl"; do
      if [[ -e "${target}" ]] && grep -rnqF "${s}" "${target}" 2>/dev/null; then
        leaked=1
      fi
    done
  done
  assert_eq "T-10 zero matches for all secrets (+ glob token) across git/results/logs" "0" "${leaked}"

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

assert_shallow_clone_args() {
  local label="$1"
  local args_file="${SANDBOX}/git-clone-args.log"
  local expected="clone --depth 1 --single-branch --branch main https://x-access-token@github.com/openshift-cnv/cnv-fbc-payloads-new.git"
  if [[ ! -s "${args_file}" ]]; then
    fail "${label} (missing or empty git-clone-args.log)"
    return
  fi
  local line bad=0 count=0
  while IFS= read -r line; do
    count=$((count + 1))
    if [[ "${line}" != "${expected}" ]]; then
      fail "${label} line ${count} (expected=${expected@Q}, got=${line@Q})"
      bad=1
    fi
  done < "${args_file}"
  if [[ "${bad}" -eq 0 ]]; then
    pass "${label} (${count} shallow clone call(s))"
  fi
}

seed_payload_stale_branch_history() {
  local lane_rel="$1" base_ver="$2" stale_ver="$3" branch_name="${4:-stale-branch}"
  local work="${SANDBOX}/seed-stale-history"
  rm -rf "${work}"
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "${REAL_GIT}" clone -q "file://${BARE_PAYLOAD_REPO}" "${work}" 2>/dev/null
  mkdir -p "$(dirname "${work}/${lane_rel}")"
  cat > "${work}/${lane_rel}" <<EOF
index_image: quay.io/redhat-pending/openshift----redhat-operator-index:v4.21
snapshot_id: base-snapshot
from_index: registry-proxy.engineering.redhat.com/rh-osbs/iib-pub-pending:v4.21
fbc_fragment: quay.io/redhat-user-workloads/cnv-fbc-tenant/v4-21/v4-21@sha256:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
channel: candidate
hco_bundle_registry_by_sha: registry.redhat.io/container-native-virtualization/hco-bundle-registry-rhel9@sha256:ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
hco_bundle_registry_by_tag: registry.redhat.io/container-native-virtualization/hco-bundle-registry-rhel9:${base_ver}
hco_bundle_version: ${base_ver}
hco_bundle_url: quay.io/openshift-virtualization/konflux-builds/v4-21/hco-bundle-registry-rhel9:${base_ver}
minorVersion: ${base_ver%%-*}
rhelVersion: rhel9
version: v4-21
releasePlan: stage
freightName: base-snapshot
freightID: null
prNumber: null
firstRelease: false
EOF
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "${REAL_GIT}" -C "${work}" add "${lane_rel}"
  GIT_AUTHOR_DATE="2026-11-26T10:00:00Z" GIT_COMMITTER_DATE="2026-11-26T10:00:00Z" \
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "${REAL_GIT}" -C "${work}" -c user.name="seed" -c user.email="seed@redhat.com" \
    commit -q -m "Base payload ${base_ver}"
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "${REAL_GIT}" -C "${work}" push -q origin main

  # Create stale branch modifying the target lane
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "${REAL_GIT}" -C "${work}" checkout -q -b "${branch_name}"
  sed -i "s/${base_ver}/${stale_ver}/g; s/base-snapshot/stale-branch-snapshot/g" "${work}/${lane_rel}"
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "${REAL_GIT}" -C "${work}" add "${lane_rel}"
  GIT_AUTHOR_DATE="2026-11-26T11:00:00Z" GIT_COMMITTER_DATE="2026-11-26T11:00:00Z" \
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "${REAL_GIT}" -C "${work}" -c user.name="stale" -c user.email="stale@redhat.com" \
    commit -q -m "Stale branch lane update ${stale_ver}"
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "${REAL_GIT}" -C "${work}" push -q origin "${branch_name}"

  # Advance main on a separate path so merge creates a real 2-parent merge commit
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "${REAL_GIT}" -C "${work}" checkout -q main
  mkdir -p "${work}/other-history"
  echo "history-step-1" > "${work}/other-history/README.md"
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "${REAL_GIT}" -C "${work}" add other-history/README.md
  GIT_AUTHOR_DATE="2026-11-26T12:00:00Z" GIT_COMMITTER_DATE="2026-11-26T12:00:00Z" \
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "${REAL_GIT}" -C "${work}" -c user.name="seed" -c user.email="seed@redhat.com" \
    commit -q -m "Advance main history"
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "${REAL_GIT}" -C "${work}" push -q origin main
  rm -rf "${work}"
}

run_t15_clone_cases() {
  local sha

  # T-15a: Transient clone timeout with STUB_GIT_CLONE_PARTIAL_DIR=1 cleanup -> recovers on attempt 2
  setup_sandbox "t15a_clone_retry_partial_dir"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  STUB_GIT_CLONE_FAIL_COUNT=1 STUB_GIT_CLONE_PARTIAL_DIR=1 run_step_get_info
  assert_eq "T-15a transient clone failure with partial dir exits 0" "0" "${GET_INFO_EXIT}"
  assert_eq "T-15a clone retried cleanly (2 attempts)" "2" "$(cat "${SANDBOX}/git-clone-attempts")"
  assert_shallow_clone_args "T-15a clone uses --depth 1 --single-branch --branch main"
  assert_contains "T-15a logs exact retry warning" "Clone cnv-fbc-payloads-new failed" "$(cat "${SANDBOX}/get-info.log")"
  assert_not_contains "T-15a cleared partial dir before retry" "already exists and is not an empty directory" "$(cat "${SANDBOX}/get-info.log")"
  assert_eq "T-15a payload committed after clone retry" "${GOLDEN_BUNDLE_VERSION}" "$(yq -r '.hco_bundle_version' <<< "$(read_pushed_payload "v4-21/lanes/candidate/stage/payload.yaml")" 2>/dev/null || true)"

  # T-15b: Clone exhaustion (3/3 fails) -> fails closed with clean error-summary & <600B ASCII tail
  setup_sandbox "t15b_clone_exhausted"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  STUB_GIT_CLONE_FAIL_COUNT=3 run_step_get_info
  assert_eq "T-15b exhausted clone (3/3) exits 1" "1" "${GET_INFO_EXIT}"
  assert_eq "T-15b exhausted clone made 3 attempts" "3" "$(cat "${SANDBOX}/git-clone-attempts")"
  assert_shallow_clone_args "T-15b exhausted clone used shallow single-branch flags"
  assert_result_nonempty_under_200 "T-15b clone error-summary" "error-summary"
  assert_contains "T-15b error-summary reports 3 attempts" "Failed to clone cnv-fbc-payloads-new after 3 attempts" "$(read_result_file "error-summary")"
  assert_ascii_tail_has_error "T-15b ASCII error tail <600B" "${SANDBOX}/get-info.log"

  # T-15c: Clone pre-sleep low-headroom abort on retry (25s budget - 12s sleep -> ~13s < 15s, no jitter sleep)
  setup_sandbox "t15c_clone_low_headroom"
  reset_driver_knobs
  SCENARIO_GETINFO_STEP_BUDGET_SECS="25"
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  local t15c_start t15c_dur
  t15c_start=$(date +%s)
  STUB_GIT_CLONE_FAIL_COUNT=3 STUB_GIT_CLONE_SLEEP_SECS=12 run_step_get_info
  t15c_dur=$(( $(date +%s) - t15c_start ))
  assert_eq "T-15c clone pre-sleep low-headroom exits 1" "1" "${GET_INFO_EXIT}"
  assert_eq "T-15c clone retry aborted (only 1 attempt)" "1" "$(cat "${SANDBOX}/git-clone-attempts")"
  assert_shallow_clone_args "T-15c clone low-headroom used shallow single-branch flags"
  assert_contains "T-15c error-summary mentions insufficient headroom" "Failed to clone cnv-fbc-payloads-new after 1 attempts (insufficient headroom" "$(read_result_file "error-summary")"
  assert_eq "T-15c skipped retry jitter sleep (duration ${t15c_dur}s < 15s)" "true" "$( (( t15c_dur < 15 )) && echo true || echo false )"
  assert_ascii_tail_has_error "T-15c ASCII error tail <600B" "${SANDBOX}/get-info.log"

  # T-15c2: Clone post-sleep low-headroom abort (19s budget - 3s sleep = 16s >= 15s pre-sleep, minus 2..6s jitter = 10..14s < 15s post-sleep)
  setup_sandbox "t15c2_clone_post_sleep_headroom"
  reset_driver_knobs
  SCENARIO_GETINFO_STEP_BUDGET_SECS="19"
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  local t15c2_start t15c2_dur
  t15c2_start=$(date +%s)
  STUB_GIT_CLONE_FAIL_COUNT=3 STUB_GIT_CLONE_SLEEP_SECS=3 run_step_get_info
  t15c2_dur=$(( $(date +%s) - t15c2_start ))
  assert_eq "T-15c2 clone post-sleep low-headroom exits 1" "1" "${GET_INFO_EXIT}"
  assert_eq "T-15c2 clone retry aborted (only 1 attempt)" "1" "$(cat "${SANDBOX}/git-clone-attempts")"
  assert_contains "T-15c2 error-summary mentions insufficient headroom" "Failed to clone cnv-fbc-payloads-new after 1 attempts (insufficient headroom" "$(read_result_file "error-summary")"
  assert_eq "T-15c2 slept retry jitter before post-sleep abort (duration ${t15c2_dur}s >= 5s)" "true" "$( (( t15c2_dur >= 5 )) && echo true || echo false )"
  assert_ascii_tail_has_error "T-15c2 ASCII error tail <600B" "${SANDBOX}/get-info.log"
}

run_t15_shallow_race_cases() {
  local sha

  # T-15d: Shallow clone + competing remote push + --depth 1 fetch + guard_lane_version diff & retry push success
  setup_sandbox "t15d_shallow_clone_race_guard"
  reset_driver_knobs
  seed_payload_lane_commit "v4-21/lanes/candidate/stage/payload.yaml" "v4.21.27.rhel9-1" "candidate" "v4-21"
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  GIT_WRAPPER_MODE="race_same_lane" \
  RACE_LANE_PATH="v4-21/lanes/candidate/stage/payload.yaml" \
  RACE_REMOTE_BUNDLE_VERSION="v4.21.28.rhel9-1" \
  run_step_get_info
  assert_eq "T-15d shallow clone + race retry exits 0" "0" "${GET_INFO_EXIT}"
  assert_eq "T-15d single shallow clone executed" "1" "$(cat "${SANDBOX}/git-clone-attempts")"
  assert_eq "T-15d clone is shallow repository" "true" "$(cat "${SANDBOX}/git-clone-shallow")"
  assert_shallow_clone_args "T-15d clone uses --depth 1 --single-branch --branch main"
  assert_contains "T-15d payload race fetch uses --depth 1" "--depth 1" "$(cat "${SANDBOX}/git-fetch-payload-args.log")"
  assert_eq "T-15d retried push succeeded (2 attempts)" "2" "$(cat "${SANDBOX}/git-push-attempts")"
  assert_contains "T-15d guard_lane_version detected competing diff" "Advancing lane v4-21/lanes/candidate/stage/payload.yaml over older concurrent build" "$(cat "${SANDBOX}/get-info.log")"
  assert_eq "T-15d lane advanced to ${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_VERSION}" "$(yq -r '.hco_bundle_version' <<< "$(read_pushed_payload "v4-21/lanes/candidate/stage/payload.yaml")" 2>/dev/null || true)"

  # T-15d2: Multi-commit history + stale-branch merge race -> --depth 1 fetch keeps origin/main shallow (count=1)
  setup_sandbox "t15d2_stale_branch_merge_race"
  reset_driver_knobs
  seed_payload_stale_branch_history "v4-21/lanes/candidate/stage/payload.yaml" "v4.21.27.rhel9-1" "v4.21.28.rhel9-1" "stale-branch"
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  GIT_WRAPPER_MODE="race_stale_branch_merge" \
  RACE_STALE_BRANCH="stale-branch" \
  STUB_RECORD_PAYLOAD_COMMIT_COUNT="1" \
  run_step_get_info
  assert_eq "T-15d2 stale-branch merge race exits 0" "0" "${GET_INFO_EXIT}"
  assert_eq "T-15d2 clone is shallow repository" "true" "$(cat "${SANDBOX}/git-clone-shallow")"
  assert_contains "T-15d2 payload race fetch uses --depth 1" "--depth 1" "$(cat "${SANDBOX}/git-fetch-payload-args.log")"
  assert_eq "T-15d2 --depth 1 kept origin/main shallow (commit count 1)" "1" "$(cat "${SANDBOX}/git-payload-commit-count")"
  assert_eq "T-15d2 retried push succeeded (2 attempts)" "2" "$(cat "${SANDBOX}/git-push-attempts")"
  assert_contains "T-15d2 guard_lane_version detected competing diff" "Advancing lane v4-21/lanes/candidate/stage/payload.yaml over older concurrent build" "$(cat "${SANDBOX}/get-info.log")"
  assert_eq "T-15d2 lane advanced to ${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_VERSION}" "$(yq -r '.hco_bundle_version' <<< "$(read_pushed_payload "v4-21/lanes/candidate/stage/payload.yaml")" 2>/dev/null || true)"
}

run_t15_fbc_fetch_cases() {
  local sha

  # T-15e: Transient strict Fetch cnv-fbc commit failure -> recovers on attempt 2 (fresh GIT_FBC_DIR)
  setup_sandbox "t15e_fbc_fetch_retry"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  STUB_GIT_FBC_FETCH_FAIL_COUNT=1 run_step_get_info
  assert_eq "T-15e transient strict cnv-fbc fetch exits 0" "0" "${GET_INFO_EXIT}"
  assert_eq "T-15e strict cnv-fbc fetch retried (2 attempts)" "2" "$(cat "${SANDBOX}/git-fetch-fbc-attempts")"
  assert_contains "T-15e logs exact fetch retry warning" "Fetch cnv-fbc commit failed" "$(cat "${SANDBOX}/get-info.log")"
  assert_not_contains "T-15e fresh GIT_FBC_DIR avoided remote origin collision" "remote origin already exists" "$(cat "${SANDBOX}/get-info.log")"
  assert_eq "T-15e payload committed after fetch retry" "${GOLDEN_BUNDLE_VERSION}" "$(yq -r '.hco_bundle_version' <<< "$(read_pushed_payload "v4-21/lanes/candidate/stage/payload.yaml")" 2>/dev/null || true)"

  # T-15e2: Strict Fetch cnv-fbc commit exhaustion (3/3 fails) -> exit 1, 0 clone attempts, <600B ASCII tail
  setup_sandbox "t15e2_fbc_fetch_exhausted"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  STUB_GIT_FBC_FETCH_FAIL_COUNT=3 run_step_get_info
  assert_eq "T-15e2 exhausted strict fetch (3/3) exits 1" "1" "${GET_INFO_EXIT}"
  assert_eq "T-15e2 exhausted strict fetch made 3 attempts" "3" "$(cat "${SANDBOX}/git-fetch-fbc-attempts")"
  assert_eq "T-15e2 exhausted strict fetch made 0 clone attempts" "0" "$(cat "${SANDBOX}/git-clone-attempts")"
  assert_result_nonempty_under_200 "T-15e2 strict fetch error-summary" "error-summary"
  assert_contains "T-15e2 error-summary reports 3 attempts" "after 3 attempts" "$(read_result_file "error-summary")"
  assert_ascii_tail_has_error "T-15e2 ASCII error tail <600B" "${SANDBOX}/get-info.log"

  # T-15e3: Strict fetch low-headroom abort on retry (25s budget - 12s sleep <= 13s < 15s)
  setup_sandbox "t15e3_fbc_fetch_low_headroom"
  reset_driver_knobs
  SCENARIO_GETINFO_STEP_BUDGET_SECS="25"
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  STUB_GIT_FBC_FETCH_FAIL_COUNT=3 STUB_GIT_FBC_FETCH_SLEEP_SECS=12 run_step_get_info
  assert_eq "T-15e3 strict fetch low-headroom exits 1" "1" "${GET_INFO_EXIT}"
  assert_eq "T-15e3 strict fetch retry aborted (only 1 attempt)" "1" "$(cat "${SANDBOX}/git-fetch-fbc-attempts")"
  assert_contains "T-15e3 error-summary mentions insufficient headroom" "insufficient headroom" "$(read_result_file "error-summary")"
  assert_ascii_tail_has_error "T-15e3 ASCII error tail <600B" "${SANDBOX}/get-info.log"

  # T-15f: Best-effort fetch transient recovery (managed failure)
  setup_sandbox "t15f_best_effort_fbc_recover"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "False" "" "empty" "timeout_attempts" "Failed"

  STUB_GIT_FBC_FETCH_FAIL_COUNT=1 run_step_get_info
  assert_eq "T-15f best-effort transient recovery exits 1 (managed failure)" "1" "${GET_INFO_EXIT}"
  assert_eq "T-15f best-effort transient recovery made 2 attempts" "2" "$(cat "${SANDBOX}/git-fetch-fbc-attempts")"
  assert_result_eq "T-15f best-effort recovery populated hco-bundle-version" "hco-bundle-version" "${GOLDEN_BUNDLE_VERSION}"
  assert_contains "T-15f best-effort recovery preserves primary PipelineRunTimeout" "PipelineRunTimeout" "$(read_result_file "error-summary")"

  # T-15f2: Best-effort fetch exhaustion (2-attempt quiet cap, exact warning, no ERROR_LOG pollution)
  setup_sandbox "t15f2_best_effort_fbc_exhaust"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "False" "" "empty" "timeout_attempts" "Failed"

  STUB_GIT_FBC_FETCH_FAIL_COUNT=2 run_step_get_info
  assert_eq "T-15f2 best-effort managed failure exits 1" "1" "${GET_INFO_EXIT}"
  assert_eq "T-15f2 best-effort cnv-fbc fetch capped at 2 attempts" "2" "$(cat "${SANDBOX}/git-fetch-fbc-attempts")"
  assert_contains "T-15f2 preserves primary PipelineRunTimeout" "PipelineRunTimeout" "$(read_result_file "error-summary")"
  assert_contains "T-15f2 logs exact exhaustion warning" "Failed best-effort cnv-fbc fetch" "$(cat "${SANDBOX}/get-info.log")"
  assert_not_contains "T-15f2 best-effort skips exec_action noise" "Fetch cnv-fbc commit (attempt" "$(cat "${SANDBOX}/get-info.log")"
  assert_not_contains "T-15f2 best-effort avoids ERROR_LOG pollution" "Failed to fetch cnv-fbc commit" "$(cat "${SANDBOX}/get-info.log")"
}

run_t15_security_and_static_cases() {
  local sha

  # T-15g: DEBUG=true askpass + clone retry
  local retry_tok="secret_retry_tok_456"
  setup_sandbox "t15g_askpass_clone_retry"
  reset_driver_knobs
  SCENARIO_DEBUG="true"
  SCENARIO_GITHUB_TOKEN="${retry_tok}"
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  GIT_WRAPPER_MODE="verify_askpass" EXPECTED_GITHUB_TOKEN="${retry_tok}" \
    STUB_GIT_CLONE_FAIL_COUNT=1 STUB_GIT_CLONE_PARTIAL_DIR=1 run_step_get_info
  assert_eq "T-15g askpass + clone retry exits 0" "0" "${GET_INFO_EXIT}"
  assert_eq "T-15g askpass + clone retry made 2 clone attempts" "2" "$(cat "${SANDBOX}/git-clone-attempts")"
  if [[ -s "${SANDBOX}/askpass-check.json" ]]; then
    assert_eq "T-15g winning attempt GIT_ASKPASS verified" "true" "$(jq -r '.askpass_verified' "${SANDBOX}/askpass-check.json")"
    assert_eq "T-15g winning attempt GIT_TERMINAL_PROMPT=0" "true" "$(jq -r '.terminal_prompt_zero' "${SANDBOX}/askpass-check.json")"
    assert_eq "T-15g winning attempt GIT_ASKPASS mode 700" "true" "$(jq -r '.mode_700' "${SANDBOX}/askpass-check.json")"
    local retry_ap_file
    retry_ap_file="$(jq -r '.askpass_path' "${SANDBOX}/askpass-check.json")"
    assert_eq "T-15g ephemeral GIT_ASKPASS cleaned on EXIT" "false" "$([[ -n "${retry_ap_file}" && -e "${retry_ap_file}" ]] && echo true || echo false)"
  else
    fail "T-15g askpass-check.json missing after clone retry"
  fi
  local retry_leaked=0 retry_target
  for retry_target in "${SANDBOX}/get-info.log" "${SANDBOX}/captured-git-config" "${SANDBOX}/results"; do
    if [[ -e "${retry_target}" ]] && grep -rnqF "${retry_tok}" "${retry_target}" 2>/dev/null; then
      retry_leaked=1
    fi
  done
  assert_eq "T-15g DEBUG=true zero token leak across log/git-config/results" "0" "${retry_leaked}"

  # T-15h: Token-echo redaction (exec_action DEBUG=false, DEBUG=true, and CR/LF secret trailing chars)
  local h_label h_dbg h_raw_tok h_bare_tok h_fail_cnt h_leaked h_target
  for h_label in plain debug crlf; do
    case "${h_label}" in
      plain) h_dbg="false"; h_bare_tok="secret_echo_plain_123"; h_raw_tok="${h_bare_tok}"; h_fail_cnt=1 ;;
      debug) h_dbg="true"; h_bare_tok="secret_echo_dbg_456"; h_raw_tok="${h_bare_tok}"; h_fail_cnt=1 ;;
      crlf)  h_dbg="true"; h_bare_tok="secret_echo_crlf_789"; h_raw_tok="${h_bare_tok}"$'\r\n'; h_fail_cnt=3 ;;
    esac
    setup_sandbox "t15h_echo_redact_${h_label}"
    reset_driver_knobs
    SCENARIO_DEBUG="${h_dbg}"
    SCENARIO_GITHUB_TOKEN="${h_raw_tok}"
    sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
    write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
    write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

    EXPECTED_GITHUB_TOKEN="${h_raw_tok}" STUB_GIT_CLONE_ECHO_TOKEN=1 \
      STUB_GIT_CLONE_FAIL_COUNT="${h_fail_cnt}" run_step_get_info
    assert_contains "T-15h (${h_label}) logs [REDACTED]" "[REDACTED]" "$(cat "${SANDBOX}/get-info.log")"
    h_leaked=0
    for h_target in "${SANDBOX}/get-info.log" "${SANDBOX}/captured-git-config" "${SANDBOX}/results"; do
      if [[ -e "${h_target}" ]] && grep -rnqF "${h_bare_tok}" "${h_target}" 2>/dev/null; then
        h_leaked=1
      fi
    done
    assert_eq "T-15h (${h_label}) zero bare token leak across log/git-config/results" "0" "${h_leaked}"
  done

  # T-15h (unit): record_warn/record_error CR/LF-safe token redaction
  setup_sandbox "t15h_warn_err_crlf_unit"
  extract_step_functions_and_traps "${EXTRACTED_DIR}/step-get-info.sh" "${SANDBOX}/funcs.sh" "${SANDBOX}/traps.sh"
  mkdir -p "${SANDBOX}/unit-results"
  local crlf_unit_tok="secret_unit_crlf_999"
  (
    export TEKTON_RESULTS_DIR="${SANDBOX}/unit-results"
    WARN_LOG=() ERROR_LOG=() FINAL_EXIT_CODE=""
    github_token="${crlf_unit_tok}"$'\r\n'
    source "${SANDBOX}/funcs.sh"
    record_warn "warn auth=${crlf_unit_tok}"
    record_error "err auth=${crlf_unit_tok}"
  ) > "${SANDBOX}/unit-crlf.log" 2>&1
  assert_contains "T-15h (unit) record_warn redacted CR/LF token" "WARN: warn auth=[REDACTED]" "$(cat "${SANDBOX}/unit-crlf.log")"
  assert_contains "T-15h (unit) record_error redacted CR/LF token" "ERROR: err auth=[REDACTED]" "$(cat "${SANDBOX}/unit-crlf.log")"
  assert_not_contains "T-15h (unit) zero bare CR/LF token in log" "${crlf_unit_tok}" "$(cat "${SANDBOX}/unit-crlf.log")"
  assert_not_contains "T-15h (unit) zero bare CR/LF token in error-summary" "${crlf_unit_tok}" "$(cat "${SANDBOX}/unit-results/error-summary" 2>/dev/null || true)"

  # T-15i: Managed-failure best-effort headroom guards
  # (a) rem_fetch < 10 skip retry
  setup_sandbox "t15i_a_best_effort_retry_headroom"
  reset_driver_knobs
  SCENARIO_GETINFO_STEP_BUDGET_SECS="13"
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "False" "" "empty" "timeout_attempts" "Failed"

  STUB_GIT_FBC_FETCH_SLEEP_SECS=5 STUB_GIT_FBC_FETCH_FAIL_COUNT=2 run_step_get_info
  assert_eq "T-15i.a best-effort retry headroom exits 1" "1" "${GET_INFO_EXIT}"
  assert_eq "T-15i.a best-effort made only 1 fetch attempt" "1" "$(cat "${SANDBOX}/git-fetch-fbc-attempts")"
  assert_contains "T-15i.a logs retry headroom skip warning" "Skipping best-effort cnv-fbc fetch retry (insufficient headroom" "$(cat "${SANDBOX}/get-info.log")"

  # (b) fetch_to < 3 guard in extracted load_fbc_updated_image best-effort (0 fetches)
  setup_sandbox "t15i_b_best_effort_initial_headroom"
  extract_step_functions_and_traps "${EXTRACTED_DIR}/step-get-info.sh" "${SANDBOX}/funcs.sh" "${SANDBOX}/traps.sh"
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  local t15ib_rc=0
  set +e
  (
    export PATH="${SANDBOX}/bin:${PATH}"
    export SANDBOX="${SANDBOX}"
    export BARE_FBC_REPO="${BARE_FBC_REPO}"
    export GIT_CONFIG_GLOBAL="${GIT_CONFIG_GLOBAL}"
    export GIT_CONFIG_NOSYSTEM=1
    export TEKTON_RESULTS_DIR="${TEKTON_RESULTS_DIR}"
    SCRIPT_START=$(date +%s)
    STEP_DEADLINE=$(( SCRIPT_START + 2 ))
    WARN_LOG=() ERROR_LOG=() FINAL_EXIT_CODE=""
    GIT_REPO_SCHEME_RE='^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\.git$'
    ALLOWED_GIT_REPO_RE='^https://github\.com/openshift-cnv/cnv-fbc(\.git)?$'
    GIT_SHA_RE='^[0-9a-f]{40}$'
    git_repo="${FIXTURE_FBC_REPO_URL}"
    git_commit="${sha}"
    cnv_version_raw="${GOLDEN_CNV_VERSION}"
    source "${SANDBOX}/funcs.sh"
    load_fbc_updated_image "best-effort"
  ) > "${SANDBOX}/t15ib.log" 2>&1
  t15ib_rc=$?
  set -e
  assert_eq "T-15i.b best-effort fetch_to<3 returns 1" "1" "${t15ib_rc}"
  assert_eq "T-15i.b best-effort made 0 fetch attempts" "0" "$(cat "${SANDBOX}/git-fetch-fbc-attempts")"
  assert_contains "T-15i.b logs initial headroom skip warning" "Skipping best-effort cnv-fbc fetch (insufficient headroom" "$(cat "${SANDBOX}/t15ib.log")"

  # T-15j: Static check for timeout/retry constants & shallow push-race sync
  local gi_script="${EXTRACTED_DIR}/step-get-info.sh"
  assert_contains "T-15j CLONE_TIMEOUT=60" "CLONE_TIMEOUT=60" "$(cat "${gi_script}")"
  assert_contains "T-15j FBC_FETCH_STRICT_TIMEOUT=60" "FBC_FETCH_STRICT_TIMEOUT=60" "$(cat "${gi_script}")"
  assert_contains "T-15j FBC_FETCH_BEST_EFFORT_TIMEOUT=30" "FBC_FETCH_BEST_EFFORT_TIMEOUT=30" "$(cat "${gi_script}")"
  assert_contains "T-15j CLONE_MAX_RETRIES=3" "CLONE_MAX_RETRIES=3" "$(cat "${gi_script}")"
  assert_contains "T-15j FBC_FETCH_STRICT_RETRIES=3" "FBC_FETCH_STRICT_RETRIES=3" "$(cat "${gi_script}")"
  assert_contains "T-15j FBC_FETCH_BEST_EFFORT_RETRIES=2" "FBC_FETCH_BEST_EFFORT_RETRIES=2" "$(cat "${gi_script}")"
  assert_contains "T-15j push-race sync uses git fetch --depth 1 origin main" "git fetch --depth 1 origin main" "$(cat "${gi_script}")"
}

scenario_t15_clone_and_fbc_fetch_retries() {
  begin_scenario "T-15: Given payload clone/shallow-race, cnv-fbc fetch faults, token echo, & headroom guards, contracts hold"

  run_t15_clone_cases
  run_t15_shallow_race_cases
  run_t15_fbc_fetch_cases
  run_t15_security_and_static_cases
}
