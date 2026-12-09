#!/usr/bin/env bash
# Offline 4-layer ATDD suite for datadog/send-datadog-notification.yaml (VMER-2649).
#
# Layer 1: Domain scenarios (T-1..T-7d)
# Layer 2: Domain DSL assertions (meta JSON, tags, UTF-8/byte budget, secret leak checks)
# Layer 3: Protocol driver (run_notification_task, mock kubectl/curl, SA token)
# Layer 4: Runtime YAML extraction (zero duplicated bash from send-datadog-notification.yaml)
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TASK_FILE="${REPO_ROOT}/datadog/send-datadog-notification.yaml"
LIB_DIR="${REPO_ROOT}/tests/lib"

if [[ ! -f "${TASK_FILE}" ]]; then
  echo "FAIL: SUT not found: ${TASK_FILE}"
  exit 1
fi

# shellcheck source=tests/lib/extractor.sh
source "${LIB_DIR}/extractor.sh"
# shellcheck source=tests/lib/dd_scenarios_v12.sh
source "${LIB_DIR}/dd_scenarios_v12.sh"

WORK_ROOT="$(mktemp -d)"
cleanup_tmp_files() {
  rm -rf "${WORK_ROOT}"
}
trap cleanup_tmp_files EXIT

PASS_COUNT=0
FAIL_COUNT=0

pass() {
  echo "ok - $1"
  PASS_COUNT=$((PASS_COUNT + 1))
}

fail() {
  echo "not ok - $1"
  FAIL_COUNT=$((FAIL_COUNT + 1))
}

assert_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "${actual}" == "${expected}" ]]; then
    pass "${desc}"
  else
    fail "${desc} (expected=${expected@Q}, got=${actual@Q})"
  fi
}

# ============================================================================
# LAYER 4: Runtime SUT Extraction & Static Contract Checks
# ============================================================================
EXTRACTED_SCRIPT="${WORK_ROOT}/extracted-script.sh"
EXTRACTED_ENV_JSON="${WORK_ROOT}/extracted-env.json"
EXTRACTED_STEP_JSON="${WORK_ROOT}/extracted-step.json"
EXTRACTED_PARAMS_JSON="${WORK_ROOT}/extracted-params.json"
EXTRACTED_META_JSON="${WORK_ROOT}/extracted-meta.json"

python3 - "${TASK_FILE}" "${EXTRACTED_SCRIPT}" "${EXTRACTED_ENV_JSON}" "${EXTRACTED_STEP_JSON}" "${EXTRACTED_PARAMS_JSON}" "${EXTRACTED_META_JSON}" <<'PYEOF'
import json, sys, yaml

task_file, script_out, env_out, step_out, params_out, meta_out = sys.argv[1:7]
with open(task_file, "r", encoding="utf-8") as f:
    doc = yaml.safe_load(f)

step = doc["spec"]["steps"][0]
with open(script_out, "w", encoding="utf-8") as f:
    f.write(step["script"])
with open(env_out, "w", encoding="utf-8") as f:
    json.dump(step.get("env", []), f)
with open(step_out, "w", encoding="utf-8") as f:
    json.dump({"onError": step.get("onError"), "env": step.get("env", [])}, f)
with open(params_out, "w", encoding="utf-8") as f:
    json.dump(doc["spec"].get("params", []), f)
with open(meta_out, "w", encoding="utf-8") as f:
    json.dump(doc.get("metadata", {}), f)
PYEOF

assert_task_yaml_static_contract() {
  local check_out
  if check_out=$(python3 - "${EXTRACTED_SCRIPT}" "${EXTRACTED_STEP_JSON}" "${EXTRACTED_PARAMS_JSON}" <<'PYEOF'
import json, re, sys

script_path, step_path, params_path = sys.argv[1:4]
script = open(script_path, encoding="utf-8").read()
step = json.load(open(step_path, encoding="utf-8"))
env_list = step.get("env", [])
params_list = json.load(open(params_path, encoding="utf-8"))

errors = []
interp = sorted(set(re.findall(r'\$\(params[.\[][A-Za-z0-9_.\-\[\]"\']*\)?', script)))
if interp:
    errors.append(f"script still contains $(params.*) interpolations: {interp}")

if step.get("onError") != "continue":
    errors.append(f"steps[0].onError must be 'continue', got {step.get('onError')!r}")

param_names = [p["name"] for p in params_list]
if "konflux-base-url" not in param_names:
    errors.append("spec.params missing 'konflux-base-url'")

bound_params = set()
param_indices = []
secret_indices = []
secret_optional_map = {}

for idx, item in enumerate(env_list):
    name = item.get("name", "")
    val = item.get("value")
    if val is not None:
        sval = str(val)
        m = re.fullmatch(r'\$\(params\.([A-Za-z0-9_-]+)\)', sval)
        if m:
            bound_params.add(m.group(1))
        if re.search(r'\$\(params[.\[]', sval):
            param_indices.append(idx)
    skr = (item.get("valueFrom") or {}).get("secretKeyRef")
    if isinstance(skr, dict):
        secret_indices.append(idx)
        secret_optional_map[name] = skr.get("optional")

missing_bindings = [p for p in param_names if p not in bound_params]
if missing_bindings:
    errors.append(f"steps[0].env missing $(params.*) bindings for: {missing_bindings}")

for skey in ("DD_API_KEY", "DD_SITE"):
    if skey not in secret_optional_map:
        errors.append(f"steps[0].env missing secretKeyRef for {skey}")
    elif secret_optional_map[skey] is not True:
        errors.append(f"steps[0].env {skey} secretKeyRef.optional must be True, got {secret_optional_map[skey]!r}")

if param_indices and secret_indices and min(secret_indices) <= max(param_indices):
    errors.append(
        f"secretKeyRef env entries (indices {secret_indices}) must appear after all $(params.*) env entries (max index {max(param_indices)})"
    )

if errors:
    print("; ".join(errors))
    sys.exit(1)
PYEOF
  ); then
    pass "static: zero \$(params[.[), onError=continue, secretKeyRef optional+ordering, all params bound"
  else
    fail "static: ${check_out}"
  fi

  local task_ver
  task_ver=$(jq -r '.labels["app.kubernetes.io/version"] // ""' "${EXTRACTED_META_JSON}" 2>/dev/null || true)
  assert_eq 'static: metadata.labels["app.kubernetes.io/version"] == "1.2"' "1.2" "${task_ver}"
}

# ============================================================================
# LAYER 3: Protocol Driver (Mock kubectl, Mock curl, SA token)
# ============================================================================
CASE_TMP=""
LAST_RUN_EXIT=0

setup_case_env() {
  local case_name="$1"
  CASE_TMP="${WORK_ROOT}/${case_name}"
  rm -rf "${CASE_TMP}"
  mkdir -p "${CASE_TMP}/bin" "${CASE_TMP}/sa" "${CASE_TMP}/fixture-logs" "${CASE_TMP}/tmp"

  printf '%s' "MOCK-CA-CERT" > "${CASE_TMP}/sa/ca.crt"
  printf '%s' "SUPER_SECRET_SA_BEARER_TOKEN_67890" > "${CASE_TMP}/sa/token"
  echo '{"apiVersion":"tekton.dev/v1","kind":"PipelineRun","metadata":{"name":"placeholder"},"spec":{"params":[]},"status":{}}' \
    > "${CASE_TMP}/fixture-pipelinerun.json"
  echo '{"apiVersion":"tekton.dev/v1","kind":"TaskRunList","items":[]}' \
    > "${CASE_TMP}/fixture-taskruns.json"
  echo '0' > "${CASE_TMP}/curl-count"
  : > "${CASE_TMP}/kubectl-calls.jsonl"

  # Mock kubectl (never prints SA token!)
  cat > "${CASE_TMP}/bin/kubectl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

python3 - "${CASE_TMP}/kubectl-calls.jsonl" "${EXPECTED_SA_TOKEN:-}" "$@" <<'PYEOF'
import json, sys

log_path, expected_token, *args = sys.argv[1:]
has_server = "--server=https://kubernetes.default.svc" in args
has_ca = False
has_kubeconfig_null = False
token_matched = False
redacted_args = []
positional = []
skip_next = False

for i, a in enumerate(args):
    if skip_next:
        skip_next = False
        continue
    if a.startswith("--certificate-authority="):
        has_ca = bool(a.split("=", 1)[1])
        redacted_args.append(a)
    elif a == "--certificate-authority" and i + 1 < len(args):
        has_ca = bool(args[i + 1])
        redacted_args.extend([a, args[i + 1]])
        skip_next = True
    elif a == "--kubeconfig=/dev/null":
        has_kubeconfig_null = True
        redacted_args.append(a)
    elif a == "--kubeconfig" and i + 1 < len(args) and args[i + 1] == "/dev/null":
        has_kubeconfig_null = True
        redacted_args.extend([a, args[i + 1]])
        skip_next = True
    elif a.startswith("--token="):
        val = a.split("=", 1)[1]
        token_matched = bool(expected_token) and (val == expected_token)
        redacted_args.append("--token=<REDACTED>")
    elif a == "--token" and i + 1 < len(args):
        token_matched = bool(expected_token) and (args[i + 1] == expected_token)
        redacted_args.extend(["--token", "<REDACTED>"])
        skip_next = True
    else:
        redacted_args.append(a)
        if not a.startswith("-"):
            positional.append(a)

subcmd = " ".join(positional[:2]) if positional else ""
with open(log_path, "a", encoding="utf-8") as f:
    f.write(json.dumps({
        "has_server": has_server,
        "has_ca": has_ca,
        "has_kubeconfig_null": has_kubeconfig_null,
        "token_matched": token_matched,
        "subcmd": subcmd,
        "args": redacted_args,
    }) + "\n")
PYEOF

if [[ "${MOCK_KUBECTL_RBAC_FAIL:-0}" == "1" ]]; then
  echo "Error from server (Forbidden): pipelineruns.tekton.dev is forbidden" >&2
  exit 1
fi

# Strip global flags to inspect subcommand
pos=()
container=""
tail_n=""
i=0
argv=("$@")
while (( i < ${#argv[@]} )); do
  a="${argv[$i]}"
  case "$a" in
    --server=*|--certificate-authority=*|--token=*|--request-timeout=*|--limit-bytes=*|--kubeconfig=*)
      ;;
    --tail=*)
      tail_n="${a#*=}"
      ;;
    --tail)
      i=$((i + 1))
      tail_n="${argv[$i]:-}"
      ;;
    --server|--certificate-authority|--token|--request-timeout|--limit-bytes|--kubeconfig|-n|-l|-o)
      i=$((i + 1))
      ;;
    -c)
      i=$((i + 1))
      container="${argv[$i]:-}"
      ;;
    -c*)
      container="${a#-c}"
      ;;
    -*)
      ;;
    *)
      pos+=("$a")
      ;;
  esac
  i=$((i + 1))
done

cmd="${pos[0]:-}"
kind="${pos[1]:-}"

if [[ "${cmd}" == "get" && "${kind}" == pipelinerun* ]]; then
  cat "${CASE_TMP}/fixture-pipelinerun.json"
  exit 0
elif [[ "${cmd}" == "get" && "${kind}" == taskrun* ]]; then
  cat "${CASE_TMP}/fixture-taskruns.json"
  exit 0
elif [[ "${cmd}" == "logs" ]]; then
  if [[ "${MOCK_KUBECTL_MISSING_LOGS:-0}" == "1" ]]; then
    echo "Error from server (NotFound): pod logs missing" >&2
    exit 1
  fi
  pod="${pos[1]:-}"
  log_file=""
  if [[ -n "${pod}" && -n "${container}" && -f "${CASE_TMP}/fixture-logs/${pod}/${container}.log" ]]; then
    log_file="${CASE_TMP}/fixture-logs/${pod}/${container}.log"
  elif [[ -n "${container}" && -f "${CASE_TMP}/fixture-logs/${container}.log" ]]; then
    log_file="${CASE_TMP}/fixture-logs/${container}.log"
  else
    echo "Error from server (NotFound): container \"${container}\" in pod \"${pod}\" not found" >&2
    exit 1
  fi
  if [[ "${tail_n}" =~ ^[0-9]+$ ]]; then
    tail -n "${tail_n}" "${log_file}"
  else
    cat "${log_file}"
  fi
  exit 0
fi

echo "Mock kubectl: unsupported command: ${pos[*]:-}" >&2
exit 1
EOF
  chmod +x "${CASE_TMP}/bin/kubectl"

  # Mock curl (never prints DD_API_KEY!)
  cat > "${CASE_TMP}/bin/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

cnt=$(cat "${CASE_TMP}/curl-count" 2>/dev/null || echo 0)
echo $((cnt + 1)) > "${CASE_TMP}/curl-count"

out_file=""
write_fmt=""
data_arg=""
url=""
api_key_matched="false"

argv=("$@")
i=0
while (( i < ${#argv[@]} )); do
  a="${argv[$i]}"
  case "$a" in
    -o)
      i=$((i + 1))
      out_file="${argv[$i]:-}"
      ;;
    -o*)
      out_file="${a#-o}"
      ;;
    -w)
      i=$((i + 1))
      write_fmt="${argv[$i]:-}"
      ;;
    -w*)
      write_fmt="${a#-w}"
      ;;
    -X|--connect-timeout|--max-time|--retry)
      i=$((i + 1))
      ;;
    -H)
      i=$((i + 1))
      hdr="${argv[$i]:-}"
      if [[ "${hdr,,}" == dd-api-key:* ]]; then
        val="${hdr#*:}"
        val="${val#"${val%%[![:space:]]*}"}"
        if [[ -n "${EXPECTED_DD_API_KEY:-}" && "${val}" == "${EXPECTED_DD_API_KEY}" ]]; then
          api_key_matched="true"
        fi
      fi
      ;;
    -d|--data|--data-raw|--data-binary)
      i=$((i + 1))
      data_arg="${argv[$i]:-}"
      ;;
    --data=*|--data-raw=*|--data-binary=*)
      data_arg="${a#*=}"
      ;;
    -s|-S|--silent|--show-error|--retry-all-errors|-f)
      ;;
    http://*|https://*)
      url="$a"
      ;;
  esac
  i=$((i + 1))
done

if [[ "${data_arg}" == @* ]]; then
  cp "${data_arg#@}" "${CASE_TMP}/captured-dd-payload.json"
else
  printf '%s' "${data_arg}" > "${CASE_TMP}/captured-dd-payload.json"
fi

python3 - "${CASE_TMP}/curl-meta.json" "${url}" "${api_key_matched}" <<'PYEOF'
import json, sys
out, url, matched = sys.argv[1:4]
with open(out, "w", encoding="utf-8") as f:
    json.dump({"url": url, "api_key_matched": matched == "true"}, f)
PYEOF

http_code="${MOCK_CURL_HTTP_CODE:-202}"
curl_exit="${MOCK_CURL_EXIT:-0}"

if [[ "${curl_exit}" -ne 0 ]]; then
  exit "${curl_exit}"
fi

if [[ -n "${out_file}" ]]; then
  if [[ "${http_code}" -ge 200 && "${http_code}" -lt 300 ]]; then
    printf '{"status":"ok"}' > "${out_file}"
  else
    printf '{"errors":["mock http %s"]}' "${http_code}" > "${out_file}"
  fi
fi
if [[ "${write_fmt}" == *"%{http_code}"* ]]; then
  printf '%s' "${http_code}"
fi
EOF
  chmod +x "${CASE_TMP}/bin/curl"
}

run_notification_task() {
  local pipeline_name="${1:-build-container}"
  local pipeline_status="${2:-Succeeded}"
  local pipelinerun_name="${3-test-pr-1}"
  local namespace="${4-v4-21-openshift-virtualization-tenant}"
  local tags="${5:-}"
  local konflux_ui_url="${6:-}"
  local konflux_base_url="${7:-}"
  local debug="${8:-false}"
  local dd_api_key="${9-SUPER_SECRET_DD_KEY_12345}"
  local dd_site="${10:-datadoghq.eu}"
  local rbac_fail="${11:-0}"

  local env_exports
  env_exports=$(python3 - "${EXTRACTED_ENV_JSON}" \
    "${pipeline_name}" "${pipeline_status}" "${pipelinerun_name}" "${namespace}" \
    "${tags}" "${konflux_ui_url}" "${konflux_base_url}" "${debug}" <<'PYEOF'
import json, re, shlex, sys

env_path = sys.argv[1]
params_map = {
    "pipeline-name": sys.argv[2],
    "pipeline-status": sys.argv[3],
    "pipelinerun-name": sys.argv[4],
    "namespace": sys.argv[5],
    "tags": sys.argv[6],
    "konflux-ui-url": sys.argv[7],
    "konflux-base-url": sys.argv[8],
    "debug": sys.argv[9],
}
env_list = json.load(open(env_path, encoding="utf-8"))
for item in env_list:
    name = item.get("name", "")
    val = item.get("value")
    if not name or val is None:
        continue
    m = re.fullmatch(r'\$\(params\.([A-Za-z0-9_-]+)\)', str(val))
    if m and m.group(1) in params_map:
        print(f"export {name}={shlex.quote(params_map[m.group(1)])}")
PYEOF
  )

  set +e
  (
    export PATH="${CASE_TMP}/bin:${PATH}"
    export CASE_TMP="${CASE_TMP}"
    export KUBE_SA_DIR="${CASE_TMP}/sa"
    export TMPDIR="${CASE_TMP}/tmp"
    export EXPECTED_SA_TOKEN="SUPER_SECRET_SA_BEARER_TOKEN_67890"
    export EXPECTED_DD_API_KEY="${dd_api_key}"
    export MOCK_KUBECTL_RBAC_FAIL="${rbac_fail}"
    export MOCK_KUBECTL_MISSING_LOGS="${MOCK_KUBECTL_MISSING_LOGS:-0}"
    export MOCK_CURL_HTTP_CODE="${MOCK_CURL_HTTP_CODE:-202}"
    export MOCK_CURL_EXIT="${MOCK_CURL_EXIT:-0}"
    if [[ -n "${RUN_LC_ALL:-}" ]]; then
      export LC_ALL="${RUN_LC_ALL}"
    fi

    if [[ "${dd_api_key}" == "__UNSET__" ]]; then
      unset DD_API_KEY
      export EXPECTED_DD_API_KEY=""
    else
      export DD_API_KEY="${dd_api_key}"
    fi
    export DD_SITE="${dd_site}"

    eval "${env_exports}"
    bash "${EXTRACTED_SCRIPT}"
  ) > "${CASE_TMP}/run-output.log" 2>&1
  LAST_RUN_EXIT=$?
  set -e
}

# ============================================================================
# LAYER 2: Domain DSL Assertions
# ============================================================================
extract_meta_json() {
  local payload_file="${CASE_TMP}/captured-dd-payload.json"
  if [[ ! -s "${payload_file}" ]]; then
    return 1
  fi
  python3 - "${payload_file}" <<'PYEOF'
import json, re, sys

payload = json.load(open(sys.argv[1], encoding="utf-8"))
text = payload.get("text", "")
matches = re.findall(r'```json:build-status-meta\n(.*?)\n```', text, flags=re.DOTALL)
if len(matches) != 1:
    sys.stderr.write(f"expected 1 json:build-status-meta block, found {len(matches)}\n")
    sys.exit(1)
obj = json.loads(matches[0])
if not isinstance(obj, dict):
    sys.stderr.write("json:build-status-meta is not a JSON object\n")
    sys.exit(1)
print(json.dumps(obj))
PYEOF
}

assert_meta_jq() {
  local expr="$1" desc="$2"
  local meta_json
  if ! meta_json=$(extract_meta_json 2>/dev/null); then
    fail "${desc} (missing or invalid json:build-status-meta block)"
    return
  fi
  if jq -e "${expr}" >/dev/null 2>&1 <<< "${meta_json}"; then
    pass "${desc}"
  else
    fail "${desc} (jq '${expr}' failed on ${meta_json})"
  fi
}

assert_has_tag() {
  local tag="$1" desc="$2"
  local payload_file="${CASE_TMP}/captured-dd-payload.json"
  if [[ -s "${payload_file}" ]] && jq -e --arg t "${tag}" '.tags | index($t) != null' "${payload_file}" >/dev/null 2>&1; then
    pass "${desc}"
  else
    local got=""
    [[ -s "${payload_file}" ]] && got=$(jq -c '.tags' "${payload_file}" 2>/dev/null || true)
    fail "${desc} (missing tag ${tag@Q} in ${got})"
  fi
}

assert_no_tag_prefix() {
  local prefix="$1" desc="$2"
  local payload_file="${CASE_TMP}/captured-dd-payload.json"
  if [[ -s "${payload_file}" ]] && jq -e --arg p "${prefix}" '[.tags[] | strings | select(startswith($p))] | length == 0' "${payload_file}" >/dev/null 2>&1; then
    pass "${desc}"
  else
    local got=""
    [[ -s "${payload_file}" ]] && got=$(jq -c --arg p "${prefix}" '[.tags[] | strings | select(startswith($p))]' "${payload_file}" 2>/dev/null || true)
    fail "${desc} (unexpected tags with prefix ${prefix@Q}: ${got})"
  fi
}

assert_tag_count() {
  local tag="$1" expected_count="$2" desc="$3"
  local payload_file="${CASE_TMP}/captured-dd-payload.json"
  local actual=0
  if [[ -s "${payload_file}" ]]; then
    actual=$(jq --arg t "${tag}" '[.tags[] | strings | select(. == $t)] | length' "${payload_file}" 2>/dev/null || echo 0)
  fi
  assert_eq "${desc}" "${expected_count}" "${actual}"
}

assert_tags_max_len() {
  local max_len="$1" desc="$2"
  local payload_file="${CASE_TMP}/captured-dd-payload.json"
  if [[ -s "${payload_file}" ]] && jq -e --argjson m "${max_len}" 'all(.tags[]; length <= $m)' "${payload_file}" >/dev/null 2>&1; then
    pass "${desc}"
  else
    fail "${desc}"
  fi
}

assert_text_envelope_and_size() {
  local max_bytes="$1" desc="$2"
  local payload_file="${CASE_TMP}/captured-dd-payload.json"
  if [[ ! -s "${payload_file}" ]]; then
    fail "${desc} (no captured payload)"
    return
  fi
  local res
  if res=$(python3 - "${payload_file}" "${max_bytes}" <<'PYEOF'
import json, subprocess, sys

payload = json.load(open(sys.argv[1], encoding="utf-8"))
max_bytes = int(sys.argv[2])
text = payload.get("text", "")
raw = text.encode("utf-8")
errs = []

if not text.startswith("%%%\n```json:build-status-meta\n"):
    errs.append("does not start with %%%\\n```json:build-status-meta\\n")
if not (text.endswith("\n%%%") or text.endswith("\n%%%\n")):
    errs.append("does not end with \\n%%%")
if len(raw) > max_bytes:
    errs.append(f"byte length {len(raw)} > {max_bytes}")
if "\ufffd" in text:
    errs.append("contains U+FFFD replacement characters")

p = subprocess.run(["iconv", "-f", "UTF-8", "-t", "UTF-8"], input=raw, capture_output=True)
if p.returncode != 0:
    errs.append("iconv UTF-8 validation failed")

if errs:
    print("; ".join(errs))
    sys.exit(1)
print(f"bytes={len(raw)}")
PYEOF
  ); then
    pass "${desc} (${res})"
  else
    fail "${desc} (${res})"
  fi
}

assert_meta_above_sections() {
  local desc="$1"
  local payload_file="${CASE_TMP}/captured-dd-payload.json"
  if [[ ! -s "${payload_file}" ]]; then
    fail "${desc} (no captured payload)"
    return
  fi
  if python3 - "${payload_file}" <<'PYEOF'
import json, sys
text = json.load(open(sys.argv[1], encoding="utf-8")).get("text", "")
meta_idx = text.find("```json:build-status-meta")
if meta_idx < 0:
    sys.exit(1)
for sec in ("### Run Details", "### Failure Details", "### Logs"):
    idx = text.find(sec)
    if idx != -1 and idx < meta_idx:
        sys.exit(1)
PYEOF
  then
    pass "${desc}"
  else
    fail "${desc}"
  fi
}

assert_zero_secret_leaks() {
  local desc="$1"
  shift
  local leaked=0
  for secret in "$@"; do
    for f in "${CASE_TMP}/run-output.log" "${CASE_TMP}/captured-dd-payload.json" "${CASE_TMP}/kubectl-calls.jsonl" "${CASE_TMP}/curl-meta.json"; do
      if [[ -f "${f}" ]] && grep -qF "${secret}" "${f}"; then
        leaked=1
      fi
    done
  done
  if [[ "${leaked}" -eq 0 ]]; then
    pass "${desc}"
  else
    fail "${desc} (secret value leaked in output or logs)"
  fi
}

assert_kctl_hygiene() {
  local desc="$1"
  local require_token="${2:-true}"
  local calls_file="${CASE_TMP}/kubectl-calls.jsonl"
  local res
  if res=$(python3 - "${calls_file}" "${require_token}" <<'PYEOF'
import json, sys

calls = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8") if line.strip()]
require_token = sys.argv[2] == "true"
if not calls:
    print("no kubectl calls recorded")
    sys.exit(1)
bare = [c["subcmd"] for c in calls if not c["has_server"]]
if bare:
    print(f"kubectl called without --server=https://kubernetes.default.svc: {bare}")
    sys.exit(1)
tr_calls = [c for c in calls if c["subcmd"] == "get taskrun"]
if len(tr_calls) > 1:
    print(f"get taskrun called {len(tr_calls)} times (expected <= 1)")
    sys.exit(1)
if require_token and not any(c["token_matched"] for c in calls):
    print("expected SA token from KUBE_SA_DIR to be passed to kubectl")
    sys.exit(1)
if require_token and not all(c.get("has_ca") for c in calls):
    print("expected --certificate-authority on all kubectl calls")
    sys.exit(1)
PYEOF
  ); then
    pass "${desc}"
  else
    fail "${desc} (${res})"
  fi
}

assert_curl_meta() {
  local desc="$1"
  local expected_url="${2:-https://api.datadoghq.eu/api/v1/events}"
  local expected_key_matched="${3:-true}"
  local meta_file="${CASE_TMP}/curl-meta.json"
  if [[ ! -s "${meta_file}" ]]; then
    fail "${desc} (missing curl-meta.json)"
    return
  fi
  if jq -e --arg u "${expected_url}" --argjson km "${expected_key_matched}" \
    '.url == $u and .api_key_matched == $km' "${meta_file}" >/dev/null 2>&1; then
    pass "${desc}"
  else
    fail "${desc} (got $(cat "${meta_file}" 2>/dev/null || true))"
  fi
}

assert_payload_jq() {
  local expr="$1" desc="$2"
  local payload_file="${CASE_TMP}/captured-dd-payload.json"
  if [[ ! -s "${payload_file}" ]]; then
    fail "${desc} (no captured payload)"
    return
  fi
  if jq -e "${expr}" "${payload_file}" >/dev/null 2>&1; then
    pass "${desc}"
  else
    fail "${desc} (jq '${expr}' failed on payload)"
  fi
}

# ============================================================================
# LAYER 1: Scenarios
# ============================================================================
echo "# Static contract assertions"
assert_task_yaml_static_contract

# ----------------------------------------------------------------------------
# T-1a: build-container + multi-arch roxctl-scan + 132-char IMAGE_URL
# ----------------------------------------------------------------------------
echo "# T-1a: build-container multi-arch roxctl-scan + 132-char IMAGE_URL"
setup_case_env "t1a_build_container"

IMAGE_132="quay.io/redhat-user-workloads/cnv-tenant/virt-operator-v4-21-container-image:v4.21.0-rhel9-20261203-1796289708-0123456789abcdef01234"
# Ensure exact 132-char URL
assert_eq "T-1a fixture IMAGE_URL is 132 chars" "132" "${#IMAGE_132}"
IMAGE_DIGEST="sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
COMMIT_40="a1b2c3d4e5f60718293a4b5c6d7e8f9012345678"

cat > "${CASE_TMP}/fixture-pipelinerun.json" <<EOF
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "virt-operator-v4-21-abcde",
    "namespace": "v4-21-openshift-virtualization-tenant",
    "labels": {
      "appstudio.openshift.io/application": "virt-operator-v4-21",
      "appstudio.openshift.io/component": "virt-operator-v4-21",
      "pipelinesascode.tekton.dev/event-type": "push"
    },
    "annotations": {
      "build.appstudio.redhat.com/commit_sha": "${COMMIT_40}"
    }
  },
  "spec": {
    "params": [
      {"name": "git-url", "value": "https://github.com/openshift-cnv/kubevirt"},
      {"name": "revision", "value": "${COMMIT_40}"},
      {"name": "output-image", "value": "${IMAGE_132}"}
    ]
  },
  "status": {
    "startTime": "2026-12-03T09:00:00Z",
    "completionTime": "2026-12-03T09:15:30Z",
    "conditions": [{"type": "Succeeded", "status": "True", "reason": "Succeeded"}],
    "results": [
      {"name": "IMAGE_URL", "value": "${IMAGE_132}"},
      {"name": "IMAGE_DIGEST", "value": "${IMAGE_DIGEST}"},
      {"name": "CHAINS-GIT_COMMIT", "value": "${COMMIT_40}"}
    ]
  }
}
EOF

cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {
        "name": "virt-operator-v4-21-abcde-roxctl-scan-amd64",
        "labels": {"tekton.dev/pipelineTask": "roxctl-scan"}
      },
      "spec": {"params": [{"name": "PLATFORM", "value": "linux/amd64"}]},
      "status": {
        "conditions": [{"type": "Succeeded", "status": "True"}],
        "results": [
          {
            "name": "SCAN_OUTPUT",
            "value": "{\"vulnerabilities\":{\"critical\":0,\"high\":1,\"medium\":5,\"low\":0},\"unpatched_vulnerabilities\":{\"critical\":0,\"high\":1,\"medium\":0,\"low\":0}}"
          }
        ]
      }
    },
    {
      "metadata": {
        "name": "virt-operator-v4-21-abcde-roxctl-scan-arm64",
        "labels": {"tekton.dev/pipelineTask": "roxctl-scan"}
      },
      "spec": {"params": [{"name": "PLATFORM", "value": "linux/arm64"}]},
      "status": {
        "conditions": [{"type": "Succeeded", "status": "True"}],
        "results": [
          {
            "name": "SCAN_OUTPUT",
            "value": "{\"vulnerabilities\":{\"critical\":0,\"high\":2,\"medium\":3,\"low\":0},\"unpatched_vulnerabilities\":{\"critical\":0,\"high\":0,\"medium\":0,\"low\":0}}"
          }
        ]
      }
    }
  ]
}
EOF

run_notification_task "build-container" "Succeeded" "virt-operator-v4-21-abcde" "v4-21-openshift-virtualization-tenant"
assert_eq "T-1a exits 0" "0" "${LAST_RUN_EXIT}"
assert_text_envelope_and_size 3900 "T-1a text envelope + <=3900B UTF-8"
assert_meta_jq '.schemaVersion == 1' "T-1a schemaVersion == 1"
assert_meta_jq ".image == \"${IMAGE_132}\"" "T-1a full 132-char .image preserved"
assert_meta_jq ".imageDigest == \"${IMAGE_DIGEST}\"" "T-1a .imageDigest preserved"
assert_meta_jq ".gitCommit == \"${COMMIT_40}\"" "T-1a 40-char .gitCommit preserved"
assert_meta_jq '.startTime == "2026-12-03T09:00:00Z"' "T-1a .startTime preserved"
assert_meta_jq '.completionTime == "2026-12-03T09:15:30Z"' "T-1a .completionTime preserved"
assert_meta_jq '.cves == "0C / 2H / 5M / 0L"' "T-1a worst-case multi-arch .cves"
assert_meta_jq '.unpatchedCves == "0C / 1H / 0M / 0L"' "T-1a worst-case multi-arch .unpatchedCves"
assert_has_tag "commit_sha:${COMMIT_40}" "T-1a emits commit_sha:<40-char> tag"
assert_tags_max_len 200 "T-1a all tags <= 200 chars"
assert_kctl_hygiene "T-1a kctl hygiene (--server, --certificate-authority, token, single get taskrun)"
assert_curl_meta "T-1a curl posts to datadoghq.eu with matching DD-API-KEY"
assert_payload_jq '(.aggregation_key | type == "string") and (.aggregation_key | length > 0)' \
  "T-1a payload includes non-empty aggregation_key"

# ----------------------------------------------------------------------------
# T-1b: hco-bundle-registry + parse-core-params SCRIPT_OUTPUT
# ----------------------------------------------------------------------------
echo "# T-1b: hco-bundle-registry parse-core-params enrichment"
setup_case_env "t1b_hco_bundle"

cat > "${CASE_TMP}/fixture-pipelinerun.json" <<EOF
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "hco-bundle-registry-v4-21-xyz",
    "namespace": "v4-21-openshift-virtualization-tenant",
    "labels": {
      "appstudio.openshift.io/application": "hco-bundle-registry-v4-21",
      "appstudio.openshift.io/component": "hco-bundle-registry-v4-21",
      "pipelinesascode.tekton.dev/event-type": "push"
    },
    "annotations": {
      "build.appstudio.redhat.com/commit_sha": "${COMMIT_40}"
    }
  },
  "spec": {"params": []},
  "status": {
    "startTime": "2026-12-03T09:00:00Z",
    "completionTime": "2026-12-03T09:10:00Z",
    "conditions": [{"type": "Succeeded", "status": "True", "reason": "Succeeded"}],
    "results": []
  }
}
EOF

cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {
        "name": "hco-bundle-registry-v4-21-xyz-parse-core-params",
        "labels": {"tekton.dev/pipelineTask": "parse-core-params"}
      },
      "status": {
        "conditions": [{"type": "Succeeded", "status": "True"}],
        "results": [{"name": "SCRIPT_OUTPUT", "value": "v4.21.0.rhel9-2572"}]
      }
    }
  ]
}
EOF

run_notification_task "hco-bundle-registry" "Succeeded" "hco-bundle-registry-v4-21-xyz" "v4-21-openshift-virtualization-tenant"
assert_eq "T-1b exits 0" "0" "${LAST_RUN_EXIT}"
assert_meta_jq '.bundleId == "v4.21.0.rhel9-2572"' "T-1b .bundleId == v4.21.0.rhel9-2572"
assert_has_tag "bundle_id:4.21.0-2572" "T-1b emits normalized tag bundle_id:4.21.0-2572"

# ----------------------------------------------------------------------------
# T-2: 8 failed TaskRuns + inner ``` + UTF-8 box-drawing + <3900B guard
# ----------------------------------------------------------------------------
echo "# T-2: 8 failed TaskRuns, initContainers quote-capture, matrix platform, fence & UTF-8 cap"
setup_case_env "t2_eight_failures"

cat > "${CASE_TMP}/fixture-pipelinerun.json" <<EOF
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "virt-operator-v4-21-fail8",
    "namespace": "v4-21-openshift-virtualization-tenant",
    "labels": {
      "appstudio.openshift.io/application": "virt-operator-v4-21",
      "appstudio.openshift.io/component": "virt-operator-v4-21",
      "pipelinesascode.tekton.dev/event-type": "push"
    },
    "annotations": {"build.appstudio.redhat.com/commit_sha": "${COMMIT_40}"}
  },
  "spec": {"params": [{"name": "git-url", "value": "https://github.com/openshift-cnv/kubevirt"}]},
  "status": {
    "startTime": "2026-12-03T09:00:00Z",
    "completionTime": "2026-12-03T09:12:00Z",
    "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "Tasks Completed: 2 (Failed: 8, Cancelled 0), Skipped: 0"}]
  }
}
EOF

python3 - "${CASE_TMP}" <<'PYEOF'
import json, os, sys

case_tmp = sys.argv[1]
logs_dir = os.path.join(case_tmp, "fixture-logs")
box_line = "─" * 40
multi_kb_log = "\n".join(
    [f"line-{idx:03d} {box_line} compile error trace payload" for idx in range(1, 75)]
    + [
        f"INFO finishing build {box_line}",
        "```bash",
        "echo 'inner fence should be sanitized'",
        "```",
        "ERROR build failed with exit code 1",
    ]
)

tasks = [
    ("build-images", "linux/arm64", "PLATFORM", "pod-1", "step-build",
     '\\"step-build\\" exited with code 1', [{"name": "build", "terminated": {"exitCode": 1, "reason": "Error"}}], []),
    ("clair-scan", "s390x", "image-arch", "pod-2", "step-scan",
     "clair scan failed", [{"name": "scan", "terminated": {"exitCode": 1, "reason": "Error"}}], []),
    ("init-prep", "s390x", "image-arch", "pod-3", "prepare",
     'init container failed: "prepare" exited with code 2', [], []),
    ("prefetch-deps", "", "", "pod-4", "step-prefetch",
     "cachi2 prefetch failed", [{"name": "prefetch", "terminated": {"exitCode": 1, "reason": "Error"}}], []),
    ("sast-check", "", "", "pod-5", "step-sast",
     "sast check failed", [{"name": "sast", "terminated": {"exitCode": 1, "reason": "Error"}}], []),
    ("source-build", "", "", "pod-6", "step-source",
     "source image build failed", [{"name": "source", "terminated": {"exitCode": 1, "reason": "Error"}}], []),
    ("verify-conforma", "", "", "pod-7", "step-verify",
     "policy check failed", [{"name": "verify", "terminated": {"exitCode": 1, "reason": "Error"}}], []),
    ("zbump-tags", "", "", "pod-8", "step-bump",
     "tag bump failed", [{"name": "bump", "terminated": {"exitCode": 1, "reason": "Error"}}], []),
]

items = []
for name, plat, pkey, pod, cname, msg, steps, init_c in tasks:
    pod_dir = os.path.join(logs_dir, pod)
    os.makedirs(pod_dir, exist_ok=True)
    with open(os.path.join(pod_dir, f"{cname}.log"), "w", encoding="utf-8") as lf:
        lf.write(multi_kb_log)
    params = [{"name": pkey, "value": plat}] if plat else []
    items.append({
        "metadata": {"name": f"pr-{name}", "labels": {"tekton.dev/pipelineTask": name}},
        "spec": {"params": params},
        "status": {
            "podName": pod,
            "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": msg}],
            "steps": steps,
            "initContainers": init_c,
        },
    })

with open(os.path.join(case_tmp, "fixture-taskruns.json"), "w", encoding="utf-8") as f:
    json.dump({"apiVersion": "tekton.dev/v1", "kind": "TaskRunList", "items": items}, f)
PYEOF

run_notification_task "build-container" "Failed" "virt-operator-v4-21-fail8" "v4-21-openshift-virtualization-tenant"
assert_eq "T-2 exits 0" "0" "${LAST_RUN_EXIT}"
assert_text_envelope_and_size 3900 "T-2 text envelope + valid UTF-8 + 0 U+FFFD + <=3900B"
assert_meta_above_sections "T-2 json:build-status-meta appears above Run/Failure/Logs sections"
assert_meta_jq '(.failureReason | type == "string") and (.failureReason | length > 0) and (.failureReason | length <= 300) and ((.failureReason | startswith("Tasks Completed:")) | not) and ((.failureReason | contains("step-build")) or (.failureReason | contains("exited with code 1")))' \
  "T-2 .failureReason surfaces TaskRun cause (not 'Tasks Completed:') and <= 300 chars"

# Verify Failure Details table <= 5 rows, *+3 more*, quote-captured prepare, matrix linux/arm64, inner ``` -> ''', strict balanced fences, failed_task <= 120
if res=$(python3 - "${CASE_TMP}/captured-dd-payload.json" <<'PYEOF'
import json, re, sys

payload = json.load(open(sys.argv[1], encoding="utf-8"))
text = payload.get("text", "")
tags = payload.get("tags", [])
errs = []

# Check Failure Details table rows
m = re.search(r'### Failure Details\n(.*?)(?:\n### |\n---|\n%%%)', text, flags=re.DOTALL)
if not m:
    errs.append("missing ### Failure Details section")
else:
    fd = m.group(1)
    lines = [l for l in fd.splitlines() if l.strip()]
    sep_idx = next((i for i, l in enumerate(lines) if re.match(r'^\|[-\s|]+\|$', l)), -1)
    if sep_idx == -1:
        errs.append("missing Failure Details markdown table separator")
    else:
        data_rows = [l for l in lines[sep_idx + 1:] if l.startswith("|")]
        if len(data_rows) > 5:
            errs.append(f"Failure Details has {len(data_rows)} data rows (expected <= 5)")
        init_row = next((r for r in data_rows if "init-prep" in r), "")
        if not init_row or "prepare" not in init_row:
            errs.append(f"init-prep row missing quote-captured 'prepare': {init_row!r}")
    if "*+3 more*" not in fd:
        errs.append("missing '*+3 more*' overflow indicator in Failure Details")
    if "linux/arm64" not in text:
        errs.append("matrix platform 'linux/arm64' not surfaced in message")

# Strict fence validation: every line starting with ``` must be strictly ``` or ```json:build-status-meta, alternating open/close
in_fence = False
for lineno, line in enumerate(text.splitlines(), 1):
    if line.startswith("```"):
        if line not in ("```", "```json:build-status-meta"):
            errs.append(f"line {lineno} invalid/fused fence: {line!r}")
        if line == "```json:build-status-meta":
            if in_fence:
                errs.append(f"line {lineno} nested ```json:build-status-meta inside open fence")
            in_fence = True
        else:
            in_fence = not in_fence
if in_fence:
    errs.append("unclosed ``` fence at end of text")
if "### Logs" in text and "'''" not in text:
    errs.append("expected sanitized ''' inside ### Logs")

# failed_task tag <= 120 chars
ft_tags = [t for t in tags if t.startswith("failed_task:")]
if not ft_tags:
    errs.append("missing failed_task: tag")
else:
    val = ft_tags[0].split(":", 1)[1]
    if len(val) > 120:
        errs.append(f"failed_task tag value length {len(val)} > 120")

if errs:
    print("; ".join(errs))
    sys.exit(1)
PYEOF
); then
  pass "T-2 Failure Details <=5 rows + *+3 more*, quote-captured prepare + linux/arm64, strict balanced fences, failed_task <=120"
else
  fail "T-2 ${res}"
fi

# T-2b: Extreme tight-budget sub-case confirming ### Logs is omitted cleanly if >3900B while keeping %%% and json:build-status-meta intact
echo "# T-2b: tight-budget log omission preserves %%% and json:build-status-meta"
setup_case_env "t2b_tight_budget"

LONG_PR_NAME="virt-operator-very-long-pipelinerun-name-exceeding-normal-budget-0123456789abcdef0123456789abcdef"
LONG_UI="https://konflux-ui.apps.very-long-cluster-domain-example.stone-prod-p02.hjvn.p1.openshiftapps.com/custom-prefix"
LONG_MSG=$(python3 -c 'print("Detailed failure reason " + "x" * 280)')

cat > "${CASE_TMP}/fixture-pipelinerun.json" <<EOF
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "${LONG_PR_NAME}",
    "namespace": "v4-21-openshift-virtualization-tenant",
    "labels": {
      "appstudio.openshift.io/application": "virt-operator-very-long-application-name-v4-21",
      "appstudio.openshift.io/component": "virt-operator-very-long-component-name-v4-21",
      "pipelinesascode.tekton.dev/event-type": "push"
    },
    "annotations": {"build.appstudio.redhat.com/commit_sha": "${COMMIT_40}"}
  },
  "spec": {"params": [{"name": "git-url", "value": "https://github.com/openshift-cnv/kubevirt-enterprise-monorepo-extended"}]},
  "status": {
    "startTime": "2026-12-03T09:00:00Z",
    "completionTime": "2026-12-03T09:12:00Z",
    "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "${LONG_MSG}"}],
    "results": [
      {"name": "IMAGE_URL", "value": "${IMAGE_132}$(python3 -c 'print("a"*120)')"},
      {"name": "IMAGE_DIGEST", "value": "${IMAGE_DIGEST}"}
    ]
  }
}
EOF

python3 - "${CASE_TMP}" <<'PYEOF'
import json, os, sys

case_tmp = sys.argv[1]
items = []
for idx in range(1, 7):
    tname = f"extremely-verbose-konflux-task-name-{idx}-" + ("z" * 60)
    pod = f"pod-tight-{idx}"
    os.makedirs(os.path.join(case_tmp, "fixture-logs", pod), exist_ok=True)
    with open(os.path.join(case_tmp, "fixture-logs", pod, "step-run.log"), "w", encoding="utf-8") as lf:
        lf.write(("A" * 200 + "\n") * 30)
    items.append({
        "metadata": {"name": f"tr-{idx}", "labels": {"tekton.dev/pipelineTask": tname}},
        "spec": {"params": [{"name": "PLATFORM", "value": "linux/amd64-very-long-platform-qualifier"}]},
        "status": {
            "podName": pod,
            "conditions": [{"type": "Succeeded", "status": "False", "reason": "ImageBuildFailedWithLongReason", "message": "Step failed: " + ("E" * 180)}],
            "steps": [{"name": "run", "terminated": {"exitCode": 1, "reason": "LongStepTerminationReason"}}],
        },
    })
with open(os.path.join(case_tmp, "fixture-taskruns.json"), "w", encoding="utf-8") as f:
    json.dump({"apiVersion": "tekton.dev/v1", "kind": "TaskRunList", "items": items}, f)
PYEOF

run_notification_task "build-container" "Failed" "${LONG_PR_NAME}" "v4-21-openshift-virtualization-tenant" "" "${LONG_UI}"
assert_eq "T-2b exits 0" "0" "${LAST_RUN_EXIT}"
assert_text_envelope_and_size 3900 "T-2b tight-budget payload stays <= 3900B with intact %%% envelope"
assert_meta_jq '.schemaVersion == 1' "T-2b json:build-status-meta intact under tight budget"
if [[ -s "${CASE_TMP}/captured-dd-payload.json" ]] && python3 -c '
import json, sys
t = json.load(open(sys.argv[1])).get("text", "")
sys.exit(0 if "### Logs" not in t else 1)
' "${CASE_TMP}/captured-dd-payload.json"; then
  pass "T-2b omits ### Logs cleanly when budget is tight"
else
  fail "T-2b failed to omit ### Logs under tight budget"
fi

# T-2c: True BASE_MESSAGE > 3900B progressive trim & Tier 4/5 hard cap <= 3900B without empty Failure Details header
echo "# T-2c: BASE_MESSAGE > 3900B progressive trim, Tier 4/5 hard cap <= 3900B, clean Failure Details omission"
setup_case_env "t2c_base_message_over_3900"

LONG_SKIP_2K=$(python3 -c 'print("skip-" + "s" * 2000)')
LONG_IMAGE_750="${IMAGE_132}$(python3 -c 'print("x" * 620)')"
MULTI_BYTE_LOG=$(python3 -c 'print("Log trace " + "─" * 120)')

cat > "${CASE_TMP}/fixture-pipelinerun.json" <<EOF
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "${LONG_PR_NAME}",
    "namespace": "v4-21-openshift-virtualization-tenant",
    "labels": {
      "appstudio.openshift.io/application": "virt-operator-very-long-application-name-v4-21",
      "appstudio.openshift.io/component": "virt-operator-very-long-component-name-v4-21",
      "pipelinesascode.tekton.dev/event-type": "push"
    },
    "annotations": {
      "build.appstudio.redhat.com/commit_sha": "${COMMIT_40}",
      "build.appstudio.redhat.com/pull_request_number": "98765"
    }
  },
  "spec": {"params": [{"name": "git-url", "value": "https://github.com/openshift-cnv/kubevirt-enterprise-monorepo-extended-very-long-repository-path"}]},
  "status": {
    "startTime": "2026-12-03T09:00:00Z",
    "completionTime": "2026-12-03T09:12:00Z",
    "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "${LONG_MSG}"}],
    "results": [
      {"name": "IMAGE_URL", "value": "${LONG_IMAGE_750}"},
      {"name": "IMAGE_DIGEST", "value": "${IMAGE_DIGEST}"}
    ]
  }
}
EOF

python3 - "${CASE_TMP}" "${LONG_SKIP_2K}" "${MULTI_BYTE_LOG}" <<'PYEOF'
import json, os, sys

case_tmp, long_skip, mb_log = sys.argv[1:4]
items = [
    {
        "metadata": {"name": "tr-collect-status", "labels": {"tekton.dev/pipelineTask": "collect-status"}},
        "status": {
            "conditions": [{"type": "Succeeded", "status": "True"}],
            "results": [
                {"name": "released", "value": "false"},
                {"name": "skip-reason", "value": long_skip},
            ],
        },
    }
]
for idx in range(1, 6):
    tname = f"extremely-verbose-konflux-task-name-{idx}-" + ("z" * 60)
    pod = f"pod-t2c-{idx}"
    os.makedirs(os.path.join(case_tmp, "fixture-logs", pod), exist_ok=True)
    with open(os.path.join(case_tmp, "fixture-logs", pod, "step-run.log"), "w", encoding="utf-8") as lf:
        lf.write((mb_log + "\n") * 10)
    items.append({
        "metadata": {"name": f"tr-{idx}", "labels": {"tekton.dev/pipelineTask": tname}},
        "spec": {"params": [{"name": "PLATFORM", "value": "linux/amd64-very-long-platform-qualifier"}]},
        "status": {
            "podName": pod,
            "conditions": [{"type": "Succeeded", "status": "False", "reason": "ImageBuildFailedWithLongReason", "message": mb_log}],
            "steps": [{"name": "run", "terminated": {"exitCode": 1, "reason": "ImageBuildFailedWithVeryLongReason_" + ("R" * 260)}}],
        },
    })
with open(os.path.join(case_tmp, "fixture-taskruns.json"), "w", encoding="utf-8") as f:
    json.dump({"apiVersion": "tekton.dev/v1", "kind": "TaskRunList", "items": items}, f)
PYEOF

run_notification_task "build-container" "Failed" "${LONG_PR_NAME}" "v4-21-openshift-virtualization-tenant" "" "${LONG_UI}"
assert_eq "T-2c exits 0" "0" "${LAST_RUN_EXIT}"
assert_text_envelope_and_size 3900 "T-2c progressive trim + hard cap <= 3900B with intact %%% envelope"
assert_meta_jq '.schemaVersion == 1' "T-2c json:build-status-meta intact after Tier 4/5 trim"
if grep -q 'WARN: Trimmed oversized message' "${CASE_TMP}/run-output.log"; then
  pass "T-2c logs WARN: Trimmed oversized message"
else
  fail "T-2c missing WARN: Trimmed oversized message in run-output.log"
fi
if [[ -s "${CASE_TMP}/captured-dd-payload.json" ]] && python3 -c '
import json, sys
t = json.load(open(sys.argv[1], encoding="utf-8")).get("text", "")
sys.exit(0 if "### Failure Details" not in t else 1)
' "${CASE_TMP}/captured-dd-payload.json"; then
  pass "T-2c omits ### Failure Details cleanly at Tier 4/5 without empty header"
else
  fail "T-2c left empty ### Failure Details header or failed to omit at Tier 4/5"
fi

# ----------------------------------------------------------------------------
# T-3: Early failure without parse-core-params, missing key, RBAC fallback, debug=true zero secret leak, injection safety
# ----------------------------------------------------------------------------
echo "# T-3a: early failure + debug=true zero secret leaks + tag injection safety"
setup_case_env "t3a_early_fail_debug"

cat > "${CASE_TMP}/fixture-pipelinerun.json" <<EOF
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "hco-bundle-registry-v4-21-earlyfail",
    "namespace": "v4-21-openshift-virtualization-tenant",
    "labels": {
      "appstudio.openshift.io/application": "hco-bundle-registry-v4-21",
      "appstudio.openshift.io/component": "hco-bundle-registry-v4-21",
      "pipelinesascode.tekton.dev/event-type": "push"
    }
  },
  "spec": {"params": []},
  "status": {
    "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "clone failed"}],
    "results": [
      {"name": "IMAGE_URL", "value": "MissingResult(tasks.build-image-index.results.IMAGE_URL)"}
    ]
  }
}
EOF

cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {
        "name": "hco-bundle-registry-v4-21-earlyfail-clone",
        "labels": {"tekton.dev/pipelineTask": "clone-repository"}
      },
      "status": {
        "podName": "pod-clone",
        "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "git clone exit 128"}],
        "steps": [{"name": "clone", "terminated": {"exitCode": 128, "reason": "Error"}}]
      }
    }
  ]
}
EOF
mkdir -p "${CASE_TMP}/fixture-logs/pod-clone"
echo "fatal: repository not found" > "${CASE_TMP}/fixture-logs/pod-clone/step-clone.log"

INJECTED_TAGS="epic:VMER-2649,injected:\$(touch ${CASE_TMP}/pwned)"
run_notification_task "hco-bundle-registry" "Failed" "hco-bundle-registry-v4-21-earlyfail" \
  "v4-21-openshift-virtualization-tenant" "${INJECTED_TAGS}" "" "" "true" "SUPER_SECRET_DD_KEY_12345"

assert_eq "T-3a exits 0" "0" "${LAST_RUN_EXIT}"
if grep -q '^+ ' "${CASE_TMP}/run-output.log"; then
  pass "T-3a set -x trace ran under debug=true"
else
  fail "T-3a expected set -x trace lines ('+ ') in run-output.log"
fi
assert_has_tag "pipeline_status:Failed" "T-3a emits pipeline_status:Failed"
assert_has_tag "failed_task:clone-repository" "T-3a emits failed_task:clone-repository"
assert_has_tag "failed_step:clone" "T-3a emits failed_step:clone"
assert_meta_jq 'has("image") | not' "T-3a ignores MissingResult(...) for .image"
assert_meta_jq 'has("bundleId") | not' "T-3a has no .bundleId on early failure"
if [[ -s "${CASE_TMP}/captured-dd-payload.json" ]] && python3 -c '
import json, sys
t = json.load(open(sys.argv[1], encoding="utf-8")).get("text", "")
ok = ("### Failure Details" in t and "| **Task** | clone-repository |" in t
      and "| **Step** | clone (exit 128, Error) |" in t
      and "### Logs" in t and "fatal: repository not found" in t)
sys.exit(0 if ok else 1)
' "${CASE_TMP}/captured-dd-payload.json"; then
  pass "T-3a single-task Failure Details and ### Logs rendered"
else
  fail "T-3a missing expected single-task Failure Details or ### Logs"
fi
if [[ ! -e "${CASE_TMP}/pwned" ]]; then
  pass "T-3a command injection in params.tags did not execute"
else
  fail "T-3a command injection executed (${CASE_TMP}/pwned exists)"
fi
assert_kctl_hygiene "T-3a zero bare kubectl calls, --certificate-authority, token matched, get taskrun <= 1"
assert_zero_secret_leaks "T-3a zero DD_API_KEY or SA token leaks under debug=true" \
  "SUPER_SECRET_DD_KEY_12345" "SUPER_SECRET_SA_BEARER_TOKEN_67890"

echo "# T-3b: missing DD_API_KEY + debug=true skips curl cleanly with 0 leaks"
setup_case_env "t3b_missing_dd_key"
run_notification_task "hco-bundle-registry" "Failed" "hco-bundle-registry-v4-21-nokey" \
  "v4-21-openshift-virtualization-tenant" "epic:VMER-2649" "" "" "true" "__UNSET__"
assert_eq "T-3b exits 0 without DD_API_KEY" "0" "${LAST_RUN_EXIT}"
assert_eq "T-3b skips curl POST when DD_API_KEY unset" "0" "$(cat "${CASE_TMP}/curl-count")"
assert_zero_secret_leaks "T-3b zero SA token leaks under debug=true" "SUPER_SECRET_SA_BEARER_TOKEN_67890"

echo "# T-3c: kubectl RBAC Forbidden falls back to params.tags and emits valid metadata"
setup_case_env "t3c_rbac_fallback"
run_notification_task "hco-bundle-registry" "Failed" "hco-bundle-registry-v4-21-rbac" \
  "v4-21-openshift-virtualization-tenant" \
  "application:hco-bundle-registry-v4-21,component:hco-bundle-registry-v4-21,cnv_version:v4.21" \
  "" "" "false" "SUPER_SECRET_DD_KEY_12345" "datadoghq.eu" "1"
assert_eq "T-3c exits 0 on kubectl Forbidden" "0" "${LAST_RUN_EXIT}"
assert_has_tag "application:hco-bundle-registry-v4-21" "T-3c falls back to params.tags application"
assert_meta_jq '.schemaVersion == 1' "T-3c emits valid json:build-status-meta on RBAC fallback"
assert_meta_jq '.component == "hco-bundle-registry-v4-21"' "T-3c .component populated on RBAC fallback"
assert_meta_jq '.version == "v4.21"' "T-3c .version populated on RBAC fallback"
assert_meta_jq '(.failureReason | type == "string") and (.failureReason | length > 0)' \
  "T-3c .failureReason non-empty on RBAC fallback"

echo "# T-3d: HTTP 500 handling, DD_SITE trim/fallback, param/log secret redaction & %%% sanitization, empty PR/missing SA token"
# T-3d (1): MOCK_CURL_HTTP_CODE=500
setup_case_env "t3d_http_500"
MOCK_CURL_HTTP_CODE=500 run_notification_task "build-container" "Succeeded" "pr-http-500" "v4-21-openshift-virtualization-tenant"
assert_eq "T-3d-1 exits 0 on HTTP 500" "0" "${LAST_RUN_EXIT}"
if grep -qE '(FAILED\|POST to Datadog|✗ POST to Datadog \(HTTP 500\))' "${CASE_TMP}/run-output.log"; then
  pass "T-3d-1 records FAILED|POST to Datadog on HTTP 500"
else
  fail "T-3d-1 missing FAILED|POST to Datadog summary on HTTP 500"
fi

# T-3d (2a): DD_SITE whitespace/newline trim
setup_case_env "t3d_dd_site_trim"
run_notification_task "build-container" "Succeeded" "pr-site-trim" "v4-21-openshift-virtualization-tenant" \
  "" "" "" "false" "SUPER_SECRET_DD_KEY_12345" $' us5.datadoghq.com\n'
assert_eq "T-3d-2a exits 0" "0" "${LAST_RUN_EXIT}"
assert_curl_meta "T-3d-2a trims DD_SITE to https://api.us5.datadoghq.com/api/v1/events" \
  "https://api.us5.datadoghq.com/api/v1/events"

# T-3d (2b): DD_SITE invalid host falls back with WARN
setup_case_env "t3d_dd_site_invalid"
run_notification_task "build-container" "Succeeded" "pr-site-bad" "v4-21-openshift-virtualization-tenant" \
  "" "" "" "false" "SUPER_SECRET_DD_KEY_12345" "evil..host/path"
assert_eq "T-3d-2b exits 0" "0" "${LAST_RUN_EXIT}"
assert_curl_meta "T-3d-2b invalid DD_SITE falls back to https://api.datadoghq.eu/api/v1/events" \
  "https://api.datadoghq.eu/api/v1/events"
if grep -q 'WARN' "${CASE_TMP}/run-output.log"; then
  pass "T-3d-2b logs WARN on invalid DD_SITE"
else
  fail "T-3d-2b missing WARN on invalid DD_SITE"
fi

# T-3d (3): spec.params secret filtering + empty param + log Bearer & %%% sanitization
setup_case_env "t3d_secret_and_envelope_sanitization"
cat > "${CASE_TMP}/fixture-pipelinerun.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "pr-secret-filter",
    "namespace": "v4-21-openshift-virtualization-tenant",
    "labels": {
      "appstudio.openshift.io/application": "virt-operator-v4-21",
      "appstudio.openshift.io/component": "virt-operator-v4-21"
    }
  },
  "spec": {
    "params": [
      {"name": "git-credential", "value": "CRED_SECRET_VALUE_999"},
      {"name": "gpg-passphrase", "value": "GPG_SECRET_VALUE_888"},
      {"name": "git-url", "value": "https://user:ghp_SECRET123456@github.com/org/repo"},
      {"name": "empty-p", "value": ""}
    ]
  },
  "status": {"conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "step failed"}]}
}
EOF
cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {"name": "tr-sec", "labels": {"tekton.dev/pipelineTask": "build-images"}},
      "status": {
        "podName": "pod-sec",
        "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "failed"}],
        "steps": [{"name": "build", "terminated": {"exitCode": 1, "reason": "Error"}}]
      }
    }
  ]
}
EOF
mkdir -p "${CASE_TMP}/fixture-logs/pod-sec"
cat > "${CASE_TMP}/fixture-logs/pod-sec/step-build.log" <<'EOF'
Authorization: Bearer SECRET_BEARER_TOK
%%%
ERROR: build failed after token line
EOF
run_notification_task "build-container" "Failed" "pr-secret-filter" "v4-21-openshift-virtualization-tenant"
assert_eq "T-3d-3 exits 0" "0" "${LAST_RUN_EXIT}"
assert_zero_secret_leaks "T-3d-3 zero leaks for git-credential, gpg-passphrase, URL token, and Bearer token" \
  "CRED_SECRET_VALUE_999" "GPG_SECRET_VALUE_888" "ghp_SECRET123456" "SECRET_BEARER_TOK"
assert_no_tag_prefix "param_empty-p:" "T-3d-3 omits trailing-colon param_empty-p: tag"
assert_no_tag_prefix "param_git-credential:" "T-3d-3 filters param_git-credential:"
assert_no_tag_prefix "param_gpg-passphrase:" "T-3d-3 filters param_gpg-passphrase:"
assert_text_envelope_and_size 3900 "T-3d-3 text envelope intact"
if [[ -s "${CASE_TMP}/captured-dd-payload.json" ]] && python3 -c '
import json, sys
t = json.load(open(sys.argv[1], encoding="utf-8")).get("text", "")
lines = t.splitlines()
sys.exit(0 if lines.count("%%%") == 2 and lines[0] == "%%%" and lines[-1] == "%%%" else 1)
' "${CASE_TMP}/captured-dd-payload.json"; then
  pass "T-3d-3 %%% inside log sanitized (only outer envelope delimiters remain)"
else
  fail "T-3d-3 inner %%% not sanitized in payload text"
fi

# T-3d (4a): Empty PIPELINERUN_NAME="" skips kubectl cleanly (0 calls)
setup_case_env "t3d_empty_pipelinerun"
run_notification_task "build-container" "Succeeded" "" "v4-21-openshift-virtualization-tenant"
assert_eq "T-3d-4a exits 0 with empty PIPELINERUN_NAME" "0" "${LAST_RUN_EXIT}"
if [[ ! -s "${CASE_TMP}/kubectl-calls.jsonl" ]]; then
  pass "T-3d-4a skips kubectl cleanly (0 calls) when PIPELINERUN_NAME is empty"
else
  fail "T-3d-4a unexpectedly called kubectl ($(wc -l < "${CASE_TMP}/kubectl-calls.jsonl") calls)"
fi

# T-3d (4b): Missing SA token file warns cleanly and exits 0
setup_case_env "t3d_missing_sa_token"
rm -f "${CASE_TMP}/sa/token"
run_notification_task "build-container" "Succeeded" "pr-no-sa-token" "v4-21-openshift-virtualization-tenant"
assert_eq "T-3d-4b exits 0 when SA token missing" "0" "${LAST_RUN_EXIT}"
if grep -qi 'WARN' "${CASE_TMP}/run-output.log"; then
  pass "T-3d-4b emits WARN when SA token file missing"
else
  fail "T-3d-4b missing WARN when SA token file missing"
fi

# ----------------------------------------------------------------------------
# T-4-extra: release-status collect-status enrichment + fallbacks
# ----------------------------------------------------------------------------
echo "# T-4a: release-status collect-status enrichment"
setup_case_env "t4a_release_status"

cat > "${CASE_TMP}/fixture-pipelinerun.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "release-status-xyz",
    "namespace": "v4-21-openshift-virtualization-tenant",
    "labels": {
      "appstudio.openshift.io/application": "hco-bundle-registry-v4-21",
      "appstudio.openshift.io/component": "hco-bundle-registry-v4-21",
      "pipelinesascode.tekton.dev/event-type": "push"
    }
  },
  "spec": {"params": []},
  "status": {"conditions": [{"type": "Succeeded", "status": "True", "reason": "Succeeded"}]}
}
EOF

cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {
        "name": "release-status-xyz-collect-status",
        "labels": {"tekton.dev/pipelineTask": "collect-status"}
      },
      "status": {
        "conditions": [{"type": "Succeeded", "status": "True"}],
        "results": [
          {"name": "bundle-version", "value": "v4.21.0-rhel9.2572"},
          {"name": "released", "value": "true"},
          {"name": "release-date", "value": "2026-12-03T10:00:00Z"},
          {"name": "retries-used", "value": "1"},
          {"name": "skip-reason", "value": "none"}
        ]
      }
    }
  ]
}
EOF

run_notification_task "release-status" "Succeeded" "release-status-xyz" "v4-21-openshift-virtualization-tenant"
assert_eq "T-4a exits 0" "0" "${LAST_RUN_EXIT}"
assert_meta_jq '.bundleId == "v4.21.0-rhel9.2572"' "T-4a .bundleId == v4.21.0-rhel9.2572"
assert_meta_jq '.released == true' "T-4a .released == true"
assert_meta_jq '.releaseDate == "2026-12-03T10:00:00Z"' "T-4a .releaseDate preserved"
assert_meta_jq '.retriesUsed == 1' "T-4a .retriesUsed == 1"
assert_meta_jq 'has("skipReason") | not' "T-4a .skipReason omitted when 'none'"
assert_has_tag "bundle_id:4.21.0-2572" "T-4a normalized bundle_id:4.21.0-2572"
assert_has_tag "released:true" "T-4a tag released:true"

echo "# T-4b: release-status fallback succeeded=1 (released absent) + skip-reason=not-release-commit"
setup_case_env "t4b_release_fallback_succeeded"
cp "${WORK_ROOT}/t4a_release_status/fixture-pipelinerun.json" "${CASE_TMP}/fixture-pipelinerun.json"
cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {
        "name": "release-status-xyz-collect-status",
        "labels": {"tekton.dev/pipelineTask": "collect-status"}
      },
      "status": {
        "conditions": [{"type": "Succeeded", "status": "True"}],
        "results": [
          {"name": "bundle-version", "value": "v4.21.0-rhel9.2572"},
          {"name": "succeeded", "value": "1"}
        ]
      }
    }
  ]
}
EOF
run_notification_task "release-status" "Succeeded" "release-status-xyz" "v4-21-openshift-virtualization-tenant"
assert_eq "T-4b exits 0" "0" "${LAST_RUN_EXIT}"
assert_meta_jq '.released == true' "T-4b fallback released == true when succeeded=='1'"
assert_has_tag "released:true" "T-4b fallback tag released:true"

setup_case_env "t4c_release_skip_reason"
cp "${WORK_ROOT}/t4a_release_status/fixture-pipelinerun.json" "${CASE_TMP}/fixture-pipelinerun.json"
cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {
        "name": "release-status-xyz-collect-status",
        "labels": {"tekton.dev/pipelineTask": "collect-status"}
      },
      "status": {
        "conditions": [{"type": "Succeeded", "status": "True"}],
        "results": [
          {"name": "released", "value": "false"},
          {"name": "skip-reason", "value": "not-release-commit"}
        ]
      }
    }
  ]
}
EOF
run_notification_task "release-status" "Succeeded" "release-status-xyz" "v4-21-openshift-virtualization-tenant"
assert_eq "T-4c exits 0" "0" "${LAST_RUN_EXIT}"
assert_meta_jq '.released == false' "T-4c .released == false"
assert_has_tag "released:false" "T-4c tag released:false"
assert_meta_jq '.skipReason == "not-release-commit"' "T-4c .skipReason == not-release-commit"
assert_has_tag "skip_reason:not-release-commit" "T-4c tag skip_reason:not-release-commit"

echo "# T-4d: collect-status failed early with empty results omits .released and released: tag"
setup_case_env "t4d_collect_status_failed_early"
cat > "${CASE_TMP}/fixture-pipelinerun.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "release-status-early-fail",
    "namespace": "v4-21-openshift-virtualization-tenant",
    "labels": {
      "appstudio.openshift.io/application": "hco-bundle-registry-v4-21",
      "appstudio.openshift.io/component": "hco-bundle-registry-v4-21"
    }
  },
  "spec": {"params": []},
  "status": {"conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "collect-status failed"}]}
}
EOF
cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {
        "name": "release-status-early-fail-collect-status",
        "labels": {"tekton.dev/pipelineTask": "collect-status"}
      },
      "status": {
        "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "early exit"}],
        "results": []
      }
    }
  ]
}
EOF
run_notification_task "release-status" "Failed" "release-status-early-fail" "v4-21-openshift-virtualization-tenant"
assert_eq "T-4d exits 0" "0" "${LAST_RUN_EXIT}"
assert_meta_jq 'has("released") | not' "T-4d omits .released when collect-status failed with empty results"
assert_no_tag_prefix "released:" "T-4d omits released: tag when collect-status failed with empty results"

# ----------------------------------------------------------------------------
# T-5-extra: cnv-fbc fbc-pipeline stage/prod, dummy bundle, normalization & tag dedup
# ----------------------------------------------------------------------------
echo "# T-5a: cnv-fbc fbc-pipeline prod metadata extraction"
setup_case_env "t5a_fbc_prod"

cat > "${CASE_TMP}/fixture-pipelinerun.json" <<EOF
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "fbc-pipeline-v4-21-prod-123",
    "namespace": "cnv-fbc-tenant",
    "labels": {
      "appstudio.openshift.io/application": "cnv-fbc-v4-21-prod",
      "appstudio.openshift.io/component": "cnv-fbc-v4-21-prod",
      "pipelinesascode.tekton.dev/event-type": "push"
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

run_notification_task "fbc-pipeline" "Succeeded" "fbc-pipeline-v4-21-prod-123" "cnv-fbc-tenant"
assert_eq "T-5a exits 0" "0" "${LAST_RUN_EXIT}"
assert_meta_jq '.version == "v4.21"' "T-5a .version == v4.21"
assert_meta_jq '.fbcEnv == "prod"' "T-5a .fbcEnv == prod"
assert_meta_jq '.bundleId == "v4.21.0.rhel9-2572"' "T-5a .bundleId == v4.21.0.rhel9-2572"
assert_meta_jq '.channel == "candidate"' "T-5a .channel == candidate"
assert_has_tag "version:v4.21" "T-5a tag version:v4.21"
assert_has_tag "fbc_env:prod" "T-5a tag fbc_env:prod"
assert_has_tag "bundle_id:4.21.0-2572" "T-5a tag bundle_id:4.21.0-2572"
assert_has_tag "channel:candidate" "T-5a tag channel:candidate"

echo "# T-5b: cnv-fbc fbc-pipeline stage + dummy bundle"
setup_case_env "t5b_fbc_dummy"

cat > "${CASE_TMP}/fixture-pipelinerun.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "fbc-pipeline-v4-21-stage-dummy",
    "namespace": "cnv-fbc-tenant",
    "labels": {
      "appstudio.openshift.io/application": "cnv-fbc-v4-21",
      "appstudio.openshift.io/component": "cnv-fbc-v4-21",
      "pipelinesascode.tekton.dev/event-type": "push"
    },
    "annotations": {
      "pipelinesascode.tekton.dev/sha-title": "Update hco-bundle-registry:dummy on dummy channel"
    }
  },
  "spec": {"params": []},
  "status": {"conditions": [{"type": "Succeeded", "status": "True", "reason": "Succeeded"}]}
}
EOF

run_notification_task "fbc-pipeline" "Succeeded" "fbc-pipeline-v4-21-stage-dummy" "cnv-fbc-tenant"
assert_eq "T-5b exits 0" "0" "${LAST_RUN_EXIT}"
assert_meta_jq '.fbcEnv == "stage"' "T-5b .fbcEnv == stage"
assert_meta_jq '.skipReason == "dummy-bundle"' "T-5b .skipReason == dummy-bundle"
assert_has_tag "skip_reason:dummy-bundle" "T-5b tag skip_reason:dummy-bundle"
assert_no_tag_prefix "bundle_id:" "T-5b does not emit bundle_id:dummy tag"

echo "# T-5c: bundle normalization variants + caller tag deduplication"
setup_case_env "t5c_norm1"
cat > "${CASE_TMP}/fixture-pipelinerun.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "hco-bundle-registry-v4-12-norm1",
    "namespace": "v4-12-openshift-virtualization-tenant",
    "labels": {
      "appstudio.openshift.io/application": "hco-bundle-registry-v4-12",
      "appstudio.openshift.io/component": "hco-bundle-registry-v4-12",
      "pipelinesascode.tekton.dev/event-type": "push"
    }
  },
  "spec": {"params": []},
  "status": {"conditions": [{"type": "Succeeded", "status": "True", "reason": "Succeeded"}]}
}
EOF
cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {"name": "tr-pcp", "labels": {"tekton.dev/pipelineTask": "parse-core-params"}},
      "status": {"conditions": [{"type": "Succeeded", "status": "True"}], "results": [{"name": "SCRIPT_OUTPUT", "value": "v4.12.39-9"}]}
    }
  ]
}
EOF
run_notification_task "hco-bundle-registry" "Succeeded" "hco-bundle-registry-v4-12-norm1" "v4-12-openshift-virtualization-tenant"
assert_has_tag "bundle_id:4.12.39-9" "T-5c normalizes v4.12.39-9 -> bundle_id:4.12.39-9"

setup_case_env "t5c_norm2"
cat > "${CASE_TMP}/fixture-pipelinerun.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "hco-bundle-registry-v4-12-norm2",
    "namespace": "v4-12-openshift-virtualization-tenant",
    "labels": {
      "appstudio.openshift.io/application": "hco-bundle-registry-v4-12",
      "appstudio.openshift.io/component": "hco-bundle-registry-v4-12",
      "pipelinesascode.tekton.dev/event-type": "push"
    }
  },
  "spec": {"params": []},
  "status": {"conditions": [{"type": "Succeeded", "status": "True", "reason": "Succeeded"}]}
}
EOF
cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {"name": "tr-pcp", "labels": {"tekton.dev/pipelineTask": "parse-core-params"}},
      "status": {"conditions": [{"type": "Succeeded", "status": "True"}], "results": [{"name": "SCRIPT_OUTPUT", "value": "v4.12.24-.22"}]}
    }
  ]
}
EOF
run_notification_task "hco-bundle-registry" "Succeeded" "hco-bundle-registry-v4-12-norm2" "v4-12-openshift-virtualization-tenant"
assert_has_tag "bundle_id:4.12.24-22" "T-5c normalizes v4.12.24-.22 -> bundle_id:4.12.24-22"

setup_case_env "t5c_tag_dedup"
cat > "${CASE_TMP}/fixture-pipelinerun.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "fbc-pipeline-v4-21-dedup",
    "namespace": "cnv-fbc-tenant",
    "labels": {
      "appstudio.openshift.io/application": "cnv-fbc-v4-21",
      "appstudio.openshift.io/component": "cnv-fbc-v4-21",
      "pipelinesascode.tekton.dev/event-type": "push"
    },
    "annotations": {
      "pipelinesascode.tekton.dev/sha-title": "Update hco-bundle-registry:v4.21.0.rhel9-2572 on stable channel"
    }
  },
  "spec": {"params": []},
  "status": {"conditions": [{"type": "Succeeded", "status": "True", "reason": "Succeeded"}]}
}
EOF
run_notification_task "fbc-pipeline" "Succeeded" "fbc-pipeline-v4-21-dedup" "cnv-fbc-tenant" \
  "channel:stable,bundle_id:v4.21.0.rhel9-2572"
assert_tag_count "channel:stable" "1" "T-5c deduplicates channel:stable to count 1"
assert_tag_count "bundle_id:4.21.0-2572" "1" "T-5c deduplicates normalized bundle_id:4.21.0-2572 to count 1"
assert_no_tag_prefix "bundle_id:v4.21.0" "T-5c replaces unnormalized caller bundle_id tag"

echo "# T-5d: fbc-post-release with environment:production, hco_bundle_version:dummy, multi-epic tags"
setup_case_env "t5d_fbc_post_release"
cat > "${CASE_TMP}/fixture-pipelinerun.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "fbc-post-release-v4-21-prod",
    "namespace": "v4-21-openshift-virtualization-tenant",
    "labels": {}
  },
  "spec": {"params": []},
  "status": {"conditions": [{"type": "Succeeded", "status": "True", "reason": "Succeeded"}]}
}
EOF
run_notification_task "fbc-post-release" "Succeeded" "fbc-post-release-v4-21-prod" "v4-21-openshift-virtualization-tenant" \
  "application:cnv-fbc-v4-21,environment:production,hco_bundle_version:dummy,epic:CNV-1,epic:CNV-2"
assert_eq "T-5d exits 0" "0" "${LAST_RUN_EXIT}"
assert_meta_jq 'has("fbcEnv") | not' "T-5d omits .fbcEnv for fbc-post-release with environment:production"
assert_no_tag_prefix "fbc_env:stage" "T-5d does not emit fbc_env:stage"
assert_meta_jq '.skipReason == "dummy-bundle"' "T-5d sets .skipReason == dummy-bundle"
assert_has_tag "skip_reason:dummy-bundle" "T-5d emits skip_reason:dummy-bundle"
assert_has_tag "epic:CNV-1" "T-5d preserves epic:CNV-1"
assert_has_tag "epic:CNV-2" "T-5d preserves epic:CNV-2"

# ----------------------------------------------------------------------------
# T-6-extra: LC_ALL=C UTF-8 boundary + container fallback, GitLab URL/commit, TaskRunCancelled, timeout step
# ----------------------------------------------------------------------------
echo "# T-6a: LC_ALL=C multi-byte UTF-8 crossing byte 300 + fetch_one_log container fallback"
setup_case_env "t6a_lc_all_c_utf8_fallback"
MB_BOUNDARY_MSG=$(python3 -c 'print("E" * 299 + "─" * 20)')
cat > "${CASE_TMP}/fixture-pipelinerun.json" <<EOF
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "virt-operator-v4-21-utf8",
    "namespace": "v4-21-openshift-virtualization-tenant",
    "labels": {
      "appstudio.openshift.io/application": "virt-operator-v4-21",
      "appstudio.openshift.io/component": "virt-operator-v4-21"
    }
  },
  "spec": {"params": []},
  "status": {"conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "${MB_BOUNDARY_MSG}"}]}
}
EOF
cat > "${CASE_TMP}/fixture-taskruns.json" <<EOF
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {"name": "tr-custom", "labels": {"tekton.dev/pipelineTask": "custom-task"}},
      "status": {
        "podName": "pod-custom",
        "conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "${MB_BOUNDARY_MSG}"}],
        "steps": [{"name": "custom", "terminated": {"exitCode": 1, "reason": "Error"}}]
      }
    }
  ]
}
EOF
mkdir -p "${CASE_TMP}/fixture-logs/pod-custom"
echo "custom container fallback log line" > "${CASE_TMP}/fixture-logs/pod-custom/custom.log"

RUN_LC_ALL=C run_notification_task "build-container" "Failed" "virt-operator-v4-21-utf8" "v4-21-openshift-virtualization-tenant"
assert_eq "T-6a exits 0 under LC_ALL=C" "0" "${LAST_RUN_EXIT}"
assert_text_envelope_and_size 3900 "T-6a valid UTF-8 and 0 U+FFFD under LC_ALL=C across byte-300 boundary"
if [[ -s "${CASE_TMP}/captured-dd-payload.json" ]] && python3 -c '
import json, sys
t = json.load(open(sys.argv[1], encoding="utf-8")).get("text", "")
sys.exit(0 if ("### Logs" in t and "custom container fallback log line" in t) else 1)
' "${CASE_TMP}/captured-dd-payload.json"; then
  pass "T-6a fetch_one_log fell back from step-custom to custom"
else
  fail "T-6a fetch_one_log fallback to custom container failed"
fi

echo "# T-6b: revision=main + clone-repository commit + konflux-base-url + GitLab URL secret strip + links joined with ' | '"
setup_case_env "t6b_gitlab_links_commit"
cat > "${CASE_TMP}/fixture-pipelinerun.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "virt-operator-v4-21-gitlab",
    "namespace": "v4-21-openshift-virtualization-tenant",
    "labels": {
      "appstudio.openshift.io/application": "virt-operator-v4-21",
      "appstudio.openshift.io/component": "virt-operator-v4-21"
    },
    "annotations": {
      "build.appstudio.redhat.com/pull_request_number": "42"
    }
  },
  "spec": {
    "params": [
      {"name": "revision", "value": "main"},
      {"name": "git-url", "value": "https://user:glpat-tok@gitlab.cee.redhat.com/org/repo"}
    ]
  },
  "status": {"conditions": [{"type": "Succeeded", "status": "True", "reason": "Succeeded"}]}
}
EOF
cat > "${CASE_TMP}/fixture-taskruns.json" <<EOF
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {"name": "tr-clone", "labels": {"tekton.dev/pipelineTask": "clone-repository"}},
      "status": {
        "conditions": [{"type": "Succeeded", "status": "True"}],
        "results": [{"name": "commit", "value": "${COMMIT_40}"}]
      }
    }
  ]
}
EOF
run_notification_task "build-container" "Succeeded" "virt-operator-v4-21-gitlab" "v4-21-openshift-virtualization-tenant" \
  "" "" "https://konflux-override.example.com"
assert_eq "T-6b exits 0" "0" "${LAST_RUN_EXIT}"
assert_meta_jq ".gitCommit == \"${COMMIT_40}\"" "T-6b prefers clone-repository 40-char commit over branch revision 'main'"
assert_zero_secret_leaks "T-6b strips user:glpat-tok@ from URLs and tags" "glpat-tok"
if [[ -s "${CASE_TMP}/captured-dd-payload.json" ]] && python3 - "${CASE_TMP}/captured-dd-payload.json" "${COMMIT_40}" <<'PYEOF'
import json, sys
t = json.load(open(sys.argv[1], encoding="utf-8")).get("text", "")
sha7 = sys.argv[2][:7]
expected_ui = "https://konflux-override.example.com/ns/v4-21-openshift-virtualization-tenant/applications/virt-operator-v4-21/pipelineruns/virt-operator-v4-21-gitlab"
expected_pr = "https://gitlab.cee.redhat.com/org/repo/-/merge_requests/42"
expected_commit = f"https://gitlab.cee.redhat.com/org/repo/-/commit/{sys.argv[2]}"
expected_links = f"[Pipeline UI]({expected_ui}) | [PR #42]({expected_pr}) | [Commit {sha7}]({expected_commit})"
sys.exit(0 if expected_links in t else 1)
PYEOF
then
  pass "T-6b links use konflux-base-url, stripped GitLab URLs, and ' | ' separator"
else
  fail "T-6b links missing expected konflux-base-url, stripped GitLab URLs, or ' | ' separator"
fi

echo "# T-6c: TaskRunCancelled maps to status=Cancelled, alert_type=warning, omits failureReason"
setup_case_env "t6c_taskrun_cancelled"
cat > "${CASE_TMP}/fixture-pipelinerun.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "virt-operator-v4-21-cancel",
    "namespace": "v4-21-openshift-virtualization-tenant",
    "labels": {
      "appstudio.openshift.io/application": "virt-operator-v4-21",
      "appstudio.openshift.io/component": "virt-operator-v4-21"
    }
  },
  "spec": {"params": []},
  "status": {"conditions": [{"type": "Succeeded", "status": "False", "reason": "Failed", "message": "TaskRun cancelled"}]}
}
EOF
cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {"name": "tr-cancelled", "labels": {"tekton.dev/pipelineTask": "build-images"}},
      "status": {
        "conditions": [{"type": "Succeeded", "status": "False", "reason": "TaskRunCancelled", "message": "TaskRun cancelled"}]
      }
    }
  ]
}
EOF
run_notification_task "build-container" "Failed" "virt-operator-v4-21-cancel" "v4-21-openshift-virtualization-tenant"
assert_eq "T-6c exits 0" "0" "${LAST_RUN_EXIT}"
assert_meta_jq '.status == "Cancelled"' "T-6c .status == Cancelled"
assert_payload_jq '.alert_type == "warning"' "T-6c .alert_type == warning"
assert_meta_jq 'has("failureReason") | not' "T-6c omits .failureReason on Cancelled"

echo "# T-6d: TaskRun timeout does not misidentify TaskRun name 'foo-x7k' as failed_step"
setup_case_env "t6d_timeout_not_step"
cat > "${CASE_TMP}/fixture-pipelinerun.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "PipelineRun",
  "metadata": {
    "name": "virt-operator-v4-21-timeout",
    "namespace": "v4-21-openshift-virtualization-tenant",
    "labels": {
      "appstudio.openshift.io/application": "virt-operator-v4-21",
      "appstudio.openshift.io/component": "virt-operator-v4-21"
    }
  },
  "spec": {"params": []},
  "status": {"conditions": [{"type": "Succeeded", "status": "False", "reason": "TaskRunTimeout", "message": "TaskRun timed out"}]}
}
EOF
cat > "${CASE_TMP}/fixture-taskruns.json" <<'EOF'
{
  "apiVersion": "tekton.dev/v1",
  "kind": "TaskRunList",
  "items": [
    {
      "metadata": {"name": "foo-x7k", "labels": {"tekton.dev/pipelineTask": "build-images"}},
      "status": {
        "conditions": [{"type": "Succeeded", "status": "False", "reason": "TaskRunTimeout", "message": "TaskRun \"foo-x7k\" failed to finish within \"1h0m0s\""}],
        "steps": [],
        "initContainers": []
      }
    }
  ]
}
EOF
run_notification_task "build-container" "Failed" "virt-operator-v4-21-timeout" "v4-21-openshift-virtualization-tenant"
assert_eq "T-6d exits 0" "0" "${LAST_RUN_EXIT}"
assert_no_tag_prefix "failed_step:foo-x7k" "T-6d does not emit failed_step:foo-x7k on timeout"
if [[ -s "${CASE_TMP}/captured-dd-payload.json" ]] && python3 -c '
import json, re, sys
t = json.load(open(sys.argv[1], encoding="utf-8")).get("text", "")
sys.exit(1 if re.search(r"\|\s*\*\*Step\*\*\s*\|\s*foo-x7k\b", t) else 0)
' "${CASE_TMP}/captured-dd-payload.json"; then
  pass "T-6d does not surface TaskRun name 'foo-x7k' in Failure Details Step row"
else
  fail "T-6d misidentified TaskRun name 'foo-x7k' as failed Step"
fi

run_v12_scenarios

echo "--- ${PASS_COUNT} passed, ${FAIL_COUNT} failed ---"
[[ "${FAIL_COUNT}" -eq 0 ]]
