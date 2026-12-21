# tests/lib/scenarios_acceptance.sh
# Layer 1 ATDD scenarios T-1 through T-6 (incl. T-2c, T-3b, T-5b, T-5c, T-5d, T-5e).

scenario_t1_valid_stage_and_allowlist() {
  begin_scenario "T-1: Given ManagedPipelineProcessed=True stage v4.21.29.rhel9-9 (explicit & empty RELEASE + foreign_repo)"

  # T-1a: Explicit namespace/name SNAPSHOT & RELEASE with default budgets unset
  setup_sandbox "t1a_explicit_release"
  reset_driver_knobs
  local sha
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  SCENARIO_PIPELINERUN_NAME="final-t1a"
  run_step_get_info

  assert_eq "T-1a step-get-info exits 0" "0" "${GET_INFO_EXIT}"
  assert_result_eq "T-1a skip-reason" "skip-reason" "none"
  assert_result_eq "T-1a application" "application" "${GOLDEN_APPLICATION}"
  assert_result_eq "T-1a component" "component" "${GOLDEN_COMPONENT}"
  assert_result_eq "T-1a release-name" "release-name" "${GOLDEN_RELEASE_ID}"
  assert_result_eq "T-1a channel" "channel" "${GOLDEN_CHANNEL}"
  assert_result_eq "T-1a hco-bundle-version" "hco-bundle-version" "${GOLDEN_BUNDLE_VERSION}"
  assert_ne "T-1a payload pushed to stage lane" "" "$(read_pushed_payload "v4-21/lanes/candidate/stage/payload.yaml")"
  assert_contains "T-1a get-info EXECUTION SUMMARY" "EXECUTION SUMMARY" "$(cat "${SANDBOX}/get-info.log")"
  assert_contains "T-1a get-info OK count" "OK:" "$(cat "${SANDBOX}/get-info.log")"

  # T-1b: Empty RELEASE="" fallback (sorts by creationTimestamp, filters by snapshot & releasePlan)
  setup_sandbox "t1b_empty_release"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  SCENARIO_RELEASE=""
  UNSET_GITHUB_USERNAME="1"
  SCENARIO_PIPELINERUN_NAME="final-t1b"
  run_step_get_info

  assert_eq "T-1b empty RELEASE fallback exits 0" "0" "${GET_INFO_EXIT}"
  assert_result_eq "T-1b resolved latest matching release-name" "release-name" "${GOLDEN_RELEASE_ID}"
  assert_contains "T-1b empty github_username warns fallback author" "fbc-post-release" "$(cat "${SANDBOX}/get-info.log")"

  # T-1c: Foreign-org git_repo rejected by allowed_git_repo_re allowlist
  setup_sandbox "t1c_foreign_repo"
  reset_driver_knobs
  sha="0123456789abcdef0123456789abcdef01234567"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "https://github.com/other-org/cnv-fbc" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  run_step_get_info
  assert_eq "T-1c foreign_repo exits 1" "1" "${GET_INFO_EXIT}"
  assert_contains "T-1c error-summary mentions git_repo not in allowlist" "git_repo not in allowlist" "$(read_result_file "error-summary")"
  assert_eq "T-1c zero cnv-fbc fetches" "0" "$(git_op_count "fetch:fbc")"
  assert_eq "T-1c zero payload clones" "0" "$(git_op_count "clone:payload")"

  # T-1d: Snapshot with invalid application / component names normalized to "unknown" (CR-H1)
  setup_sandbox "t1d_invalid_app_comp"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "dummy" "dummy" "dummy" "dummy")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "bad app;rm" "Bad_Comp,tag" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  run_step_get_info
  assert_eq "T-1d dummy with invalid app/comp exits 0" "0" "${GET_INFO_EXIT}"
  assert_result_eq "T-1d invalid application normalized to unknown" "application" "unknown"
  assert_result_eq "T-1d invalid component normalized to unknown" "component" "unknown"
}

scenario_t2_valid_production_channels() {
  begin_scenario "T-2: Given ManagedPipelineProcessed=True production (stable v5.0.0.rhel9-119, dev-preview v5.0.0-1, & T-2c candidate v4.21.29.rhel9-9)"

  # T-2a: production + stable
  setup_sandbox "t2a_prod_stable"
  reset_driver_knobs
  SCENARIO_CNV_VERSION="v5.0"
  SCENARIO_ENVIRONMENT="production"
  SCENARIO_SNAPSHOT="cnv-fbc-tenant/cnv-fbc-v5-0-prod-snap"
  SCENARIO_RELEASE="cnv-fbc-tenant/cnv-fbc-v5-0-prod-rel"
  SCENARIO_RELEASEPLAN_ID="cnv-fbc-v5-0-index-releaseplan-prod"
  SCENARIO_PIPELINERUN_NAME="final-t2a"

  local sha
  sha="$(seed_fbc_commit "v5.0" "stable" "${GOLDEN_IMAGE_SHA}" "v5.0.0.rhel9-119" "https://example.com/b1")"
  write_snapshot_fixture "cnv-fbc-v5-0-prod-snap" "cnv-fbc-v5-0-prod" "cnv-fbc-v5-0" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "cnv-fbc-v5-0-prod-rel" "cnv-fbc-v5-0-prod-snap" "${SCENARIO_RELEASEPLAN_ID}" "v5.0" "True" "quay.io/redhat/idx:v5.0" "keyed"

  run_step_get_info

  assert_eq "T-2a get-info exits 0" "0" "${GET_INFO_EXIT}"
  assert_ne "T-2a prod stable payload pushed" "" "$(read_pushed_payload "v5-0/lanes/stable/verify-production-release/payload.yaml")"
  assert_result_eq "T-2a channel" "channel" "stable"
  assert_result_eq "T-2a hco-bundle-version" "hco-bundle-version" "v5.0.0.rhel9-119"

  # T-2b: production + dev-preview
  setup_sandbox "t2b_prod_devpreview"
  reset_driver_knobs
  SCENARIO_CNV_VERSION="v5.0"
  SCENARIO_ENVIRONMENT="production"
  SCENARIO_SNAPSHOT="cnv-fbc-tenant/cnv-fbc-v5-0-dp-snap"
  SCENARIO_RELEASE="cnv-fbc-tenant/cnv-fbc-v5-0-dp-rel"
  SCENARIO_RELEASEPLAN_ID="cnv-fbc-v5-0-index-releaseplan-prod"
  SCENARIO_PIPELINERUN_NAME="final-t2b"

  sha="$(seed_fbc_commit "v5.0" "dev-preview" "${GOLDEN_IMAGE_SHA}" "v5.0.0-1" "https://example.com/b2")"
  write_snapshot_fixture "cnv-fbc-v5-0-dp-snap" "cnv-fbc-v5-0-prod" "cnv-fbc-v5-0" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "cnv-fbc-v5-0-dp-rel" "cnv-fbc-v5-0-dp-snap" "${SCENARIO_RELEASEPLAN_ID}" "v5.0" "True" "quay.io/redhat/idx:v5.0" "keyed"

  run_step_get_info

  assert_eq "T-2b get-info exits 0" "0" "${GET_INFO_EXIT}"
  assert_ne "T-2b prod dev-preview payload pushed" "" "$(read_pushed_payload "v5-0/lanes/dev-preview/verify-production-release/payload.yaml")"
  assert_result_eq "T-2b channel" "channel" "dev-preview"
  assert_result_eq "T-2b hco-bundle-version" "hco-bundle-version" "v5.0.0-1"

  # T-2c: production + candidate
  setup_sandbox "t2c_prod_candidate"
  reset_driver_knobs
  SCENARIO_CNV_VERSION="v4.21"
  SCENARIO_ENVIRONMENT="production"
  SCENARIO_SNAPSHOT="cnv-fbc-tenant/cnv-fbc-v4-21-cand-snap"
  SCENARIO_RELEASE="cnv-fbc-tenant/cnv-fbc-v4-21-cand-rel"
  SCENARIO_RELEASEPLAN_ID="cnv-fbc-v4-21-index-releaseplan-prod"
  SCENARIO_PIPELINERUN_NAME="final-t2c"

  sha="$(seed_fbc_commit "v4.21" "candidate" "${GOLDEN_IMAGE_SHA}" "v4.21.29.rhel9-9" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "cnv-fbc-v4-21-cand-snap" "cnv-fbc-v4-21-prod" "cnv-fbc-v4-21" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "cnv-fbc-v4-21-cand-rel" "cnv-fbc-v4-21-cand-snap" "${SCENARIO_RELEASEPLAN_ID}" "v4.21" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"

  run_step_get_info

  assert_eq "T-2c get-info exits 0" "0" "${GET_INFO_EXIT}"
  assert_ne "T-2c prod candidate payload pushed" "" "$(read_pushed_payload "v4-21/lanes/candidate/verify-production-release/payload.yaml")"
  assert_result_eq "T-2c channel" "channel" "candidate"
  assert_result_eq "T-2c hco-bundle-version" "hco-bundle-version" "v4.21.29.rhel9-9"
}

scenario_t3_and_t3b_all_dummy_skip() {
  begin_scenario "T-3: Given ManagedPipelineProcessed=True and all-4 dummy updated_image.yaml (with & without github_token)"

  for variant in "with_token" "no_token"; do
    setup_sandbox "t3_${variant}"
    reset_driver_knobs
    SCENARIO_CNV_VERSION="v5.0"
    SCENARIO_ENVIRONMENT="production"
    SCENARIO_SNAPSHOT="cnv-fbc-tenant/cnv-fbc-v5-0-prod-20261126-084222-000"
    SCENARIO_RELEASE="cnv-fbc-tenant/cnv-fbc-v5-0-prod-20261126-084222-000-9ff6364-2fk4x"
    SCENARIO_RELEASEPLAN_ID="cnv-fbc-v5-0-index-releaseplan-prod"
    if [[ "${variant}" == "no_token" ]]; then
      UNSET_GITHUB_TOKEN="1"
    fi

    local sha
    sha="$(seed_fbc_commit "v5.0" "dummy" "dummy" "dummy" "dummy")"
    write_snapshot_fixture "cnv-fbc-v5-0-prod-20261126-084222-000" "cnv-fbc-v5-0-prod" "cnv-fbc-v5-0" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
    write_release_fixtures "cnv-fbc-v5-0-prod-20261126-084222-000-9ff6364-2fk4x" "cnv-fbc-v5-0-prod-20261126-084222-000" "${SCENARIO_RELEASEPLAN_ID}" "v5.0" "True" "quay.io/redhat/idx:v5.0" "keyed"

    run_step_get_info

    assert_eq "T-3 (${variant}) get-info exits 0" "0" "${GET_INFO_EXIT}"
    assert_result_eq "T-3 (${variant}) skip-reason=dummy-bundle" "skip-reason" "dummy-bundle"
    assert_result_eq "T-3 (${variant}) channel=unknown" "channel" "unknown"
    assert_result_eq "T-3 (${variant}) hco-bundle-version=unknown" "hco-bundle-version" "unknown"
    assert_result_eq "T-3 (${variant}) application populated" "application" "cnv-fbc-v5-0-prod"
    assert_result_eq "T-3 (${variant}) component populated" "component" "cnv-fbc-v5-0"
    assert_result_eq "T-3 (${variant}) release-name populated" "release-name" "cnv-fbc-v5-0-prod-20261126-084222-000-9ff6364-2fk4x"
    assert_contains "T-3 (${variant}) WARN banner logged" "Catalog-only rebuild detected" "$(cat "${SANDBOX}/get-info.log")"
    assert_contains "T-3 (${variant}) ASCII WARNINGS tail logged" "=== WARNINGS (count=" "$(cat "${SANDBOX}/get-info.log")"
    assert_eq "T-3 (${variant}) zero payload clones" "0" "$(git_op_count "clone:payload")"
    assert_eq "T-3 (${variant}) zero curl calls" "0" "$(curl_call_count)"
    assert_eq "T-3 (${variant}) Slack when: evaluates false on Succeeded" "false" "$(evaluate_slack_when_gate "${PIPELINE_FILE}" "Succeeded")"
  done

  begin_scenario "T-3b: Given ManagedPipelineProcessed=True, all-4 dummy, and Release .status.artifacts lacking index_image"
  setup_sandbox "t3b_dummy_no_index_image"
  reset_driver_knobs
  SCENARIO_CNV_VERSION="v5.0"
  SCENARIO_ENVIRONMENT="production"
  local sha3b
  sha3b="$(seed_fbc_commit "v5.0" "dummy" "dummy" "dummy" "dummy")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "cnv-fbc-v5-0-prod" "cnv-fbc-v5-0" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha3b}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "v5.0" "True" "" "empty"

  run_step_get_info
  assert_eq "T-3b get-info exits 0 without index_image" "0" "${GET_INFO_EXIT}"
  assert_result_eq "T-3b skip-reason=dummy-bundle" "skip-reason" "dummy-bundle"
  assert_result_eq "T-3b channel=unknown" "channel" "unknown"
  assert_result_eq "T-3b hco-bundle-version=unknown" "hco-bundle-version" "unknown"
  assert_result_eq "T-3b error-summary is empty" "error-summary" ""
  assert_not_contains "T-3b zero ERROR lines" "ERROR:" "$(cat "${SANDBOX}/get-info.log")"
  assert_eq "T-3b zero payload clones" "0" "$(git_op_count "clone:payload")"
}

run_t4_error_case() {
  local label="$1" expected_err_re="$2"
  run_step_get_info
  assert_eq "T-4 (${label}) exits 1" "1" "${GET_INFO_EXIT}"
  assert_contains "T-4 (${label}) has === ERRORS (exit=1)" "=== ERRORS (exit=1)" "$(cat "${SANDBOX}/get-info.log")"
  assert_result_nonempty_under_200 "T-4 (${label}) error-summary" "error-summary"
  assert_matches "T-4 (${label}) error-summary matches guard '${expected_err_re}'" "${expected_err_re}" "$(read_result_file "error-summary")"
  assert_result_eq "T-4 (${label}) skip-reason=none" "skip-reason" "none"
}

scenario_t4_metadata_and_input_validation() {
  begin_scenario "T-4: Given seeded fixtures with malformed metadata, unanchored image/url, bad K8s inputs, empty index_image, or bad git URL/SHA"

  local sha
  # 1. Partial dummy
  setup_sandbox "t4_partial_dummy"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "candidate" "dummy" "dummy" "dummy")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"
  run_t4_error_case "partial_dummy" "dummy"

  # 2. Missing updated_image.yaml
  setup_sandbox "t4_missing_file"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "candidate" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}" "true")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"
  run_t4_error_case "missing_updated_image_yaml" "updated_image\.yaml"

  # 3a. Missing @sha256: digest
  setup_sandbox "t4_no_sha256"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "candidate" "registry.redhat.io/cnv/hco-bundle:v4.21.29" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"
  run_t4_error_case "missing_sha256_digest" "(Bundle image|image_sha|@sha256)"

  # 3b. Unanchored @sha256: image lacking registry/repo prefix (CR-L1)
  setup_sandbox "t4_unanchored_sha256"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "candidate" "@sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"
  run_t4_error_case "unanchored_sha256_image" "(Bundle image|image_sha|@sha256)"
  assert_eq "T-4 (unanchored_sha256_image) zero payload clones" "0" "$(git_op_count "clone:payload")"

  # 3c. Non-https:// hco-bundle-url (CR-L1)
  setup_sandbox "t4_http_bundle_url"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "candidate" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "http://brewweb.example.com/build")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"
  run_t4_error_case "non_https_bundle_url" "(hco-bundle-url|hco_bundle_url|https://)"
  assert_eq "T-4 (non_https_bundle_url) zero payload clones" "0" "$(git_op_count "clone:payload")"

  # 3d. Bare non-URL / non-OCI hco-bundle-url (CR2-H1)
  setup_sandbox "t4_bare_invalid_bundle_url"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "candidate" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "not-a-url-or-image")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"
  run_t4_error_case "bare_invalid_bundle_url" "(hco-bundle-url|hco_bundle_url)"
  assert_eq "T-4 (bare_invalid_bundle_url) zero payload clones" "0" "$(git_op_count "clone:payload")"

  # 4. Invalid channel
  setup_sandbox "t4_bad_channel"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "unknown" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"
  run_t4_error_case "invalid_channel_unknown" "channel"

  # 5. Pre-K8s input validations with seeded valid fixtures & 0 kubectl calls (CR-H5)
  local input_specs=(
    "cnv_ver|4.21|CNV_VERSION"
    "snap_escape|ns/../escape|SNAPSHOT"
    "snap_slashes|bad/extra/slash|SNAPSHOT"
    "rel_escape|ns/../bad-rel|RELEASE"
    "rp_invalid|Bad_RP!|RELEASEPLAN_ID"
    "pr_invalid|Bad_PR!|PIPELINERUN_NAME"
    "env_invalid|staging|ENVIRONMENT"
  )
  local in_spec in_kind in_val in_re
  for in_spec in "${input_specs[@]}"; do
    IFS='|' read -r in_kind in_val in_re <<< "${in_spec}"
    setup_sandbox "t4_in_${in_kind}"
    reset_driver_knobs
    sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
    write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
    write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"
    case "${in_kind}" in
      cnv_ver) SCENARIO_CNV_VERSION="${in_val}" ;;
      snap_*) SCENARIO_SNAPSHOT="${in_val}" ;;
      rel_*) SCENARIO_RELEASE="${in_val}" ;;
      rp_*) SCENARIO_RELEASEPLAN_ID="${in_val}" ;;
      pr_*) SCENARIO_PIPELINERUN_NAME="${in_val}" ;;
      env_*) SCENARIO_ENVIRONMENT="${in_val}" ;;
    esac
    run_t4_error_case "${in_kind}" "${in_re}"
    assert_eq "T-4 (${in_kind}) zero pre-K8s kubectl calls" "0" "$(kubectl_call_count)"
  done

  # 6. Non-dummy bundle with empty/null index_image (Step 2.5 strict gate)
  setup_sandbox "t4_empty_index_image"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "candidate" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "" "null_val"
  run_t4_error_case "non_dummy_null_index_image" "index_image"
  assert_eq "T-4 (non_dummy_null_index_image) zero payload clones" "0" "$(git_op_count "clone:payload")"

  # 7. Invalid git_commit & invalid git_repo scheme
  setup_sandbox "t4_bad_git_sha"
  reset_driver_knobs
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "not-a-sha"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"
  run_t4_error_case "invalid_git_commit" "git_commit"
  assert_eq "T-4 (invalid_git_commit) zero fbc fetches" "0" "$(git_op_count "fetch:fbc")"

  setup_sandbox "t4_bad_git_url"
  reset_driver_knobs
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "git://local/repo" "0123456789abcdef0123456789abcdef01234567"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"
  run_t4_error_case "invalid_git_url" "git_repo"
  assert_eq "T-4 (invalid_git_url) zero fbc fetches" "0" "$(git_op_count "fetch:fbc")"

  # 8. Explicit RELEASE CR cross-check against SNAPSHOT & RELEASEPLAN_ID (CR2-L2)
  setup_sandbox "t4_mismatched_release_snap"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "mismatched-other-snap" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"
  run_t4_error_case "mismatched_release_snap" "Release"
  assert_contains "T-4 (mismatched_release_snap) error-summary mentions mismatch" "mismatch" "$(read_result_file "error-summary" | tr '[:upper:]' '[:lower:]')"
  assert_eq "T-4 (mismatched_release_snap) zero payload clones" "0" "$(git_op_count "clone:payload")"

  setup_sandbox "t4_mismatched_release_rp"
  reset_driver_knobs
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "mismatched-other-rp" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"
  run_t4_error_case "mismatched_release_rp" "Release"
  assert_contains "T-4 (mismatched_release_rp) error-summary mentions mismatch" "mismatch" "$(read_result_file "error-summary" | tr '[:upper:]' '[:lower:]')"
  assert_eq "T-4 (mismatched_release_rp) zero payload clones" "0" "$(git_op_count "clone:payload")"

  # 9. K8s RBAC failure (run_capture record_warn stderr path) & unmatched empty RELEASE lookup (CR2-L5)
  setup_sandbox "t4_kubectl_rbac_fail"
  reset_driver_knobs
  MOCK_KUBECTL_ALL_FAIL="1" run_t4_error_case "kubectl_rbac_fail" "Snapshot"
  assert_contains "T-4 (kubectl_rbac_fail) emits === WARNINGS tail" "=== WARNINGS" "$(cat "${SANDBOX}/get-info.log")"
  assert_contains "T-4 (kubectl_rbac_fail) routes RBAC denied stderr via record_warn" "RBAC denied" "$(cat "${SANDBOX}/get-info.log")"

  setup_sandbox "t4_unmatched_empty_release"
  reset_driver_knobs
  SCENARIO_RELEASE=""
  SCENARIO_RELEASEPLAN_ID="unmatched-rp"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "0123456789abcdef0123456789abcdef01234567"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${GOLDEN_INDEX_IMAGE}" "keyed"
  run_t4_error_case "unmatched_empty_release" "No matching Release"
}

scenario_t5_managed_failures_and_subcases() {
  begin_scenario "T-5: Given ManagedPipelineProcessed=False stage v4.21 (final-l6jcf attempts, empty attempts, & no github_token)"

  local snap_id="cnv-fbc-v4-21-20261125-112224-000"
  local rel_id="cnv-fbc-v4-21-20261125-112224-000-d4c08c0-74t4l"

  setup_sandbox "t5_managed_failed_stage"
  reset_driver_knobs
  SCENARIO_SNAPSHOT="cnv-fbc-tenant/${snap_id}"
  SCENARIO_RELEASE="cnv-fbc-tenant/${rel_id}"
  SCENARIO_PIPELINERUN_NAME="final-l6jcf"
  local sha
  sha="$(seed_fbc_commit "v4.21" "candidate" "${GOLDEN_IMAGE_SHA}" "v4.21.29.rhel9-9" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${snap_id}" "cnv-fbc-v4-21" "cnv-fbc-v4-21" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${rel_id}" "${snap_id}" "${GOLDEN_RELEASEPLAN_ID}" "v4.21" "False" "" "empty" "timeout_attempts" "Managed pipeline timed out"

  run_step_get_info
  run_finally_slack

  assert_eq "T-5 get-info exits 1" "1" "${GET_INFO_EXIT}"
  assert_result_eq "T-5 application" "application" "cnv-fbc-v4-21"
  assert_result_eq "T-5 component" "component" "cnv-fbc-v4-21"
  assert_result_eq "T-5 release-name" "release-name" "${rel_id}"
  assert_result_eq "T-5 channel" "channel" "candidate"
  assert_result_eq "T-5 hco-bundle-version" "hco-bundle-version" "v4.21.29.rhel9-9"
  assert_result_eq "T-5 release-failed=release-failed" "release-failed" "release-failed"
  assert_result_eq "T-5 skip-reason=none" "skip-reason" "none"
  assert_result_nonempty_under_200 "T-5 error-summary" "error-summary"
  assert_contains "T-5 error-summary has PipelineRunTimeout" "PipelineRunTimeout" "$(read_result_file "error-summary")"
  assert_eq "T-5 Slack when: fires on release-failed" "true" "$(evaluate_slack_when_gate "${PIPELINE_FILE}" "Failed" "release-failed")"

  assert_eq "T-5 Slack exits 0" "0" "${SLACK_EXIT}"
  assert_eq "T-5 Slack POST count" "1" "$(slack_post_count)"
  local sl_txt
  sl_txt="$(last_slack_text)"
  assert_contains "T-5 Slack has *Bundle:*" "*Bundle:*" "${sl_txt}"
  assert_contains "T-5 Slack has *Channel:*" "*Channel:*" "${sl_txt}"
  assert_contains "T-5 Slack has *Reason:*" "*Reason:*" "${sl_txt}"
  assert_contains "T-5 Slack includes failure reason" "PipelineRunTimeout" "${sl_txt}"

  # T-5 empty managedPipelineAttempts fallback + github_token unset
  setup_sandbox "t5_empty_attempts_notoken"
  reset_driver_knobs
  SCENARIO_SNAPSHOT="cnv-fbc-tenant/${snap_id}"
  SCENARIO_RELEASE="cnv-fbc-tenant/${rel_id}"
  UNSET_GITHUB_TOKEN="1"
  sha="$(seed_fbc_commit "v4.21" "candidate" "${GOLDEN_IMAGE_SHA}" "v4.21.29.rhel9-9" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${snap_id}" "cnv-fbc-v4-21" "cnv-fbc-v4-21" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${rel_id}" "${snap_id}" "${GOLDEN_RELEASEPLAN_ID}" "v4.21" "False" "" "empty" "empty_attempts" "ReleaseValidationFailed: missing RPA"
  run_step_get_info
  assert_eq "T-5 (empty attempts + no github_token) exits 1" "1" "${GET_INFO_EXIT}"
  assert_contains "T-5 condition message fallback & no github_token error" "ReleaseValidationFailed" "$(read_result_file "error-summary")"

  # T-5d: Malformed git_commit during ManagedPipelineProcessed=False
  begin_scenario "T-5d: Given ManagedPipelineProcessed=False with malformed git_commit / unreachable git_repo"
  setup_sandbox "t5d_bad_git_managed_fail"
  reset_driver_knobs
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "https://github.com/other-org/missing" "bad-sha"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "v4.21" "False" "" "empty" "timeout_attempts" "Failed"
  run_step_get_info
  assert_eq "T-5d exits 1" "1" "${GET_INFO_EXIT}"
  assert_contains "T-5d logs WARN on bad git metadata" "WARN:" "$(cat "${SANDBOX}/get-info.log")"
  assert_result_eq "T-5d channel stays unknown" "channel" "unknown"
  assert_result_eq "T-5d hco-bundle-version stays unknown" "hco-bundle-version" "unknown"
  assert_eq "T-5d zero curl calls" "0" "$(curl_call_count)"
  assert_contains "T-5d preserves managed failure error-summary" "PipelineRunTimeout" "$(read_result_file "error-summary")"

  # T-5e: ManagedPipelineProcessed=False + production + stable + non-dummy
  begin_scenario "T-5e: Given ManagedPipelineProcessed=False + production + stable + non-dummy"
  setup_sandbox "t5e_prod_stable_fail"
  reset_driver_knobs
  SCENARIO_CNV_VERSION="v5.0"
  SCENARIO_ENVIRONMENT="production"
  sha="$(seed_fbc_commit "v5.0" "stable" "${GOLDEN_IMAGE_SHA}" "v5.0.0.rhel9-119" "https://example.com/b1")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "cnv-fbc-v5-0-prod" "cnv-fbc-v5-0" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "v5.0" "False" "" "empty" "timeout_attempts" "Failed"
  run_step_get_info
  assert_eq "T-5e exits 1" "1" "${GET_INFO_EXIT}"
  assert_result_eq "T-5e release-failed=release-failed" "release-failed" "release-failed"
  assert_result_eq "T-5e channel=stable" "channel" "stable"
  assert_result_eq "T-5e hco-bundle-version=v5.0.0.rhel9-119" "hco-bundle-version" "v5.0.0.rhel9-119"
  assert_contains "T-5e preserves managed failure error-summary" "PipelineRunTimeout" "$(read_result_file "error-summary")"
}

scenario_t6_managed_failed_with_dummy() {
  begin_scenario "T-6: Given ManagedPipelineProcessed=False in production with all-4 dummy updated_image.yaml"

  setup_sandbox "t6_managed_failed_dummy"
  reset_driver_knobs
  SCENARIO_CNV_VERSION="v5.0"
  SCENARIO_ENVIRONMENT="production"
  local sha
  sha="$(seed_fbc_commit "v5.0" "dummy" "dummy" "dummy" "dummy")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "cnv-fbc-v5-0-prod" "cnv-fbc-v5-0" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "v5.0" "False" "" "empty" "timeout_attempts" "Failed"

  run_step_get_info
  run_finally_slack

  assert_eq "T-6 get-info exits 1" "1" "${GET_INFO_EXIT}"
  assert_result_eq "T-6 release-failed=release-failed" "release-failed" "release-failed"
  assert_result_eq "T-6 skip-reason stays none" "skip-reason" "none"
  assert_result_eq "T-6 channel stays unknown" "channel" "unknown"
  assert_result_eq "T-6 hco-bundle-version stays unknown" "hco-bundle-version" "unknown"
  assert_result_nonempty_under_200 "T-6 error-summary populated" "error-summary"
  assert_eq "T-6 Slack exits 0" "0" "${SLACK_EXIT}"
  assert_eq "T-6 Slack fires 1 POST" "1" "$(slack_post_count)"
}
