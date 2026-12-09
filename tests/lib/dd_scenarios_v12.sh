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

  # T-7a-4c (L4): Anchored generic-message check when specific message incidentally contains "Task ... failed"
  setup_case_env "t7a_4c_anchored_generic_msg"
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
      "metadata": {"name": "tr-db-migrate", "labels": {"tekton.dev/pipelineTask": "db-migrate"}},
      "status": {
        "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "Database migration failed: Task queue sync failed on row 42"}],
        "steps": [{"name": "migrate", "terminated": {"exitCode": 1, "reason": "Error"}}],
        "results": []
      }
    }
  ]
}
EOF
  run_notification_task "fbc-post-release" "Failed" "fbc-post-release-v4-21-err1" "v4-21-openshift-virtualization-tenant"
  assert_eq "T-7a-4c exits 0" "0" "${LAST_RUN_EXIT}"
  assert_meta_jq '(.failureReason | contains("Database migration failed: Task queue sync failed on row 42")) and (.failureReason | contains("Non-fatal pre-check warning") | not)' \
    "T-7a-4c anchored generic check preserves specific message containing 'Task ... failed'"

  # T-7a-5 (L3): null / missing completionTime deterministic sort_by()
  setup_case_env "t7a_5_null_completion_time"
  cp "${WORK_ROOT}/t7a_1_error_summary_failed/fixture-pipelinerun.json" "${CASE_TMP}/fixture-pipelinerun.json"
  cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {"name": "tr-timed-fail", "labels": {"tekton.dev/pipelineTask": "timed-task"}},
      "status": {
        "completionTime": "2026-12-07T10:00:00Z",
        "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "\"step-run\" exited with code 1"}],
        "steps": [{"name": "run", "terminated": {"exitCode": 1, "reason": "Error"}}],
        "results": [{"name": "error-summary", "value": "Later timed failure"}]
      }
    },
    {
      "metadata": {"name": "tr-null-completion", "labels": {"tekton.dev/pipelineTask": "null-task"}},
      "status": {
        "completionTime": null,
        "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "\"step-run\" exited with code 1"}],
        "steps": [{"name": "run", "terminated": {"exitCode": 1, "reason": "Error"}}],
        "results": [{"name": "error-summary", "value": "Null completionTime failure"}]
      }
    }
  ]
}
EOF
  run_notification_task "fbc-post-release" "Failed" "fbc-post-release-v4-21-err1" "v4-21-openshift-virtualization-tenant"
  assert_eq "T-7a-5 exits 0" "0" "${LAST_RUN_EXIT}"
  assert_meta_jq '.failureReason == "Null completionTime failure"' \
    "T-7a-5 deterministic error-summary selection sorts null completionTime first as empty string"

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

  # T-7b-3 (L1): PARAM_TAGS xtrace suppression under PARAM_DEBUG="true"
  setup_case_env "t7b_3_param_tags_xtrace"
  cat > "${CASE_TMP}/fixture-pipelinerun.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "virt-operator-v4-21-xt-tags",
    "namespace": "v4-21-openshift-virtualization-tenant",
    "labels": {
      "appstudio.openshift.io/application": "virt-operator-v4-21",
      "appstudio.openshift.io/component": "virt-operator-v4-21"
    }
  },
  "spec": {"params": []},
  "status": {"conditions": [{"type": "Succeeded", "status": "True", "reason": "Succeeded"}]}
}
EOF
  run_notification_task "build-container" "Succeeded" "virt-operator-v4-21-xt-tags" \
    "v4-21-openshift-virtualization-tenant" \
    "application:virt-operator-v4-21,custom_tok:xoxb-111-222-SEC_CALLER_TAG_99,bad_kv:password=SEC_CALLER_KV_88" \
    "" "" "true" "SUPER_SECRET_DD_KEY_12345"
  assert_eq "T-7b-3 exits 0" "0" "${LAST_RUN_EXIT}"
  assert_zero_secret_leaks "T-7b-3 (L1) zero secret leak for PARAM_TAGS under debug=true (xtrace + payload)" \
    "SEC_CALLER_TAG_99" "SEC_CALLER_KV_88"
  assert_has_tag "application:virt-operator-v4-21" "T-7b-3 preserves non-secret caller tag application:virt-operator-v4-21"
  assert_no_tag_prefix "custom_tok:" "T-7b-3 drops secret caller tag custom_tok:"
  assert_no_tag_prefix "bad_kv:" "T-7b-3 drops secret caller tag bad_kv:"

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

  # T-7d M2: @-in-password URL userinfo redaction in sanitize_secrets() pipe
  if m2_pipe_out=$(python3 - "${EXTRACTED_FUNCS}" <<'PYEOF'
import subprocess, sys

funcs_file = sys.argv[1]
cases = [
    (
        "at_in_password_url",
        "https://user:p@ss_AT_SECRET@host.example.com/org/repo.git",
        ["p@ss_AT_SECRET", "AT_SECRET"],
        ["https://[REDACTED]@host.example.com/org/repo.git"],
    ),
    (
        "at_in_password_json_multi_url",
        '{"u1":"https://host1","u2":"https://user:p@ss_AT_SEC2@host2/x"}',
        ["p@ss_AT_SEC2", "AT_SEC2"],
        ["https://host1", "https://[REDACTED]@host2/x"],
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
            errs.append(f"{name}: missing preserved {k} in {out!r}")
if errs:
    print("; ".join(errs))
    sys.exit(1)
PYEOF
  ); then
    pass "T-7d M2 direct sanitize_secrets() pipe redacts @-in-password URL userinfo without cross-URL over-redaction"
  else
    fail "T-7d M2 direct sanitize_secrets() pipe failed: ${m2_pipe_out}"
  fi

  # T-7d L2: passphrase, credentials, "auth":, single/multi-line PEM private keys in sanitize_secrets() pipe
  if l2_pipe_out=$(python3 - "${EXTRACTED_FUNCS}" <<'PYEOF'
import subprocess, sys

funcs_file = sys.argv[1]
cases = [
    (
        "passphrase_and_credentials",
        "GPG_PASSPHRASE=SEC_GPG_1 credentials: SEC_CRED_2 Author: Jane",
        ["SEC_GPG_1", "SEC_CRED_2"],
        ["Author: Jane"],
    ),
    (
        "json_auth_not_author",
        '{"auth":"SEC_DOCKER_AUTH_3","author":"Jane"}',
        ["SEC_DOCKER_AUTH_3"],
        ['"author":"Jane"'],
    ),
    (
        "single_line_json_pem",
        r'{"pem":"-----BEGIN PRIVATE KEY-----\nMIIE_SEC_PEM_4\n-----END PRIVATE KEY-----","ok":"yes"}',
        ["MIIE_SEC_PEM_4"],
        ['"ok":"yes"'],
    ),
    (
        "multi_line_pem",
        "line1\n-----BEGIN RSA PRIVATE KEY-----\nMIIE_SEC_PEM_5\n-----END RSA PRIVATE KEY-----\nline2",
        ["MIIE_SEC_PEM_5"],
        ["line1", "line2"],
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
            errs.append(f"{name}: missing preserved {k} in {out!r}")
if errs:
    print("; ".join(errs))
    sys.exit(1)
PYEOF
  ); then
    pass "T-7d L2 direct sanitize_secrets() pipe redacts passphrase/credentials/auth/PEM without over-redaction"
  else
    fail "T-7d L2 direct sanitize_secrets() pipe failed: ${l2_pipe_out}"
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

  # T-7d M1 + L5: jq Oniguruma 100KB ReDoS benchmark across discover_pipelinerun_metadata() + PARAM_TAGS
  if jq_m1_l5_out=$(python3 - "${EXTRACTED_FUNCS}" "${EXTRACTED_SCRIPT}" <<'PYEOF'
import json, re, subprocess, sys, time

funcs_src = open(sys.argv[1], encoding="utf-8").read()
script_src = open(sys.argv[2], encoding="utf-8").read()

m_fn = re.search(r"discover_pipelinerun_metadata\(\)\s*\{(.*?)^\}", funcs_src, re.DOTALL | re.MULTILINE)
if not m_fn:
    print("discover_pipelinerun_metadata() not found")
    sys.exit(1)
m_pr_jq = re.search(r"pr_meta=\$\(jq -c '(.*?)' \"\$\{WORK_TMP\}/pr\.json\"\)", m_fn.group(1), re.DOTALL)
if not m_pr_jq:
    print("jq -c script inside discover_pipelinerun_metadata() not found")
    sys.exit(1)
pr_jq_filter = m_pr_jq.group(1)

m_raw_jq = re.search(r"RAW_EXTRA_TAGS_JSON=\$\([^\n]*?\bjq\s+-Rs\s+'(.*?)'", script_src, re.DOTALL)
if not m_raw_jq:
    print("RAW_EXTRA_TAGS_JSON jq -Rs filter not found")
    sys.exit(1)
raw_tags_filter = m_raw_jq.group(1)

m_extra_jq = re.search(r"EXTRA_TAGS_JSON=\$\(\s*jq\s+-c\s+'(.*?)'", script_src, re.DOTALL)
if not m_extra_jq:
    print("EXTRA_TAGS_JSON jq -c filter not found")
    sys.exit(1)
extra_tags_filter = m_extra_jq.group(1)

payloads = {
    "M1_token_100k": "token" * 20000,
    "M1_password_dot_99k": "password." * 11000,
    "L5_ws_trim_100k": (" " * 100000) + "x",
}

errs = []
max_ms = 0.0

def run_jq_bench(label, args, stdin_bytes):
    global max_ms
    t0 = time.perf_counter()
    try:
        r = subprocess.run(["jq"] + args, input=stdin_bytes, capture_output=True, timeout=1.0)
    except subprocess.TimeoutExpired:
        errs.append(f"{label}: timeout>=1000ms")
        return
    elapsed_ms = (time.perf_counter() - t0) * 1000.0
    max_ms = max(max_ms, elapsed_ms)
    if r.returncode != 0:
        errs.append(f"{label}: rc={r.returncode}")
    elif elapsed_ms >= 100.0:
        errs.append(f"{label}: {elapsed_ms:.1f}ms>=100ms")

for pname, pval in payloads.items():
    pr_doc = json.dumps({
        "apiVersion": "tekton.dev/v1",
        "kind": "PipelineRun",
        "metadata": {"name": "pr-m1-l5", "namespace": "ns", "labels": {}},
        "spec": {"params": [{"name": "notes", "value": pval}]},
        "status": {"conditions": [{"type": "Succeeded", "status": "True", "reason": "Succeeded"}]},
    }).encode("utf-8")
    run_jq_bench(f"paramTags/{pname}", ["-c", pr_jq_filter], pr_doc)

    raw_in = (pval if pname == "L5_ws_trim_100k" else ("k:" + pval)).encode("utf-8")
    run_jq_bench(f"RAW_EXTRA_TAGS_JSON/{pname}", ["-Rs", raw_tags_filter], raw_in)

    extra_in = json.dumps(["k:" + pval]).encode("utf-8")
    run_jq_bench(f"EXTRA_TAGS_JSON/{pname}", ["-c", extra_tags_filter], extra_in)

if errs:
    print("; ".join(errs))
    sys.exit(1)
print(f"max={max_ms:.1f}ms")
PYEOF
  ); then
    pass "T-7d M1+L5 jq 100KB ReDoS benchmark <100ms across paramTags/RAW_EXTRA_TAGS_JSON/EXTRA_TAGS_JSON (${jq_m1_l5_out})"
  else
    fail "T-7d M1+L5 jq 100KB ReDoS benchmark failed: ${jq_m1_l5_out}"
  fi

  # T-7d M2 E2E: @-in-password URL userinfo redaction across git-url, paramTags, PARAM_TAGS, and logs
  setup_case_env "t7d_m2_at_userinfo_e2e"
  python3 - "${CASE_TMP}/fixture-pipelinerun.json" "${COMMIT_40}" <<'PYEOF'
import json, sys

pr = {
    "apiVersion": "tekton.dev/v1",
    "kind": "PipelineRun",
    "metadata": {
        "name": "virt-operator-v4-21-at-userinfo",
        "namespace": "v4-21-openshift-virtualization-tenant",
        "labels": {
            "appstudio.openshift.io/application": "virt-operator-v4-21",
            "appstudio.openshift.io/component": "virt-operator-v4-21",
        },
        "annotations": {
            "build.appstudio.redhat.com/commit_sha": sys.argv[2],
            "build.appstudio.redhat.com/pull_request_number": "42",
        },
    },
    "spec": {
        "params": [
            {"name": "git-url", "value": "https://user:p@ss_AT_SECRET@host.example.com/org/repo.git"},
            {"name": "param_u2", "value": "https://user:p@ss_AT_SEC2@host2/x"},
            {"name": "param_urls", "value": '{"u1":"https://host1","u2":"https://user:p@ss_AT_SEC2@host2/x"}'},
        ]
    },
    "status": {
        "conditions": [
            {
                "type": "Succeeded",
                "status": "False",
                "reason": "Failed",
                "message": "clone https://user:p@ss_AT_SECRET@host.example.com/org/repo.git failed",
            }
        ]
    },
}
with open(sys.argv[1], "w", encoding="utf-8") as f:
    json.dump(pr, f)
PYEOF
  cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {"name": "tr-m2-at", "labels": {"tekton.dev/pipelineTask": "clone-repository"}},
      "status": {
        "podName": "pod-t7d-m2",
        "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "clone https://user:p@ss_AT_SECRET@host.example.com/org/repo.git failed"}],
        "steps": [{"name": "clone", "terminated": {"exitCode": 1, "reason": "Error"}}]
      }
    }
  ]
}
EOF
  mkdir -p "${CASE_TMP}/fixture-logs/pod-t7d-m2"
  cat > "${CASE_TMP}/fixture-logs/pod-t7d-m2/step-clone.log" <<'EOF'
fatal: unable to access https://user:p@ss_AT_SECRET@host.example.com/org/repo.git
{"u1":"https://host1","u2":"https://user:p@ss_AT_SEC2@host2/x"}
EOF
  run_notification_task "build-container" "Failed" "virt-operator-v4-21-at-userinfo" \
    "v4-21-openshift-virtualization-tenant" \
    "custom_git:https://user:p@ss_AT_SECRET@host.example.com/org/repo.git,custom_u2:https://user:p@ss_AT_SEC2@host2/x" \
    "" "" "true"
  assert_eq "T-7d M2 E2E exits 0" "0" "${LAST_RUN_EXIT}"
  assert_zero_secret_leaks "T-7d M2 E2E zero leaks of @-in-password secrets across run-output.log and captured-dd-payload.json" \
    "p@ss_AT_SECRET" "AT_SECRET" "p@ss_AT_SEC2" "AT_SEC2"
  assert_has_tag "param_git-url:https://host.example.com/org/repo.git" \
    "T-7d M2 E2E paramTags preserves https://host.example.com/org/repo.git"
  assert_has_tag "param_param_u2:https://host2/x" \
    "T-7d M2 E2E paramTags preserves https://host2/x"
  assert_has_tag "custom_git:https://host.example.com/org/repo.git" \
    "T-7d M2 E2E PARAM_TAGS preserves https://host.example.com/org/repo.git"
  assert_has_tag "custom_u2:https://host2/x" \
    "T-7d M2 E2E PARAM_TAGS preserves https://host2/x"
  if [[ -s "${CASE_TMP}/captured-dd-payload.json" ]] && python3 -c '
import json, sys
t = json.load(open(sys.argv[1], encoding="utf-8")).get("text", "")
req = [
    "https://[REDACTED]@host.example.com/org/repo.git",
    "https://host1",
    "https://[REDACTED]@host2/x",
    "https://host.example.com/org/repo.git/-/merge_requests/42",
]
missing = [r for r in req if r not in t]
if missing:
    print("missing: " + ", ".join(missing))
    sys.exit(1)
' "${CASE_TMP}/captured-dd-payload.json"; then
    pass "T-7d M2 E2E preserves redacted URLs in sed logs and stripped URLs in jq links"
  else
    fail "T-7d M2 E2E payload missing expected preserved URLs"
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

  # T-7d jq() wrapper portability without /usr/bin/command binary (Ubuntu/container portability)
  local no_cmd_bin="${WORK_ROOT}/no_cmd_bin"
  local bash_real jq_real timeout_real jq_setup jq_out jq_rc=0
  mkdir -p "${no_cmd_bin}"
  bash_real="$(type -P bash)"
  jq_real="$(type -P jq)"
  timeout_real="$(type -P timeout)"
  ln -sf "${jq_real}" "${no_cmd_bin}/jq"
  ln -sf "${timeout_real}" "${no_cmd_bin}/timeout"
  jq_setup="${WORK_ROOT}/extracted-jq-setup.sh"
  grep -E '^[[:space:]]*_JQ_BIN=' "${EXTRACTED_SCRIPT}" > "${jq_setup}" || true

  if jq_out=$(PATH="${no_cmd_bin}" "${bash_real}" -euo pipefail -c '
    source "$1"
    source "$2"
    jq -c -n "{ok:true}"
  ' _ "${jq_setup}" "${EXTRACTED_FUNCS}" 2>&1); then
    jq_rc=0
  else
    jq_rc=$?
  fi
  if [[ "${jq_rc}" -eq 0 && "${jq_out}" == '{"ok":true}' ]]; then
    pass "T-7d jq() wrapper works without /usr/bin/command binary (Ubuntu/container portability)"
  else
    fail "T-7d jq() wrapper works without /usr/bin/command binary (Ubuntu/container portability) (rc=${jq_rc}, out=${jq_out@Q})"
  fi

  if ! grep -qE 'timeout[[:space:]]+10[[:space:]]+command[[:space:]]' "${EXTRACTED_SCRIPT}"; then
    pass "T-7d extracted script avoids external timeout invoking shell builtin 'command'"
  else
    fail "T-7d extracted script still invokes 'timeout 10 command ...' (fails on Ubuntu/UBI without /usr/bin/command)"
  fi
}
