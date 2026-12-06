# tests/lib/driver.sh
# Layer 2 & 3 protocol drivers for step-get-info, step-update-smartsheet, and finally.slack.

GET_INFO_EXIT=0
UPDATE_SMARTSHEET_EXIT=0
SLACK_EXIT=0

reset_driver_knobs() {
  SCENARIO_SNAPSHOT="${GOLDEN_SNAPSHOT_NS_NAME}"
  SCENARIO_CNV_VERSION="${GOLDEN_CNV_VERSION}"
  SCENARIO_RELEASEPLAN_ID="${GOLDEN_RELEASEPLAN_ID}"
  SCENARIO_ENVIRONMENT="stage"
  SCENARIO_RELEASE="${GOLDEN_RELEASE_NS_NAME}"
  SCENARIO_DEBUG="false"
  SCENARIO_PIPELINERUN_NAME="final-test-run"
  SCENARIO_PIPELINERUN_NS="cnv-fbc-tenant"
  SCENARIO_ALLOWED_GIT_REPO_RE=""
  SCENARIO_ALLOW_LANE_DOWNGRADE=""
  SCENARIO_GITHUB_TOKEN="ghp_test_token_default"
  SCENARIO_GITHUB_USERNAME="cnv-bot"
  SCENARIO_SMARTSHEET_TOKEN="sm_test_token_default"
  SCENARIO_SHEET_ID="777000"
  SCENARIO_WEBHOOK_URL="https://hooks.slack.example/services/T00/B00/default"
  UNSET_GITHUB_TOKEN="0"
  UNSET_GITHUB_USERNAME="0"
  UNSET_SMARTSHEET_SECRET="0"
  UNSET_WEBHOOK_URL="0"
  SCENARIO_GETINFO_STEP_BUDGET_SECS=""
  SCENARIO_SMARTSHEET_STEP_BUDGET_SECS=""
  SCENARIO_SMARTSHEET_BUDGET_SECS=""
  SKIP_AUTO_TASKRUN_SYNTHESIS="0"
}

resolve_step_shared_dir() {
  local task_name="$1" step_name="$2"
  local mounted=""
  mounted=$(python3 - "${EXTRACTED_DIR}/pipeline-wiring.json" "${task_name}" "${step_name}" <<'PYEOF'
import json, sys

wiring = json.load(open(sys.argv[1], encoding="utf-8"))
task_obj = (wiring.get("tasks") or {}).get(sys.argv[2]) or {}
declared = set(task_obj.get("volumes") or [])
steps = task_obj.get("steps") or {}
step_obj = steps.get(sys.argv[3]) or (next(iter(steps.values())) if steps and sys.argv[3] == "__first__" else {})
for vm in step_obj.get("volume_mounts") or []:
    if isinstance(vm, dict) and vm.get("mountPath") == "/var/shared" and vm.get("name") in declared:
        sys.stdout.write(vm["name"])
        break
PYEOF
  )
  if [[ -n "${mounted}" ]]; then
    printf '%s' "${SHARED_DIR}"
  else
    mkdir -p "${SANDBOX}/unmounted-${step_name}"
    printf '%s' "${SANDBOX}/unmounted-${step_name}"
  fi
}

resolve_step_env_nul() {
  local task_name="$1" step_name="$2"
  SCENARIO_SNAPSHOT="${SCENARIO_SNAPSHOT}" \
  SCENARIO_CNV_VERSION="${SCENARIO_CNV_VERSION}" \
  SCENARIO_RELEASEPLAN_ID="${SCENARIO_RELEASEPLAN_ID}" \
  SCENARIO_ENVIRONMENT="${SCENARIO_ENVIRONMENT}" \
  SCENARIO_RELEASE="${SCENARIO_RELEASE}" \
  SCENARIO_DEBUG="${SCENARIO_DEBUG}" \
  SCENARIO_PIPELINERUN_NAME="${SCENARIO_PIPELINERUN_NAME}" \
  SCENARIO_PIPELINERUN_NS="${SCENARIO_PIPELINERUN_NS}" \
  SCENARIO_ALLOWED_GIT_REPO_RE="${SCENARIO_ALLOWED_GIT_REPO_RE}" \
  SCENARIO_ALLOW_LANE_DOWNGRADE="${SCENARIO_ALLOW_LANE_DOWNGRADE}" \
  SCENARIO_GITHUB_TOKEN="${SCENARIO_GITHUB_TOKEN}" \
  SCENARIO_GITHUB_USERNAME="${SCENARIO_GITHUB_USERNAME}" \
  SCENARIO_SMARTSHEET_TOKEN="${SCENARIO_SMARTSHEET_TOKEN}" \
  SCENARIO_SHEET_ID="${SCENARIO_SHEET_ID}" \
  SCENARIO_WEBHOOK_URL="${SCENARIO_WEBHOOK_URL}" \
  UNSET_GITHUB_TOKEN="${UNSET_GITHUB_TOKEN}" \
  UNSET_GITHUB_USERNAME="${UNSET_GITHUB_USERNAME}" \
  UNSET_SMARTSHEET_SECRET="${UNSET_SMARTSHEET_SECRET}" \
  UNSET_WEBHOOK_URL="${UNSET_WEBHOOK_URL}" \
  python3 - "${EXTRACTED_DIR}/pipeline-wiring.json" "${task_name}" "${step_name}" <<'PYEOF'
import json, os, re, sys

wiring = json.load(open(sys.argv[1], encoding="utf-8"))
task_name, step_name = sys.argv[2:4]

caller_pipeline_params = {
    "snapshot": os.environ["SCENARIO_SNAPSHOT"],
    "cnv_version": os.environ["SCENARIO_CNV_VERSION"],
    "releaseplan_id": os.environ["SCENARIO_RELEASEPLAN_ID"],
    "environment": os.environ["SCENARIO_ENVIRONMENT"],
    "release": os.environ["SCENARIO_RELEASE"],
    "debug": os.environ["SCENARIO_DEBUG"],
}

resolved_pipeline_params = {}
for p in wiring.get("pipeline_params") or []:
    pname = p["name"]
    if pname in caller_pipeline_params:
        resolved_pipeline_params[pname] = caller_pipeline_params[pname]
    elif p.get("has_default"):
        resolved_pipeline_params[pname] = str(p.get("default", ""))

context_vars = {
    "context.pipelineRun.name": os.environ["SCENARIO_PIPELINERUN_NAME"],
    "context.pipelineRun.namespace": os.environ["SCENARIO_PIPELINERUN_NS"],
}

def subst_tekton(val_str, params_scope):
    def repl_param(m):
        k = m.group(1)
        return params_scope[k] if k in params_scope else m.group(0)
    out = re.sub(r"\$\(params\.([A-Za-z0-9_-]+)\)", repl_param, val_str)
    for ck, cv in context_vars.items():
        out = out.replace(f"$({ck})", cv)
    return out

task_obj = (wiring.get("tasks") or {}).get(task_name) or {}
spec_params = task_obj.get("spec_params") or []
if spec_params:
    resolved_call = {
        k: subst_tekton(str(v), resolved_pipeline_params)
        for k, v in (task_obj.get("call_params") or {}).items()
    }
    step_param_scope = {}
    allow_override = os.environ.get("SCENARIO_ALLOWED_GIT_REPO_RE", "")
    allow_dg_override = os.environ.get("SCENARIO_ALLOW_LANE_DOWNGRADE", "")
    for tp in spec_params:
        tname = tp["name"]
        if tname == "allowed_git_repo_re" and allow_override != "":
            step_param_scope[tname] = allow_override
        elif tname == "allow_lane_downgrade" and allow_dg_override != "":
            step_param_scope[tname] = allow_dg_override
        elif tname in resolved_call:
            step_param_scope[tname] = resolved_call[tname]
        elif tp.get("has_default"):
            step_param_scope[tname] = str(tp.get("default", ""))
else:
    step_param_scope = resolved_pipeline_params

secrets = {
    "cnv-ci-release-token": {},
    "smartsheets": {},
    "slack-cnv-ci-release": {},
}
if os.environ.get("UNSET_GITHUB_TOKEN") != "1":
    secrets["cnv-ci-release-token"]["github_token"] = os.environ["SCENARIO_GITHUB_TOKEN"]
if os.environ.get("UNSET_GITHUB_USERNAME") != "1":
    secrets["cnv-ci-release-token"]["github_username"] = os.environ["SCENARIO_GITHUB_USERNAME"]
if os.environ.get("UNSET_SMARTSHEET_SECRET") != "1":
    secrets["smartsheets"]["token"] = os.environ["SCENARIO_SMARTSHEET_TOKEN"]
    secrets["smartsheets"]["SheetId"] = os.environ["SCENARIO_SHEET_ID"]
if os.environ.get("UNSET_WEBHOOK_URL") != "1":
    secrets["slack-cnv-ci-release"]["cnv-ci-release"] = os.environ["SCENARIO_WEBHOOK_URL"]

steps = task_obj.get("steps") or {}
step_obj = steps.get(step_name) or (next(iter(steps.values())) if steps and step_name == "__first__" else {})

# Intentionally resolves ONLY steps[].env (never envFrom) in exact list order,
# including kubelet $(PREV_ENV) expansion across preceding env entries.
resolved_env = {}
for item in step_obj.get("env") or []:
    if not isinstance(item, dict):
        continue
    ename = item.get("name")
    if not ename:
        continue
    if item.get("valueFrom"):
        sk = (item.get("valueFrom") or {}).get("secretKeyRef") or {}
        sname = sk.get("name", "")
        skey = sk.get("key", "")
        optional = sk.get("optional") is True
        sdict = secrets.get(sname)
        if sdict is None or skey not in sdict:
            if not optional:
                sys.stderr.write(f"CreateContainerConfigError: secret {sname}/{skey} missing and optional!=true\n")
                sys.exit(1)
            continue
        resolved_env[ename] = sdict[skey]
    elif "value" in item:
        val = subst_tekton("" if item.get("value") is None else str(item.get("value")), step_param_scope)
        def repl_kubelet(m):
            ref = m.group(1)
            return resolved_env[ref] if ref in resolved_env else m.group(0)
        val = re.sub(r"\$\(([A-Za-z_][A-Za-z0-9_]*)\)", repl_kubelet, val)
        resolved_env[ename] = val

for k, v in resolved_env.items():
    sys.stdout.buffer.write(f"{k}={v}\0".encode("utf-8"))
PYEOF
}

load_step_env() {
  local task_name="$1" step_name="$2"
  local raw_nul entry k v
  local tmp_nul="${SANDBOX}/tmp/env-${task_name}-${step_name}.nul"
  resolve_step_env_nul "${task_name}" "${step_name}" > "${tmp_nul}" || {
    rm -f "${tmp_nul}"
    return 1
  }
  while IFS= read -r -d '' entry; do
    k="${entry%%=*}"
    v="${entry#*=}"
    if [[ ! "${k}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
      echo "Invalid env variable identifier in YAML: ${k}" >&2
      rm -f "${tmp_nul}"
      return 1
    fi
    printf -v "${k}" '%s' "${v}"
    export "${k?}"
  done < "${tmp_nul}"
  rm -f "${tmp_nul}"
}

run_step_get_info() {
  GET_INFO_EXIT=0
  local step_shared_dir
  step_shared_dir="$(resolve_step_shared_dir "get-info" "get-info")"
  set +e
  {
    (
      unset SNAPSHOT CNV_VERSION RELEASEPLAN_ID ENVIRONMENT RELEASE DEBUG \
        PIPELINERUN_NAME PIPELINERUN_NS PIPELINE_NAME ALLOWED_GIT_REPO_RE ALLOW_LANE_DOWNGRADE \
        github_token github_username SMARTSHEET_TOKEN SHEET_ID WEBHOOK_URL
      export PATH="${SANDBOX}/bin:${PATH}"
      export SANDBOX="${SANDBOX}"
      export BARE_FBC_REPO="${BARE_FBC_REPO}"
      export BARE_PAYLOAD_REPO="${BARE_PAYLOAD_REPO}"
      export TEKTON_RESULTS_DIR="${TEKTON_RESULTS_DIR}"
      export SHARED_DIR="${step_shared_dir}"
      export GIT_CONFIG_GLOBAL="${GIT_CONFIG_GLOBAL}"
      export GIT_CONFIG_NOSYSTEM="1"
      export HOME="${SANDBOX}/home"
      export TMPDIR="${SANDBOX}/tmp"

      load_step_env "get-info" "get-info" || exit 1

      unset GETINFO_STEP_BUDGET_SECS SMARTSHEET_STEP_BUDGET_SECS SMARTSHEET_BUDGET_SECS
      if [[ -n "${SCENARIO_GETINFO_STEP_BUDGET_SECS}" ]]; then
        export GETINFO_STEP_BUDGET_SECS="${SCENARIO_GETINFO_STEP_BUDGET_SECS}"
      fi
      if [[ -n "${SCENARIO_SMARTSHEET_BUDGET_SECS}" ]]; then
        export SMARTSHEET_BUDGET_SECS="${SCENARIO_SMARTSHEET_BUDGET_SECS}"
      fi

      bash "${EXTRACTED_DIR}/step-get-info.sh"
    ) > "${SANDBOX}/get-info.log" 2>&1
    GET_INFO_EXIT=$?
  } 2>/dev/null
  set -e
}

run_step_update_smartsheet() {
  UPDATE_SMARTSHEET_EXIT=0
  local step_shared_dir
  step_shared_dir="$(resolve_step_shared_dir "get-info" "update-smartsheet")"
  set +e
  {
    (
      unset SNAPSHOT CNV_VERSION RELEASEPLAN_ID ENVIRONMENT RELEASE DEBUG \
        PIPELINERUN_NAME PIPELINERUN_NS PIPELINE_NAME ALLOWED_GIT_REPO_RE ALLOW_LANE_DOWNGRADE \
        github_token github_username SMARTSHEET_TOKEN SHEET_ID WEBHOOK_URL
      export PATH="${SANDBOX}/bin:${PATH}"
      export SANDBOX="${SANDBOX}"
      export TEKTON_RESULTS_DIR="${TEKTON_RESULTS_DIR}"
      export SHARED_DIR="${step_shared_dir}"
      export HOME="${SANDBOX}/home"
      export TMPDIR="${SANDBOX}/tmp"

      load_step_env "get-info" "update-smartsheet" || exit 1

      unset GETINFO_STEP_BUDGET_SECS SMARTSHEET_STEP_BUDGET_SECS SMARTSHEET_BUDGET_SECS
      if [[ -n "${SCENARIO_SMARTSHEET_STEP_BUDGET_SECS}" ]]; then
        export SMARTSHEET_STEP_BUDGET_SECS="${SCENARIO_SMARTSHEET_STEP_BUDGET_SECS}"
      fi
      if [[ -n "${SCENARIO_SMARTSHEET_BUDGET_SECS}" ]]; then
        export SMARTSHEET_BUDGET_SECS="${SCENARIO_SMARTSHEET_BUDGET_SECS}"
      fi

      bash "${EXTRACTED_DIR}/step-update-smartsheet.sh"
    ) > "${SANDBOX}/update-smartsheet.log" 2>&1
    UPDATE_SMARTSHEET_EXIT=$?
  } 2>/dev/null
  set -e
}

run_finally_slack() {
  if [[ "${SKIP_AUTO_TASKRUN_SYNTHESIS}" != "1" ]]; then
    synthesize_taskrun_list_from_results "${SCENARIO_PIPELINERUN_NAME}"
  fi
  SLACK_EXIT=0
  set +e
  {
    (
      unset SNAPSHOT CNV_VERSION RELEASEPLAN_ID ENVIRONMENT RELEASE DEBUG \
        PIPELINERUN_NAME PIPELINERUN_NS PIPELINE_NAME ALLOWED_GIT_REPO_RE ALLOW_LANE_DOWNGRADE \
        github_token github_username SMARTSHEET_TOKEN SHEET_ID WEBHOOK_URL
      export PATH="${SANDBOX}/bin:${PATH}"
      export SANDBOX="${SANDBOX}"
      export HOME="${SANDBOX}/home"
      export TMPDIR="${SANDBOX}/tmp"

      load_step_env "slack-webhook-notification" "__first__" || exit 1

      bash "${EXTRACTED_DIR}/step-slack.sh"
    ) > "${SANDBOX}/slack.log" 2>&1
    SLACK_EXIT=$?
  } 2>/dev/null
  set -e
}

kubectl_call_count() {
  if [[ -f "${SANDBOX}/kubectl-calls.jsonl" ]]; then
    wc -l < "${SANDBOX}/kubectl-calls.jsonl" | tr -d ' '
  else
    echo "0"
  fi
}

curl_call_count() {
  if [[ -f "${SANDBOX}/curl-requests.jsonl" ]]; then
    wc -l < "${SANDBOX}/curl-requests.jsonl" | tr -d ' '
  else
    echo "0"
  fi
}

smartsheet_put_count() {
  if [[ -f "${SANDBOX}/smartsheet-puts.jsonl" ]]; then
    wc -l < "${SANDBOX}/smartsheet-puts.jsonl" | tr -d ' '
  else
    echo "0"
  fi
}

last_smartsheet_put() {
  tail -n 1 "${SANDBOX}/smartsheet-puts.jsonl" 2>/dev/null || true
}

slack_post_count() {
  if [[ -f "${SANDBOX}/slack-posts.jsonl" ]]; then
    wc -l < "${SANDBOX}/slack-posts.jsonl" | tr -d ' '
  else
    echo "0"
  fi
}

last_slack_text() {
  local line
  line="$(tail -n 1 "${SANDBOX}/slack-posts.jsonl" 2>/dev/null || true)"
  if [[ -n "${line}" ]]; then
    jq -r '.text // empty' <<< "${line}" 2>/dev/null || true
  fi
}

git_op_count() {
  local pattern="$1"
  if [[ -f "${SANDBOX}/git-ops.log" ]]; then
    grep -cF "${pattern}" "${SANDBOX}/git-ops.log" 2>/dev/null || true
  else
    echo "0"
  fi
}

read_pushed_payload() {
  local rel_path="$1"
  "${REAL_GIT}" -C "${BARE_PAYLOAD_REPO}" show "main:${rel_path}" 2>/dev/null || true
}

# Evaluates whether finally.slack-webhook-notification's YAML `when:` expression
# would fire given tasks_status ("Succeeded" or "Failed") and current results.
evaluate_slack_when_gate() {
  local pipeline_yaml="$1" tasks_status="$2" forced_rel_failed="${3:-}"
  python3 - "${pipeline_yaml}" "${TEKTON_RESULTS_DIR}" "${tasks_status}" "${forced_rel_failed}" <<'PYEOF'
import os, re, sys, yaml

yaml_path, res_dir, tasks_status, forced_rel_failed = sys.argv[1:5]
doc = next(d for d in yaml.safe_load_all(open(yaml_path, encoding="utf-8")) if isinstance(d, dict))
slack = next((t for t in (doc.get("spec", {}).get("finally") or []) if t.get("name") == "slack-webhook-notification"), {})
when_list = slack.get("when") or []

def resolve(expr):
    expr = str(expr)
    expr = expr.replace("$(tasks.status)", tasks_status)
    def repl(m):
        rname = m.group(1)
        if rname == "release-failed" and forced_rel_failed:
            return forced_rel_failed
        fp = os.path.join(res_dir, rname)
        return open(fp, encoding="utf-8").read() if os.path.isfile(fp) else ""
    return re.sub(r'\$\(tasks\.get-info\.results\.([A-Za-z0-9_-]+)\)', repl, expr)

fires = True
for w in when_list:
    inp = resolve(w.get("input", ""))
    op = w.get("operator", "in")
    vals = [str(v) for v in (w.get("values") or [])]
    if op == "in" and inp not in vals:
        fires = False
    elif op == "notin" and inp in vals:
        fires = False

print("true" if fires else "false")
PYEOF
}
