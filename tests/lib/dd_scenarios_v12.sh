# tests/lib/dd_scenarios_v12.sh
# Layer 1 ATDD scenarios T-7a..T-7d for datadog/send-datadog-notification.yaml v1.2 (VMER-2649).

run_v12_scenarios() {
  # ----------------------------------------------------------------------------
  # T-7a: TaskRun.status.results["error-summary"] extraction & precedence
  # ----------------------------------------------------------------------------
  echo "# T-7a: TaskRun.status.results[error-summary] extraction & precedence"
  setup_case_env "t7a_1_error_summary_failed"
  cat > "${CASE_TMP}/fixture-pipelinerun.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "fbc-post-release-v4-21-err1",
    "namespace": "v4-21-openshift-virtualization-tenant",
    "labels": {
      "appstudio.openshift.io/application": "cnv-fbc-v4-21",
      "appstudio.openshift.io/component": "cnv-fbc-v4-21"
    }
  },
  "spec": {"params": []},
  "status": {"conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "Tasks Completed: 0 (Failed: 1, Cancelled 0), Skipped: 0"}]}
}
EOF
  cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {"name": "fbc-post-release-v4-21-err1-get-info", "labels": {"tekton.dev/pipelineTask": "get-info"}},
      "status": {
        "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "\"step-get-info\" exited with code 1"}],
        "steps": [{"name": "get-info", "terminated": {"exitCode": 1, "reason": "Error"}}],
        "results": [
          {"name": "error-summary", "value": "Managed release failed: Failed in verify-conforma/assert (managed-pr-1)"}
        ]
      }
    }
  ]
}
EOF
  run_notification_task "fbc-post-release" "Failed" "fbc-post-release-v4-21-err1" "v4-21-openshift-virtualization-tenant"
  assert_eq "T-7a-1 exits 0" "0" "${LAST_RUN_EXIT}"
  assert_meta_jq '.failureReason == "Managed release failed: Failed in verify-conforma/assert (managed-pr-1)"' \
    "T-7a-1 .failureReason prefers failed TaskRun error-summary over generic exit message"
  if [[ -s "${CASE_TMP}/captured-dd-payload.json" ]] && python3 -c '
import json, re, sys
t = json.load(open(sys.argv[1], encoding="utf-8")).get("text", "")
ok = bool(re.search(r"### Failure Details.*?\|\s*\*\*Log\*\*\s*\|[^\n]*Managed release failed: Failed in verify-conforma/assert \(managed-pr-1\)", t, re.DOTALL))
sys.exit(0 if ok else 1)
' "${CASE_TMP}/captured-dd-payload.json"; then
    pass "T-7a-1 single-task Failure Details Log row contains error-summary"
  else
    fail "T-7a-1 single-task Failure Details Log row missing error-summary"
  fi

  setup_case_env "t7a_2_error_summary_completed_fallback"
  cp "${WORK_ROOT}/t7a_1_error_summary_failed/fixture-pipelinerun.json" "${CASE_TMP}/fixture-pipelinerun.json"
  cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {"name": "tr-pre-check", "labels": {"tekton.dev/pipelineTask": "pre-check"}},
      "status": {
        "conditions": [{"type": "Succeeded", "status": "True", "reason": "Succeeded"}],
        "results": [{"name": "error-summary", "value": "Pre-check degraded: catalog index timeout"}]
      }
    },
    {
      "metadata": {"name": "tr-push", "labels": {"tekton.dev/pipelineTask": "push-payload"}},
      "status": {
        "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "\"step-push\" exited with code 1"}],
        "steps": [{"name": "push", "terminated": {"exitCode": 1, "reason": "Error"}}],
        "results": []
      }
    }
  ]
}
EOF
  run_notification_task "fbc-post-release" "Failed" "fbc-post-release-v4-21-err1" "v4-21-openshift-virtualization-tenant"
  assert_eq "T-7a-2 exits 0" "0" "${LAST_RUN_EXIT}"
  assert_meta_jq '.failureReason == "Pre-check degraded: catalog index timeout"' \
    "T-7a-2 .failureReason falls back to completed child TaskRun error-summary"

  setup_case_env "t7a_3_error_summary_empty_fallback"
  cp "${WORK_ROOT}/t7a_1_error_summary_failed/fixture-pipelinerun.json" "${CASE_TMP}/fixture-pipelinerun.json"
  cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {"name": "tr-push-empty", "labels": {"tekton.dev/pipelineTask": "push-payload"}},
      "status": {
        "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "git push exit 128"}],
        "steps": [{"name": "push", "terminated": {"exitCode": 128, "reason": "Error"}}],
        "results": [{"name": "error-summary", "value": ""}]
      }
    }
  ]
}
EOF
  run_notification_task "fbc-post-release" "Failed" "fbc-post-release-v4-21-err1" "v4-21-openshift-virtualization-tenant"
  assert_eq "T-7a-3 exits 0" "0" "${LAST_RUN_EXIT}"
  assert_meta_jq '.failureReason | contains("git push exit 128")' \
    "T-7a-3 empty error-summary falls back to Task: message"

  setup_case_env "t7a_3b_error_summary_none_fallback"
  cp "${WORK_ROOT}/t7a_1_error_summary_failed/fixture-pipelinerun.json" "${CASE_TMP}/fixture-pipelinerun.json"
  cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {"name": "tr-push-none", "labels": {"tekton.dev/pipelineTask": "push-payload"}},
      "status": {
        "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "git push exit 128"}],
        "steps": [{"name": "push", "terminated": {"exitCode": 128, "reason": "Error"}}],
        "results": [{"name": "error-summary", "value": "none"}]
      }
    }
  ]
}
EOF
  run_notification_task "fbc-post-release" "Failed" "fbc-post-release-v4-21-err1" "v4-21-openshift-virtualization-tenant"
  assert_eq "T-7a-3b exits 0" "0" "${LAST_RUN_EXIT}"
  assert_meta_jq '.failureReason | contains("git push exit 128")' \
    "T-7a-3b 'none' error-summary falls back to Task: message"

  # T-7a-4 (C1-1, R1, C6-4): Precedence collision & completed error-summary vs specific failed message
  setup_case_env "t7a_4a_precedence_collision"
  cp "${WORK_ROOT}/t7a_1_error_summary_failed/fixture-pipelinerun.json" "${CASE_TMP}/fixture-pipelinerun.json"
  cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {"name": "tr-pre-check-warn", "labels": {"tekton.dev/pipelineTask": "pre-check"}},
      "status": {
        "conditions": [{"type": "Succeeded", "status": "True", "reason": "Succeeded"}],
        "results": [{"name": "error-summary", "value": "Non-fatal pre-check warning"}]
      }
    },
    {
      "metadata": {"name": "tr-get-info-fail", "labels": {"tekton.dev/pipelineTask": "get-info"}},
      "status": {
        "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "\"step-get-info\" exited with code 1"}],
        "steps": [{"name": "get-info", "terminated": {"exitCode": 1, "reason": "Error"}}],
        "results": [{"name": "error-summary", "value": "Managed release failed: real root cause"}]
      }
    }
  ]
}
EOF
  run_notification_task "fbc-post-release" "Failed" "fbc-post-release-v4-21-err1" "v4-21-openshift-virtualization-tenant"
  assert_eq "T-7a-4a exits 0" "0" "${LAST_RUN_EXIT}"
  assert_meta_jq '.failureReason == "Managed release failed: real root cause"' \
    "T-7a-4a failed TaskRun error-summary wins over earlier succeeded TaskRun error-summary"

  setup_case_env "t7a_4b_completed_no_override_specific_msg"
  cp "${WORK_ROOT}/t7a_1_error_summary_failed/fixture-pipelinerun.json" "${CASE_TMP}/fixture-pipelinerun.json"
  cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {"name": "tr-pre-check-warn", "labels": {"tekton.dev/pipelineTask": "pre-check"}},
      "status": {
        "conditions": [{"type": "Succeeded", "status": "True", "reason": "Succeeded"}],
        "results": [{"name": "error-summary", "value": "Non-fatal pre-check warning"}]
      }
    },
    {
      "metadata": {"name": "tr-push-specific", "labels": {"tekton.dev/pipelineTask": "push-payload"}},
      "status": {
        "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "git push exit 128"}],
        "steps": [{"name": "push", "terminated": {"exitCode": 128, "reason": "Error"}}],
        "results": []
      }
    }
  ]
}
EOF
  run_notification_task "fbc-post-release" "Failed" "fbc-post-release-v4-21-err1" "v4-21-openshift-virtualization-tenant"
  assert_eq "T-7a-4b exits 0" "0" "${LAST_RUN_EXIT}"
  assert_meta_jq '(.failureReason | contains("git push exit 128")) and (.failureReason | contains("Non-fatal pre-check warning") | not)' \
    "T-7a-4b completed TaskRun error-summary must not override specific failed TaskRun message"

  # ----------------------------------------------------------------------------
  # T-7b: _xt xtrace suppression around fetch_one_log() & enrichment under PARAM_DEBUG="true"
  # ----------------------------------------------------------------------------
  echo "# T-7b: xtrace suppression around fetch_one_log() under debug=true"
  setup_case_env "t7b_xtrace_fetch_one_log"
  cat > "${CASE_TMP}/fixture-pipelinerun.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "virt-operator-v4-21-xtrace",
    "namespace": "v4-21-openshift-virtualization-tenant",
    "labels": {
      "appstudio.openshift.io/application": "virt-operator-v4-21",
      "appstudio.openshift.io/component": "virt-operator-v4-21"
    }
  },
  "spec": {"params": []},
  "status": {"conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "build failed"}]}
}
EOF
  cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {"name": "tr-xtrace", "labels": {"tekton.dev/pipelineTask": "build-images"}},
      "status": {
        "podName": "pod-xtrace",
        "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "\"step-build\" exited with code 1"}],
        "steps": [{"name": "build", "terminated": {"exitCode": 1, "reason": "Error"}}]
      }
    }
  ]
}
EOF
  mkdir -p "${CASE_TMP}/fixture-logs/pod-xtrace"
  cat > "${CASE_TMP}/fixture-logs/pod-xtrace/step-build.log" <<'EOF'
RAW_LOG_UNIQUE_LINE_778899
{"token":"SEC_JSON_TOK_77","password":"SEC_JSON_PASS_88","api_key":"SEC_JSON_KEY_99"}
https://hooks.slack.com/services/T111/B222/SEC_SLACK_HOOK_333
eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJ1c2VyIn0.SEC_JWT_SIG_444
EOF
  run_notification_task "build-container" "Failed" "virt-operator-v4-21-xtrace" \
    "v4-21-openshift-virtualization-tenant" "" "" "" "true" "SUPER_SECRET_DD_KEY_12345"
  assert_eq "T-7b exits 0" "0" "${LAST_RUN_EXIT}"
  if grep -q '^+ ' "${CASE_TMP}/run-output.log"; then
    pass "T-7b xtrace active globally under debug=true"
  else
    fail "T-7b expected global set -x trace lines ('+ ') under debug=true"
  fi
  if [[ -s "${CASE_TMP}/captured-dd-payload.json" ]] && python3 -c '
import json, sys
t = json.load(open(sys.argv[1], encoding="utf-8")).get("text", "")
sys.exit(0 if ("### Logs" in t and "RAW_LOG_UNIQUE_LINE_778899" in t) else 1)
' "${CASE_TMP}/captured-dd-payload.json"; then
    pass "T-7b captured payload includes ### Logs and RAW_LOG_UNIQUE_LINE_778899"
  else
    fail "T-7b captured payload missing ### Logs or RAW_LOG_UNIQUE_LINE_778899"
  fi
  assert_zero_secret_leaks "T-7b zero secret leaks across run-output.log and captured payload under debug=true" \
    "SEC_JSON_TOK_77" "SEC_JSON_PASS_88" "SEC_JSON_KEY_99" \
    "SEC_SLACK_HOOK_333" "SEC_JWT_SIG_444" \
    "SUPER_SECRET_DD_KEY_12345" "SUPER_SECRET_SA_BEARER_TOKEN_67890"
  if ! grep -E '^\+.*(RAW_LOG_UNIQUE_LINE_778899|log_out=|kctl-logs\.out)' "${CASE_TMP}/run-output.log" >/dev/null 2>&1; then
    pass "T-7b zero xtrace echo of raw log contents or log variable assignments"
  else
    fail "T-7b xtrace echoed raw log contents or log_out=/kctl-logs.out in run-output.log"
  fi

  # T-7b-2 (R5-2, R6-2, C4-2, C6-2): xtrace suppression in discover_enrichment_taskruns()
  setup_case_env "t7b_2a_errsum_xtrace"
  cat > "${CASE_TMP}/fixture-pipelinerun.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "fbc-post-release-v4-21-xt2",
    "namespace": "v4-21-openshift-virtualization-tenant",
    "labels": {
      "appstudio.openshift.io/application": "cnv-fbc-v4-21",
      "appstudio.openshift.io/component": "cnv-fbc-v4-21"
    }
  },
  "spec": {"params": []},
  "status": {"conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "failed"}]}
}
EOF
  cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {"name": "tr-errsum-xt", "labels": {"tekton.dev/pipelineTask": "get-info"}},
      "status": {
        "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "\"step-get-info\" exited with code 1"}],
        "steps": [{"name": "get-info", "terminated": {"exitCode": 1, "reason": "Error"}}],
        "results": [{"name": "error-summary", "value": "failed {\"token\":\"SEC_ERRSUM_XTRACE_11\"}"}]
      }
    }
  ]
}
EOF
  run_notification_task "fbc-post-release" "Failed" "fbc-post-release-v4-21-xt2" \
    "v4-21-openshift-virtualization-tenant" "" "" "" "true" "SUPER_SECRET_DD_KEY_12345"
  assert_eq "T-7b-2a exits 0" "0" "${LAST_RUN_EXIT}"
  assert_zero_secret_leaks "T-7b-2a zero secret leak for error-summary under debug=true (xtrace + payload)" \
    "SEC_ERRSUM_XTRACE_11"

  setup_case_env "t7b_2b_pac_title_xtrace"
  cat > "${CASE_TMP}/fixture-pipelinerun.json" <<EOF
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "fbc-pipeline-v4-21-xt2",
    "namespace": "cnv-fbc-tenant",
    "labels": {
      "appstudio.openshift.io/application": "cnv-fbc-v4-21",
      "appstudio.openshift.io/component": "cnv-fbc-v4-21",
      "pipelinesascode.tekton.dev/event-type": "push"
    },
    "annotations": {
      "pipelinesascode.tekton.dev/sha-title": "title xoxb-111-222-SEC_TITLE_XTRACE_22",
      "build.appstudio.redhat.com/commit_sha": "${COMMIT_40}"
    }
  },
  "spec": {"params": []},
  "status": {"conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "fbc build failed"}]}
}
EOF
  cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {"name": "tr-fbc-xt", "labels": {"tekton.dev/pipelineTask": "build-fbc"}},
      "status": {
        "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "fbc failed"}],
        "steps": [{"name": "build", "terminated": {"exitCode": 1, "reason": "Error"}}]
      }
    }
  ]
}
EOF
  run_notification_task "fbc-pipeline" "Failed" "fbc-pipeline-v4-21-xt2" \
    "cnv-fbc-tenant" "" "" "" "true" "SUPER_SECRET_DD_KEY_12345"
  assert_eq "T-7b-2b exits 0" "0" "${LAST_RUN_EXIT}"
  assert_zero_secret_leaks "T-7b-2b zero secret leak for PAC_COMMIT_TITLE under debug=true (xtrace + payload)" \
    "SEC_TITLE_XTRACE_22"

  # ----------------------------------------------------------------------------
  # T-7c: EVENT_TYPE == "push" producer guard on PAC_COMMIT_TITLE in fbc-pipeline
  # ----------------------------------------------------------------------------
  echo "# T-7c: EVENT_TYPE == push guard on PAC_COMMIT_TITLE in fbc-pipeline"
  setup_case_env "t7c_1_fbc_pr"
  cat > "${CASE_TMP}/fixture-pipelinerun.json" <<EOF
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "fbc-pipeline-v4-21-pr-1",
    "namespace": "cnv-fbc-tenant",
    "labels": {
      "appstudio.openshift.io/application": "cnv-fbc-v4-21",
      "appstudio.openshift.io/component": "cnv-fbc-v4-21",
      "pipelinesascode.tekton.dev/event-type": "pull_request"
    },
    "annotations": {
      "pipelinesascode.tekton.dev/sha-title": "Update hco-bundle-registry:v4.21.0.rhel9-2572 on candidate channel",
      "build.appstudio.redhat.com/commit_sha": "${COMMIT_40}"
    }
  },
  "spec": {"params": []},
  "status": {"conditions": [{"type": "Succeeded", "status": "True", "reason": "Succeeded"}]}
}
EOF
  run_notification_task "fbc-pipeline" "Succeeded" "fbc-pipeline-v4-21-pr-1" "cnv-fbc-tenant"
  assert_eq "T-7c-1 exits 0" "0" "${LAST_RUN_EXIT}"
  assert_meta_jq 'has("bundleId") | not' "T-7c-1 pull_request omits .bundleId from PAC_COMMIT_TITLE"
  assert_meta_jq 'has("channel") | not' "T-7c-1 pull_request omits .channel from PAC_COMMIT_TITLE"
  assert_no_tag_prefix "bundle_id:" "T-7c-1 pull_request omits bundle_id: tag"
  assert_no_tag_prefix "channel:" "T-7c-1 pull_request omits channel: tag"
  assert_has_tag "fbc_env:stage" "T-7c-1 still emits fbc_env:stage"
  assert_has_tag "event_type:pull_request" "T-7c-1 still emits event_type:pull_request"

  setup_case_env "t7c_2_fbc_retest"
  cat > "${CASE_TMP}/fixture-pipelinerun.json" <<EOF
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "fbc-pipeline-v4-21-prod-retest",
    "namespace": "cnv-fbc-tenant",
    "labels": {
      "appstudio.openshift.io/application": "cnv-fbc-v4-21-prod",
      "appstudio.openshift.io/component": "cnv-fbc-v4-21-prod",
      "pipelinesascode.tekton.dev/event-type": "retest-all-comment"
    },
    "annotations": {
      "build.appstudio.redhat.com/commit_message": "Update hco-bundle-registry:v4.21.0.rhel9-2572 on stable channel",
      "build.appstudio.redhat.com/commit_sha": "${COMMIT_40}"
    }
  },
  "spec": {"params": []},
  "status": {"conditions": [{"type": "Succeeded", "status": "True", "reason": "Succeeded"}]}
}
EOF
  run_notification_task "fbc-pipeline" "Succeeded" "fbc-pipeline-v4-21-prod-retest" "cnv-fbc-tenant"
  assert_eq "T-7c-2 exits 0" "0" "${LAST_RUN_EXIT}"
  assert_meta_jq 'has("bundleId") | not' "T-7c-2 retest-all-comment omits .bundleId from PAC_COMMIT_TITLE"
  assert_meta_jq 'has("channel") | not' "T-7c-2 retest-all-comment omits .channel from PAC_COMMIT_TITLE"
  assert_no_tag_prefix "bundle_id:" "T-7c-2 retest-all-comment omits bundle_id: tag"
  assert_no_tag_prefix "channel:" "T-7c-2 retest-all-comment omits channel: tag"
  assert_has_tag "fbc_env:prod" "T-7c-2 still emits fbc_env:prod"
  assert_has_tag "event_type:retest-all-comment" "T-7c-2 still emits event_type:retest-all-comment"

  # ----------------------------------------------------------------------------
  # T-7d: sanitize_secrets() hardening, jq paramTags/gitUrl ReDoS, & pr.json resilience
  # ----------------------------------------------------------------------------
  echo "# T-7d: sanitize_secrets() hardening + <100ms 100KB ReDoS benchmark"
  setup_case_env "t7d_sanitize_secrets_e2e"
  cat > "${CASE_TMP}/fixture-pipelinerun.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "virt-operator-v4-21-sec-hardening",
    "namespace": "v4-21-openshift-virtualization-tenant",
    "labels": {
      "appstudio.openshift.io/application": "virt-operator-v4-21",
      "appstudio.openshift.io/component": "virt-operator-v4-21"
    }
  },
  "spec": {
    "params": [
      {"name": "param_slack_only", "value": "https://hooks.slack.com/services/T0123ABCD/B4567EFGH/SLACK_SEC_H8!"},
      {"name": "param_jwt_only", "value": "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.JWT_SIG_I9_abc-XYZ"},
      {"name": "param_xox_only", "value": "xoxb-111-222-SEC_XOX_TAG"},
      {"name": "param_json_sec", "value": "{\"token\":\"SEC_PARAM_JSON\"}"}
    ]
  },
  "status": {"conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "build failed"}]}
}
EOF
  cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {"name": "tr-sec-hard", "labels": {"tekton.dev/pipelineTask": "build-images"}},
      "status": {
        "podName": "pod-t7d",
        "conditions": [
          {
            "type": "Succeeded",
            "status": "False",
            "reason": "Failed",
            "message": "failed {\"token\":\"JSON_TOK_A1\"} https://hooks.slack.com/services/T0123ABCD/B4567EFGH/SLACK_SEC_H8! eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.JWT_SIG_I9_abc-XYZ"
          }
        ],
        "steps": [{"name": "build", "terminated": {"exitCode": 1, "reason": "Error"}}]
      }
    }
  ]
}
EOF
  mkdir -p "${CASE_TMP}/fixture-logs/pod-t7d"
  cat > "${CASE_TMP}/fixture-logs/pod-t7d/step-build.log" <<'EOF'
{"token":"JSON_TOK_A1","password": "JSON_PASS_B2", "api_key":"JSON_KEY_C3","safe":"keep_value"}
{\"token\":\"ESC_TOK_D4\",\"user\":\"alice\",\"password\":\"ESC_PASS_E5\"}
API_KEY="EQ_KEY_F6" password='EQ_PASS_G7'
https://hooks.slack.com/services/T0123ABCD/B4567EFGH/SLACK_SEC_H8!
eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.JWT_SIG_I9_abc-XYZ
Authorization: Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.JWT_SIG_I9_abc-XYZ
EOF
  run_notification_task "build-container" "Failed" "virt-operator-v4-21-sec-hardening" \
    "v4-21-openshift-virtualization-tenant" "" "" "" "true"
  assert_eq "T-7d exits 0" "0" "${LAST_RUN_EXIT}"
  assert_no_tag_prefix "param_param_slack_only:" "T-7d drops param_param_slack_only: containing Slack webhook"
  assert_no_tag_prefix "param_param_jwt_only:" "T-7d drops param_param_jwt_only: containing JWT"
  assert_no_tag_prefix "param_param_xox_only:" "T-7d drops param_param_xox_only: containing xoxb token"
  assert_no_tag_prefix "param_param_json_sec:" "T-7d drops param_param_json_sec: containing JSON secret"
  assert_zero_secret_leaks "T-7d zero leaks for JSON, escaped JSON, key=val, Slack webhook, xoxb, param JSON, and JWT secrets" \
    "JSON_TOK_A1" "JSON_PASS_B2" "JSON_KEY_C3" \
    "ESC_TOK_D4" "ESC_PASS_E5" \
    "EQ_KEY_F6" "EQ_PASS_G7" \
    "SLACK_SEC_H8" "JWT_SIG_I9_abc-XYZ" \
    "SEC_XOX_TAG" "SEC_PARAM_JSON"
  if [[ -s "${CASE_TMP}/captured-dd-payload.json" ]] && python3 -c '
import json, sys
t = json.load(open(sys.argv[1], encoding="utf-8")).get("text", "")
ok = ("### Logs" in t and "keep_value" in t and "alice" in t)
sys.exit(0 if ok else 1)
' "${CASE_TMP}/captured-dd-payload.json"; then
    pass "T-7d ### Logs preserves keep_value and alice without greedy over-redaction"
  else
    fail "T-7d ### Logs missing keep_value or alice (greedy over-redaction or missing logs)"
  fi
  assert_text_envelope_and_size 3900 "T-7d valid UTF-8 envelope <= 3900B"

  # T-7d truncation-before-redaction test (R5-3, R6-1, C4-1, C6-1)
  setup_case_env "t7d_straddle_300"
  python3 - "${CASE_TMP}/fixture-pipelinerun.json" "${CASE_TMP}/fixture-taskruns.json" <<'PYEOF'
import json, sys
msg = ("P" * 280) + '{"token":"SECRET_STRADDLE_300_XYZ"}'
pr = {
    "apiVersion": "tekton.dev/v1",
    "kind": "PipelineRun",
    "metadata": {
        "name": "virt-operator-v4-21-straddle",
        "namespace": "v4-21-openshift-virtualization-tenant",
        "labels": {
            "appstudio.openshift.io/application": "virt-operator-v4-21",
            "appstudio.openshift.io/component": "virt-operator-v4-21",
        },
    },
    "spec": {"params": []},
    "status": {"conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": msg}]},
}
tr = {
    "apiVersion": "tekton.dev/v1",
    "kind": "TaskRunList",
    "items": [
        {
            "metadata": {"name": "tr-straddle", "labels": {"tekton.dev/pipelineTask": "build-images"}},
            "status": {
                "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": msg}],
                "steps": [{"name": "build", "terminated": {"exitCode": 1, "reason": "Error"}}],
                "results": [],
            },
        }
    ],
}
json.dump(pr, open(sys.argv[1], "w", encoding="utf-8"))
json.dump(tr, open(sys.argv[2], "w", encoding="utf-8"))
PYEOF
  run_notification_task "build-container" "Failed" "virt-operator-v4-21-straddle" \
    "v4-21-openshift-virtualization-tenant" "" "" "" "true"
  assert_eq "T-7d straddle-300 exits 0" "0" "${LAST_RUN_EXIT}"
  assert_zero_secret_leaks "T-7d straddle-300 redacts before 300B truncation (zero leak of SECRET_STRADDLE_300_XYZ or SECRET_STR)" \
    "SECRET_STRADDLE_300_XYZ" "SECRET_STR"
  if [[ -s "${CASE_TMP}/captured-dd-payload.json" ]] && python3 -c '
import json, re, sys
t = json.load(open(sys.argv[1], encoding="utf-8")).get("text", "")
log_m = re.search(r"^\|\s*\*\*Log\*\*\s*\|\s*(.+)$", t, re.MULTILINE)
sum_m = re.search(r"^\|\s*\*\*Summary\*\*\s*\|\s*(.+)$", t, re.MULTILINE)
if not log_m or not sum_m:
    sys.exit(1)
for row in (log_m.group(1), sum_m.group(1)):
    if "SECRET_STR" in row or "SECRET_STRADDLE_300_XYZ" in row:
        sys.exit(1)
' "${CASE_TMP}/captured-dd-payload.json"; then
    pass "T-7d straddle-300 | **Log** | and | **Summary** | rows have no truncated secret leak"
  else
    fail "T-7d straddle-300 | **Log** | or | **Summary** | leaked straddling secret"
  fi

  # Extract runtime functions via tests/lib/extractor.sh
  EXTRACTED_FUNCS="${WORK_ROOT}/extracted-funcs.sh"
  extract_step_functions_and_traps "${EXTRACTED_SCRIPT}" "${EXTRACTED_FUNCS}" "${WORK_ROOT}/extracted-traps.sh"

  if pipe_out=$(python3 - "${EXTRACTED_FUNCS}" <<'PYEOF'
import subprocess, sys

funcs_file = sys.argv[1]
cases = [
    (
        "quoted_json",
        '{"token":"PIPE_TOK_1","password": "PIPE_PASS_2","safe":"keep_ok"}',
        ["PIPE_TOK_1", "PIPE_PASS_2"],
        ["keep_ok"],
    ),
    (
        "escaped_json",
        r'{\"token\":\"PIPE_ESC_3\",\"user\":\"alice\",\"password\":\"PIPE_ESC_4\"}',
        ["PIPE_ESC_3", "PIPE_ESC_4"],
        ["alice"],
    ),
    (
        "escaped_json_backslash",
        r'{\"password\":\"p@ss\u0026word\",\"token\":\"sec\\ret_1\",\"secret\":\"sec\\\"quote\",\"user\":\"alice\"}',
        ["p@ss", "u0026word", "ret_1", "quote"],
        [r'\"alice\"'],
    ),
    (
        "python_single_dict",
        "{'token': 'PY_SEC_1', 'password': 'PY_PASS_2', 'user': 'dave'}",
        ["PY_SEC_1", "PY_PASS_2"],
        ["'dave'"],
    ),
    (
        "prefixed_keys",
        '{"aws_secret_access_key": "AWS_SEC_999", "region": "us-east-1"} MY_SECRET_KEY=ENV_SEC_111 OTHER="keep_me"',
        ["AWS_SEC_999", "ENV_SEC_111"],
        ['"us-east-1"', 'OTHER="keep_me"'],
    ),
    (
        "quoted_key_eq_val",
        'API_KEY="PIPE_EQ_5" password=\'PIPE_EQ_6\' note="keep_eq" other=\'keep_sq\'',
        ["PIPE_EQ_5", "PIPE_EQ_6"],
        ['note="keep_eq"', "other='keep_sq'"],
    ),
    (
        "slack_webhook",
        "https://hooks.slack.com/services/T111/B222/PIPE_SLACK_7!",
        ["PIPE_SLACK_7"],
        [],
    ),
    (
        "jwt_standalone_and_bearer",
        "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJ1c2VyIn0.PIPE_JWT_8 Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJ1c2VyIn0.PIPE_JWT_9",
        ["PIPE_JWT_8", "PIPE_JWT_9"],
        [],
    ),
    (
        "xox_and_bearer_colon",
        "xoxb-123-456-XOX_TOK xoxp-789-XOX_P Authorization: Bearer client123:BEARER_COL_SEC",
        ["XOX_TOK", "XOX_P", "BEARER_COL_SEC"],
        [],
    ),
    (
        "url_single_userinfo",
        "https://RAW_URL_TOKEN_NO_COLON@quay.io/org/repo",
        ["RAW_URL_TOKEN_NO_COLON"],
        ["quay.io/org/repo"],
    ),
    (
        "unclosed_eol_json",
        '{"empty":"","token":"UNCLOSED_EOL_SECRET_99',
        ["UNCLOSED_EOL_SECRET_99"],
        [],
    ),
]
errs = []
for name, raw, must_hide, must_keep in cases:
    r = subprocess.run(
        ["bash", "-c", f'source "{funcs_file}" && sanitize_secrets'],
        input=raw.encode("utf-8"),
        capture_output=True,
    )
    if r.returncode != 0:
        errs.append(f"{name}: rc={r.returncode}")
        continue
    out = r.stdout.decode("utf-8", errors="replace")
    for s in must_hide:
        if s in out:
            errs.append(f"{name}: leaked {s}")
    for k in must_keep:
        if k not in out:
            errs.append(f"{name}: missing preserved {k}")
if errs:
    print("; ".join(errs))
    sys.exit(1)
PYEOF
  ); then
    pass "T-7d direct sanitize_secrets() pipe redacts all secret formats without over-redaction"
  else
    fail "T-7d direct sanitize_secrets() pipe failed: ${pipe_out}"
  fi

  if bench_out=$(python3 - "${EXTRACTED_FUNCS}" <<'PYEOF'
import os, subprocess, sys, time

funcs_file = sys.argv[1]
avail_locales = subprocess.run(["locale", "-a"], capture_output=True, text=True).stdout.splitlines()
locales = ["C"]
if any(l.lower() in ("en_us.utf8", "en_us.utf-8") for l in avail_locales):
    locales.append("en_US.UTF-8")

pathological_inputs = {
    "unclosed_json_token_100k": ('{"token":"' + ("a" * 102400)).encode("utf-8"),
    "token_quote_storm_100k": (('\"token\":\"' + ("x" * 18)) * 3800).encode("utf-8"),
    "two_seg_eyJ_non_jwt_100k": ("eyJ" + ("A" * 51200) + "." + ("B" * 51200)).encode("utf-8"),
    "slack_webhook_storm_100k": (("https://hooks.slack.com/services/T1/B2/x ") * 2500).encode("utf-8"),
    "https_colon_storm_utf8_100k": ("https://" + ("a:" * 49000) + ("─" * 500)).encode("utf-8"),
}

errs = []
max_ms = 0.0
for loc in locales:
    env = dict(os.environ, LC_ALL=loc)
    for cname, payload in pathological_inputs.items():
        t0 = time.perf_counter()
        r = subprocess.run(
            ["bash", "-c", f'source "{funcs_file}" && sanitize_secrets'],
            input=payload,
            capture_output=True,
            env=env,
            timeout=5,
        )
        elapsed_ms = (time.perf_counter() - t0) * 1000.0
        max_ms = max(max_ms, elapsed_ms)
        if r.returncode != 0:
            errs.append(f"{loc}/{cname}: rc={r.returncode}")
            continue
        if elapsed_ms >= 100.0:
            errs.append(f"{loc}/{cname}: {elapsed_ms:.1f}ms >= 100ms")
        try:
            decoded = r.stdout.decode("utf-8")
        except UnicodeDecodeError as exc:
            errs.append(f"{loc}/{cname}: invalid UTF-8 ({exc})")
            continue
        if "\ufffd" in decoded:
            errs.append(f"{loc}/{cname}: U+FFFD replacement char in output")

if errs:
    print("; ".join(errs))
    sys.exit(1)
print(f"locales={locales}, max={max_ms:.1f}ms")
PYEOF
  ); then
    pass "T-7d sanitize_secrets() 100KB ReDoS benchmark <100ms + valid UTF-8 (${bench_out})"
  else
    fail "T-7d sanitize_secrets() 100KB ReDoS benchmark failed: ${bench_out}"
  fi

  # T-7d jq paramTags/gitUrl ReDoS benchmark (R5-1)
  if jq_bench_out=$(python3 - "${EXTRACTED_FUNCS}" <<'PYEOF'
import json, re, subprocess, sys, time

funcs_src = open(sys.argv[1], encoding="utf-8").read()
m = re.search(r"discover_pipelinerun_metadata\(\)\s*\{(.*?)^\}", funcs_src, re.DOTALL | re.MULTILINE)
if not m:
    print("discover_pipelinerun_metadata() not found")
    sys.exit(1)
jm = re.search(r"pr_meta=\$\(jq -c '(.*?)' \"\$\{WORK_TMP\}/pr\.json\"\)", m.group(1), re.DOTALL)
if not jm:
    print("jq -c script inside discover_pipelinerun_metadata() not found")
    sys.exit(1)
jq_filter = jm.group(1)

storm = "https://" + ("a:" * 50000)
pr_fixture = json.dumps({
    "apiVersion": "tekton.dev/v1",
    "kind": "PipelineRun",
    "metadata": {"name": "pr-redos", "namespace": "ns", "labels": {}},
    "spec": {"params": [{"name": "git-url", "value": storm}, {"name": "notes", "value": storm}]},
    "status": {"conditions": [{"type": "Succeeded", "status": "True", "reason": "Succeeded"}]},
}).encode("utf-8")

t0 = time.perf_counter()
try:
    r = subprocess.run(["jq", "-c", jq_filter], input=pr_fixture, capture_output=True, timeout=1.0)
except subprocess.TimeoutExpired:
    print("jq timed out >= 1000ms (Oniguruma ReDoS)")
    sys.exit(1)
elapsed_ms = (time.perf_counter() - t0) * 1000.0
if r.returncode != 0:
    print(f"jq rc={r.returncode}: {r.stderr.decode('utf-8', 'replace')}")
    sys.exit(1)
if elapsed_ms >= 100.0:
    print(f"jq took {elapsed_ms:.1f}ms >= 100ms")
    sys.exit(1)
print(f"elapsed={elapsed_ms:.1f}ms")
PYEOF
  ); then
    pass "T-7d jq paramTags/gitUrl 100KB ReDoS benchmark <100ms (${jq_bench_out})"
  else
    fail "T-7d jq paramTags/gitUrl 100KB ReDoS benchmark failed: ${jq_bench_out}"
  fi

  # T-7d malformed pr.json .status.results: "not-an-array" resilience (C4-3)
  setup_case_env "t7d_malformed_pr_status_results"
  cat > "${CASE_TMP}/fixture-pipelinerun.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "virt-operator-v4-21-bad-res",
    "namespace": "v4-21-openshift-virtualization-tenant",
    "labels": {
      "appstudio.openshift.io/application": "virt-operator-v4-21",
      "appstudio.openshift.io/component": "virt-operator-v4-21"
    }
  },
  "spec": {"params": []},
  "status": {
    "results": "not-an-array",
    "conditions": [{"type": "Succeeded", "status": "True", "reason": "Succeeded"}]
  }
}
EOF
  run_notification_task "build-container" "Succeeded" "virt-operator-v4-21-bad-res" \
    "v4-21-openshift-virtualization-tenant" "application:fallback-tag-app"
  assert_eq "T-7d malformed pr.json status.results exits 0" "0" "${LAST_RUN_EXIT}"
  assert_meta_jq '.application == "virt-operator-v4-21"' \
    "T-7d malformed pr.json .status.results falls back to metadata.labels application (not empty)"
  assert_has_tag "application:virt-operator-v4-21" \
    "T-7d malformed pr.json .status.results emits application:virt-operator-v4-21 tag"

  setup_case_env "t7d_malformed_pr_status_results_tag_fallback"
  cat > "${CASE_TMP}/fixture-pipelinerun.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "virt-operator-v4-21-bad-res-tag",
    "namespace": "v4-21-openshift-virtualization-tenant",
    "labels": {}
  },
  "spec": {"params": []},
  "status": {
    "results": "not-an-array",
    "conditions": [{"type": "Succeeded", "status": "True", "reason": "Succeeded"}]
  }
}
EOF
  run_notification_task "build-container" "Succeeded" "virt-operator-v4-21-bad-res-tag" \
    "v4-21-openshift-virtualization-tenant" "application:fallback-tag-app"
  assert_eq "T-7d malformed pr.json tag fallback exits 0" "0" "${LAST_RUN_EXIT}"
  assert_meta_jq '.application == "fallback-tag-app"' \
    "T-7d malformed pr.json .status.results falls back to params.tags application (not empty)"
  assert_has_tag "application:fallback-tag-app" \
    "T-7d malformed pr.json .status.results emits application:fallback-tag-app tag"
}
