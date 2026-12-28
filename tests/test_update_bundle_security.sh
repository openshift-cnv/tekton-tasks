#!/usr/bin/env bash
# tests/test_update_bundle_security.sh
# @ai-rules:
# 1. [Architecture]: Self-contained 4-layer offline ATDD security suite for pipelines/update-bundle.yaml (VMER-3076).
#    Layer 1: Business scenarios T-1..T-7 (PR #1 scope only; deferred PR #2 items excluded).
#    Layer 2: Domain assertions reused read-only from tests/lib/assertions.sh (0 edits to tests/lib/*).
#    Layer 3: Offline sandbox & PATH stubs (git, kubectl, helm, curl, jq, sleep) + ordered env loader.
#    Layer 4: Runtime YAML script/wiring extraction (+ optional extract_step_functions_and_traps).
# 2. [Constraint]: Non-aborting runner -- every scenario runs in an isolated subshell so Red baseline reports all failures.
# 3. [Security]: Synthetic tokens ALWAYS use glpat-fake-/glpat-mock-/glpat-test- prefixes; oauth2 URLs built via variables.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PIPELINE_FILE="${UB_PIPELINE_FILE:-${REPO_ROOT}/pipelines/update-bundle.yaml}"
LIB_DIR="${REPO_ROOT}/tests/lib"

# shellcheck source=tests/lib/assertions.sh
source "${LIB_DIR}/assertions.sh"
# shellcheck source=tests/lib/extractor.sh
source "${LIB_DIR}/extractor.sh"

REAL_GIT="$(command -v git)"
REAL_JQ="$(command -v jq)"
WORK_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/ub-sec.XXXXXX")"
EXTRACTED_DIR="${WORK_ROOT}/extracted"
cleanup_all() {
  rm -rf "${WORK_ROOT}" /tmp/snapshot.json
}
trap cleanup_all EXIT

mkdir -p "${EXTRACTED_DIR}"

# Layer 4: Extract raw step scripts & YAML metadata (no substitution)
extract_ub_artifacts() {
  python3 - "${PIPELINE_FILE}" "${EXTRACTED_DIR}" <<'PYEOF'
import json, os, sys, yaml

yaml_path, out_dir = sys.argv[1:3]
doc = yaml.safe_load(open(yaml_path, encoding="utf-8"))
spec = doc.get("spec") or {}
t0 = spec["tasks"][0]
steps = {s["name"]: s for s in t0["taskSpec"]["steps"]}
fin = {t["name"]: t for t in (spec.get("finally") or [])}
sl_step = fin["slack-webhook-notification"]["taskSpec"]["steps"][0]

for fname, sobj in (
    ("step-update-bundle-raw.sh", steps["update-bundle"]),
    ("step-push-chart-raw.sh", steps["push-release-chart"]),
    ("step-slack-raw.sh", sl_step),
):
    with open(os.path.join(out_dir, fname), "w", encoding="utf-8") as f:
        f.write(sobj.get("script") or "")

with open(os.path.join(out_dir, "wiring.json"), "w", encoding="utf-8") as wf:
    json.dump({
        "update_bundle_env": steps["update-bundle"].get("env") or [],
        "update_bundle_envFrom": steps["update-bundle"].get("envFrom") or [],
        "push_chart_env": steps["push-release-chart"].get("env") or [],
        "push_chart_envFrom": steps["push-release-chart"].get("envFrom") or [],
        "slack_env": sl_step.get("env") or [],
    }, wf, indent=2)
PYEOF
}

# Prepare a sandboxed copy of a step script (rewriting container-only paths + Tekton param substitution)
render_step_script() {
  local raw_file="$1" out_file="$2" sandbox="$3"
  local snap="${4:-}" skel_ver="${5:-0.0.0-skeleton}" dbg="${6:-false}" inject_setx="${7:-0}"
  python3 - "${raw_file}" "${out_file}" "${sandbox}" "${snap}" "${skel_ver}" "${dbg}" "${inject_setx}" <<'PYEOF'
import sys

raw_f, out_f, sb, snap, skel_ver, dbg, inject_setx = sys.argv[1:8]
txt = open(raw_f, encoding="utf-8").read()
txt = txt.replace("/tekton/results", f"{sb}/results")
txt = txt.replace("/var/shared", f"{sb}/shared")
txt = txt.replace("/tmp/quay-builds-creds", f"{sb}/quay-creds")
txt = txt.replace("$(params.SNAPSHOT)", snap)
txt = txt.replace("$(params.SKELETON_CHART_VERSION)", skel_ver)
txt = txt.replace("$(params.DEBUG)", dbg)
if inject_setx == "1":
    lines = txt.splitlines(keepends=True)
    if lines and lines[0].startswith("#!"):
        lines.insert(1, "set -x\n")
    else:
        lines.insert(0, "set -x\n")
    txt = "".join(lines)
with open(out_f, "w", encoding="utf-8") as f:
    f.write(txt)
PYEOF
}

# Ordered steps[].env resolver (strictly ignores envFrom, emulates kubelet $(VAR) expansion)
resolve_env_strict() {
  local step_key="$1" snap="$2" skel_ver="$3" dbg="$4" tok="$5" wh_url="$6"
  python3 - "${EXTRACTED_DIR}/wiring.json" "${step_key}" "${snap}" "${skel_ver}" "${dbg}" "${tok}" "${wh_url}" <<'PYEOF'
import json, re, sys

wiring = json.load(open(sys.argv[1], encoding="utf-8"))
step_key, snap, skel_ver, dbg, tok, wh_url = sys.argv[2:8]
env_list = wiring.get(step_key) or []
params = {
    "SNAPSHOT": snap, "snapshot": snap,
    "SKELETON_CHART_VERSION": skel_ver, "DEBUG": dbg, "APPLICATION": "hco-bundle-registry",
}
ctx = {
    "context.pipelineRun.name": "ub-sec-run-1",
    "context.pipelineRun.namespace": "v4-21-openshift-virtualization-tenant",
}
secrets = {
    ("hco-updater-gitlab-token", "GITLAB_TOKEN"): tok,
    ("slack-cnv-ci-release", "cnv-ci-release"): wh_url,
}
resolved = {}
for item in env_list:
    name = item.get("name", "")
    if not name:
        continue
    if "valueFrom" in item and item["valueFrom"]:
        sk = item["valueFrom"].get("secretKeyRef") or {}
        key = (sk.get("name", ""), sk.get("key", ""))
        if key in secrets:
            resolved[name] = secrets[key]
    elif "value" in item:
        val = str(item["value"])
        val = re.sub(r"\$\(params\.([A-Za-z0-9_-]+)\)", lambda m: params.get(m.group(1), m.group(0)), val)
        for ck, cv in ctx.items():
            val = val.replace(f"$({ck})", cv)
        val = re.sub(r"\$\(([A-Za-z_][A-Za-z0-9_]*)\)", lambda m: resolved.get(m.group(1), m.group(0)), val)
        resolved[name] = val
for k, v in resolved.items():
    sys.stdout.buffer.write(f"{k}={v}\0".encode("utf-8"))
PYEOF
}

load_nul_env() {
  local nul_file="$1" entry k v
  while IFS= read -r -d '' entry; do
    k="${entry%%=*}"
    v="${entry#*=}"
    printf -v "${k}" '%s' "${v}"
    export "${k?}"
  done < "${nul_file}"
}

has_env_secret_key() {
  local step_key="$1" env_name="$2"
  python3 -c 'import json,sys; w=json.load(open(sys.argv[1])); sys.exit(0 if any(e.get("name")==sys.argv[3] and "valueFrom" in e for e in w.get(sys.argv[2],[])) else 1)' \
    "${EXTRACTED_DIR}/wiring.json" "${step_key}" "${env_name}"
}

# Layer 3: Initialize offline sandbox with bare repo + PATH stubs
setup_ub_sandbox() {
  local name="$1"
  SANDBOX="${WORK_ROOT}/${name}"
  rm -rf "${SANDBOX}" /tmp/snapshot.json
  mkdir -p "${SANDBOX}/bin" "${SANDBOX}/results" "${SANDBOX}/shared" "${SANDBOX}/work" \
    "${SANDBOX}/home/.config/helm/registry" "${SANDBOX}/tmp" "${SANDBOX}/quay-creds"
  BARE_REPO="${SANDBOX}/hco-bundle-registry.git"
  "${REAL_GIT}" init -q --bare --initial-branch=main "${BARE_REPO}"
  local seed="${SANDBOX}/seed"
  "${REAL_GIT}" clone -q "file://${BARE_REPO}" "${seed}" 2>/dev/null
  mkdir -p "${seed}/components/hco-bundle-registry"
  printf '{"metadata":{"Version":{"XY":"v4.21","Z":"8","os":"rhel9","release":"47"}}}\n' > "${seed}/build-bundle.json"
  printf '{}\n' > "${seed}/components/hco-bundle-registry/core-params.json"
  printf '{}\n' > "${seed}/components/hco-bundle-registry/extra-params.json"
  printf '{}\n' > "${seed}/components/hco-bundle-registry/snapshots.json"
  "${REAL_GIT}" -C "${seed}" add .
  "${REAL_GIT}" -C "${seed}" -c user.name="seed" -c user.email="seed@redhat.com" commit -q -m "seed"
  SEED_SHA="$("${REAL_GIT}" -C "${seed}" rev-parse HEAD)"
  "${REAL_GIT}" -C "${seed}" push -q origin main
  rm -rf "${seed}"

  cat > "${SANDBOX}/snapshot.json" <<EOF
{"apiVersion":"appstudio.redhat.com/v1alpha1","kind":"Snapshot","metadata":{"name":"hco-bundle-registry-snap-1","namespace":"v4-21-openshift-virtualization-tenant"},"spec":{"application":"hco-bundle-registry","components":[{"name":"hco-bundle-registry","containerImage":"quay.io/org/hco-bundle-registry-operator@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","source":{"git":{"revision":"${SEED_SHA}"}}}]}}
EOF

  echo "0" > "${SANDBOX}/git-push-attempts"
  echo "0" > "${SANDBOX}/helm-calls"
  : > "${SANDBOX}/git-ops.log"
  : > "${SANDBOX}/jq-argv.log"
  : > "${SANDBOX}/curl-argv.log"

  # sleep no-op for fast deterministic retries
  printf '#!/usr/bin/env bash\nexit 0\n' > "${SANDBOX}/bin/sleep"

  # kubectl stub
  cat > "${SANDBOX}/bin/kubectl" <<EOF
#!/usr/bin/env bash
set -euo pipefail
if [[ "\$1" == "get" && "\$2" == "snapshot" ]]; then
  if [[ " \$* " == *" -oyaml "* ]]; then
    python3 -c 'import json,sys,yaml; print(yaml.safe_dump(json.load(open(sys.argv[1]))))' "${SANDBOX}/snapshot.json"
  else
    cat "${SANDBOX}/snapshot.json"
  fi
  exit 0
fi
echo "Mock kubectl unsupported: \$*" >&2; exit 1
EOF

  # git wrapper: offline rewrite, .git/config capture, askpass/helper-reset check, http_403 & forced stderr leak
  cat > "${SANDBOX}/bin/git" <<EOF
#!/usr/bin/env bash
set -euo pipefail
REAL_GIT="${REAL_GIT}"
REAL_JQ="${REAL_JQ}"
subcmd=""
helper_reset="false"
prev=""
orig_args=("\$@")
for a in "\$@"; do
  if [[ "\${prev}" == "-c" && "\${a}" == "credential.helper=" ]]; then helper_reset="true"; fi
  prev="\${a}"
done
for a in "\$@"; do
  if [[ "\${a}" == -* || "\${a}" == "credential.helper=" ]]; then continue; fi
  subcmd="\${a}"; break
done
echo "\${subcmd}|helper_reset=\${helper_reset}" >> "${SANDBOX}/git-ops.log"

if [[ "\${subcmd}" == "clone" ]]; then
  ap_path="\${GIT_ASKPASS:-}"
  term_zero="false"; mode_700="false"; gcfg_null="false"; nosys_set="false"; tok_ok="false"
  [[ "\${GIT_TERMINAL_PROMPT:-}" == "0" ]] && term_zero="true"
  [[ "\${GIT_CONFIG_GLOBAL:-}" == "/dev/null" ]] && gcfg_null="true"
  [[ "\${GIT_CONFIG_NOSYSTEM:-}" == "1" ]] && nosys_set="true"
  if [[ -n "\${ap_path}" && -f "\${ap_path}" && -x "\${ap_path}" ]]; then
    [[ "\$(stat -c '%a' "\${ap_path}")" == "700" ]] && mode_700="true"
    u_out="\$("\${ap_path}" "Username for 'https://gitlab.cee.redhat.com':" 2>/dev/null || true)"
    p_out="\$("\${ap_path}" "Password for 'https://oauth2@gitlab.cee.redhat.com':" 2>/dev/null || true)"
    if [[ "\${u_out}" == "oauth2" && -n "\${EXPECTED_GIT_TOKEN:-}" && "\${p_out}" == "\${EXPECTED_GIT_TOKEN}" ]]; then tok_ok="true"; fi
  fi
  raw_clone_url=""
  rw_args=()
  for a in "\${orig_args[@]}"; do
    if [[ "\${a}" == https://*gitlab.cee.redhat.com* ]]; then
      raw_clone_url="\${a}"
      rw_args+=("file://${BARE_REPO}")
    elif [[ "\${a}" =~ ^(https?|git|ssh):// ]]; then
      echo "fatal: blocked external URL in offline sandbox" >&2; exit 128
    else
      rw_args+=("\${a}")
    fi
  done
  "\${REAL_JQ}" -n --argjson hr "\${helper_reset}" --argjson tz "\${term_zero}" --argjson m7 "\${mode_700}" \
    --argjson gn "\${gcfg_null}" --argjson ns "\${nosys_set}" --argjson tk "\${tok_ok}" \
    --arg ap "\${ap_path}" --arg url "\${raw_clone_url}" \
    '{helper_reset:\$hr,terminal_prompt_zero:\$tz,mode_700:\$m7,global_cfg_null:\$gn,nosystem_set:\$ns,token_verified:\$tk,askpass_path:\$ap,clone_url:\$url}' \
    > "${SANDBOX}/askpass-check.json"
  "\${REAL_GIT}" "\${rw_args[@]}"
  if [[ -f "hco-bundle-registry/.git/config" ]]; then cp "hco-bundle-registry/.git/config" "${SANDBOX}/captured-git-config"; fi
  exit 0
fi

if [[ "\${subcmd}" == "fetch" ]]; then
  echo "\${helper_reset}" > "${SANDBOX}/fetch-helper-reset"
  if [[ "\${FORCE_GIT_STDERR_LEAK:-0}" == "1" ]]; then
    echo "fatal: forced diag token=\${EXPECTED_GIT_TOKEN:-}" >&2; exit 128
  fi
  orig_url="\$("\${REAL_GIT}" remote get-url origin 2>/dev/null || true)"
  if [[ "\${orig_url}" == https://*gitlab.cee.redhat.com* ]]; then
    exec "\${REAL_GIT}" -c "url.file://${BARE_REPO}.insteadOf=\${orig_url}" "\${orig_args[@]}"
  fi
  if [[ "\${orig_url}" != file://* ]]; then
    echo "fatal: blocked non-file fetch URL in offline sandbox" >&2; exit 128
  fi
  exec "\${REAL_GIT}" "\${orig_args[@]}"
fi

if [[ "\${subcmd}" == "push" ]]; then
  [[ -f ".git/config" ]] && cp ".git/config" "${SANDBOX}/captured-git-config"
  echo "\${helper_reset}" > "${SANDBOX}/push-helper-reset"
  cnt=\$(( \$(cat "${SANDBOX}/git-push-attempts") + 1 ))
  echo "\${cnt}" > "${SANDBOX}/git-push-attempts"
  if [[ "\${FORCE_GIT_STDERR_LEAK:-0}" == "1" ]]; then
    echo "fatal: forced push diag token=\${EXPECTED_GIT_TOKEN:-}" >&2; exit 128
  fi
  orig_url="\$("\${REAL_GIT}" remote get-url origin 2>/dev/null || echo 'origin')"
  if [[ "\${GIT_WRAPPER_MODE:-normal}" == "http_403" ]]; then
    echo "fatal: unable to access '\${orig_url}': The requested URL returned error: 403" >&2
    exit 128
  fi
  if [[ "\${orig_url}" == https://*gitlab.cee.redhat.com* ]]; then
    exec "\${REAL_GIT}" -c "url.file://${BARE_REPO}.insteadOf=\${orig_url}" -c "url.file://${BARE_REPO}.pushInsteadOf=\${orig_url}" "\${orig_args[@]}"
  fi
  if [[ "\${orig_url}" != file://* ]]; then
    echo "fatal: blocked non-file push URL in offline sandbox" >&2; exit 128
  fi
  exec "\${REAL_GIT}" "\${orig_args[@]}"
fi

exec "\${REAL_GIT}" "\${orig_args[@]}"
EOF

  # helm stub
  cat > "${SANDBOX}/bin/helm" <<EOF
#!/usr/bin/env bash
set -euo pipefail
c=\$(( \$(cat "${SANDBOX}/helm-calls") + 1 )); echo "\${c}" > "${SANDBOX}/helm-calls"
sub="\${1:-} \${2:-}"
if [[ "\${sub}" == "registry login" ]]; then
  pw="\$(cat)"
  printf '%s' "\${pw}" > "${SANDBOX}/helm-login-stdin"
  cfg="\${HELM_REGISTRY_CONFIG:-\${XDG_CONFIG_HOME:-\${HOME:-/tmp}/.config}/helm/registry/config.json}"
  mkdir -p "\$(dirname "\${cfg}")"
  printf '{"auths":{"quay.io":{}}}\n' > "\${cfg}"
  if [[ "\${FORCE_QUAY_STDERR_LEAK:-0}" == "1" ]]; then
    echo "WARNING: mock helm login error pw=\${pw}" >&2
  fi
  echo "Login Succeeded"
  exit 0
fi
if [[ "\${1:-}" == "pull" ]]; then
  if [[ "\${FORCE_QUAY_STDERR_LEAK:-0}" == "1" ]]; then
    echo "Error: mock helm pull failed pw=\${EXPECTED_QUAY_PW:-}" >&2; exit 1
  fi
  mkdir -p hco-bundle-registry/templates
  printf 'apiVersion: v2\nname: hco-bundle-registry\nversion: 0.0.0-skeleton\nappVersion: 0.0.0\n' > hco-bundle-registry/Chart.yaml
  printf 'global: {}\n' > hco-bundle-registry/values.yaml
  printf '{{- define "hco-bundle-registry-osver.labels" -}}ok{{- end -}}\n' > hco-bundle-registry/templates/_helpers.tpl
  printf 'name: hco-bundle-registry-osver\n' > hco-bundle-registry/templates/releases.yaml
  exit 0
fi
if [[ "\${1:-}" == "lint" ]]; then exit 0; fi
if [[ "\${1:-}" == "package" ]]; then
  nm="\$(yq '.name' Chart.yaml | tr -d '\"')"; vr="\$(yq '.version' Chart.yaml | tr -d '\"')"
  touch "\${nm}-\${vr}.tgz"; exit 0
fi
if [[ "\${1:-}" == "push" ]]; then exit 0; fi
exit 0
EOF

  # jq shim logging argv before invoking REAL_JQ
  cat > "${SANDBOX}/bin/jq" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${SANDBOX}/jq-argv.log"
exec "${REAL_JQ}" "\$@"
EOF

  # curl stub reading -K - stdin config & recording argv
  cat > "${SANDBOX}/bin/curl" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "\$*" >> "${SANDBOX}/curl-argv.log"
used_k="false"
used_fail="false"
prev=""
for a in "\$@"; do
  if [[ "\${prev}" == "-K" && "\${a}" == "-" ]]; then used_k="true"; fi
  if [[ "\${a}" == "--fail" || "\${a}" =~ ^-[A-Za-z]*f[A-Za-z]*$ ]]; then used_fail="true"; fi
  prev="\${a}"
done
if [[ "\${used_k}" == "true" ]]; then
  cat > "${SANDBOX}/curl-stdin-cfg"
fi
mode="\${MOCK_CURL_MODE:-http_200}"
if [[ "\${mode}" == "http_403" ]]; then
  if [[ -n "\${MOCK_CURL_STDERR_URL:-}" ]]; then echo "curl mock err url=\${MOCK_CURL_STDERR_URL}" >&2; fi
  if [[ "\${used_fail}" == "true" ]]; then exit 22; fi
  printf '403'; exit 0
elif [[ "\${mode}" == "conn_fail" ]]; then
  if [[ -n "\${MOCK_CURL_STDERR_URL:-}" ]]; then echo "curl: (7) Failed to connect to \${MOCK_CURL_STDERR_URL}" >&2; fi
  exit 7
fi
printf '200'; exit 0
EOF
  chmod +x "${SANDBOX}/bin/"*
}

write_quay_secret() {
  local mode="$1" pw="${2:-}"
  if [[ "${mode}" == "valid" ]]; then
    printf '{"auths":{"quay.io":{"username":"bot","password":"%s"}}}\n' "${pw}" > "${SANDBOX}/quay-creds/.dockerconfigjson"
  elif [[ "${mode}" == "missing_pw" ]]; then
    printf '{"auths":{"quay.io":{"username":"bot"}}}\n' > "${SANDBOX}/quay-creds/.dockerconfigjson"
  elif [[ "${mode}" == "null_pw" ]]; then
    printf '{"auths":{"quay.io":{"username":"bot","password":null}}}\n' > "${SANDBOX}/quay-creds/.dockerconfigjson"
  fi
}

run_step1() {
  local tok="$1" dbg="$2"
  local snap_override="${3:-v4-21-openshift-virtualization-tenant/hco-bundle-registry-snap-1}"
  local script_f="${SANDBOX}/run-step1.sh" nul_f="${SANDBOX}/step1.nul"
  render_step_script "${EXTRACTED_DIR}/step-update-bundle-raw.sh" "${script_f}" "${SANDBOX}" \
    "${snap_override}" "0.0.0-skeleton" "${dbg}" "0"
  resolve_env_strict "update_bundle_env" "${snap_override}" "0.0.0-skeleton" "${dbg}" "${tok}" "" > "${nul_f}"
  local rc=0
  set +e
  (
    cd "${SANDBOX}/work"
    unset GITLAB_TOKEN GIT_ASKPASS GIT_TERMINAL_PROMPT GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM
    export PATH="${SANDBOX}/bin:${PATH}" HOME="${SANDBOX}/home" TMPDIR="${SANDBOX}/tmp"
    export EXPECTED_GIT_TOKEN="${EXPECTED_GIT_TOKEN:-${tok}}"
    load_nul_env "${nul_f}"
    bash "${script_f}"
  ) > "${SANDBOX}/step1.log" 2>&1
  rc=$?
  set -e
  STEP1_EXIT="${rc}"
}

run_step2() {
  local pw="$1" dbg="$2"
  local script_f="${SANDBOX}/run-step2.sh" nul_f="${SANDBOX}/step2.nul"
  printf '{}' > "${SANDBOX}/results/snapshots-to-release"
  printf '4.21.8-rhel9.47' > "${SANDBOX}/results/bundle-version"
  render_step_script "${EXTRACTED_DIR}/step-push-chart-raw.sh" "${script_f}" "${SANDBOX}" \
    "v4-21-openshift-virtualization-tenant/hco-bundle-registry-snap-1" "0.0.0-skeleton" "${dbg}" "0"
  resolve_env_strict "push_chart_env" "v4-21-openshift-virtualization-tenant/hco-bundle-registry-snap-1" "0.0.0-skeleton" "${dbg}" "" "" > "${nul_f}"
  local rc=0
  set +e
  (
    cd "${SANDBOX}/work"
    export PATH="${SANDBOX}/bin:${PATH}" TMPDIR="${SANDBOX}/tmp"
    load_nul_env "${nul_f}"
    # Always isolate HOME/XDG/HELM_REGISTRY_CONFIG to sandbox so local host /tmp/.config is never touched.
    export HOME="${SANDBOX}/home" XDG_CONFIG_HOME="${SANDBOX}/home/.config"
    export HELM_REGISTRY_CONFIG="${SANDBOX}/home/.config/helm/registry/config.json"
    export EXPECTED_QUAY_PW="${pw}"
    bash "${script_f}"
  ) > "${SANDBOX}/step2.log" 2>&1
  rc=$?
  set -e
  STEP2_EXIT="${rc}"
}

run_slack() {
  local wh_url="$1" inject_setx="${2:-0}"
  local script_f="${SANDBOX}/run-slack.sh" nul_f="${SANDBOX}/slack.nul"
  render_step_script "${EXTRACTED_DIR}/step-slack-raw.sh" "${script_f}" "${SANDBOX}" \
    "v4-21-openshift-virtualization-tenant/hco-bundle-registry-snap-1" "0.0.0-skeleton" "false" "${inject_setx}"
  resolve_env_strict "slack_env" "v4-21-openshift-virtualization-tenant/hco-bundle-registry-snap-1" "0.0.0-skeleton" "false" "" "${wh_url}" > "${nul_f}"
  local rc=0
  set +e
  (
    cd "${SANDBOX}/work"
    unset WEBHOOK_URL WEBHOOK_URL_CLEAN
    export PATH="${SANDBOX}/bin:${PATH}" HOME="${SANDBOX}/home" TMPDIR="${SANDBOX}/tmp"
    load_nul_env "${nul_f}"
    bash "${script_f}"
  ) > "${SANDBOX}/slack.log" 2>&1
  rc=$?
  set -e
  SLACK_EXIT="${rc}"
}

no_secret_in_paths() {
  local secret="$1"; shift
  local target
  for target in "$@"; do
    if [[ -e "${target}" ]] && grep -rnqF -- "${secret}" "${target}" 2>/dev/null; then
      return 1
    fi
  done
  return 0
}

# ============================================================
# Layer 1 Scenarios (T-1..T-7)
# ============================================================
scenario_t1_happy_path_and_redact_return_zero() {
  begin_scenario "T-1: Happy path bundle update, clean remote, askpass cleanup, debug=false redact_secrets() returns 0"
  local tok="glpat-fake-happy-tok-001"
  setup_ub_sandbox "t1"
  run_step1 "${tok}" "false"
  assert_eq "T-1 step-update-bundle exits 0" "0" "${STEP1_EXIT}"
  assert_eq "T-1 git push ran >= 1" "true" "$([[ "$(cat "${SANDBOX}/git-push-attempts")" -ge 1 ]] && echo true || echo false)"
  assert_eq "T-1 captured .git/config has zero token" "true" "$(no_secret_in_paths "${tok}" "${SANDBOX}/captured-git-config" && echo true || echo false)"
  assert_eq "T-1 askpass-check.json written" "true" "$([[ -s "${SANDBOX}/askpass-check.json" ]] && echo true || echo false)"
  local ap_path=""
  if [[ -s "${SANDBOX}/askpass-check.json" ]]; then
    ap_path="$("${REAL_JQ}" -r '.askpass_path' "${SANDBOX}/askpass-check.json")"
    assert_eq "T-1 clone_url is clean token-free oauth2@" \
      "https://oauth2@gitlab.cee.redhat.com/openshift-virtualization/konflux-builds/v4-21/hco-bundle-registry.git" \
      "$("${REAL_JQ}" -r '.clone_url' "${SANDBOX}/askpass-check.json")"
    assert_eq "T-1 askpass token verified" "true" "$("${REAL_JQ}" -r '.token_verified' "${SANDBOX}/askpass-check.json")"
    assert_eq "T-1 askpass path non-empty" "true" "$([[ -n "${ap_path}" ]] && echo true || echo false)"
    assert_eq "T-1 askpass deleted on EXIT" "false" "$([[ -n "${ap_path}" && -e "${ap_path}" ]] && echo true || echo false)"
  fi
  assert_eq "T-1 bundle-version written" "4.21.8-rhel9.47" "$(cat "${SANDBOX}/results/bundle-version" 2>/dev/null || true)"
  assert_eq "T-1 zero token leak across logs/results" "true" "$(no_secret_in_paths "${tok}" "${SANDBOX}/step1.log" "${SANDBOX}/results" && echo true || echo false)"

  # Direct debug=false redact_secrets() return-0 + glob-safe + no-trailing-newline test
  extract_step_functions_and_traps "${EXTRACTED_DIR}/step-update-bundle-raw.sh" "${SANDBOX}/s1-funcs.sh" "${SANDBOX}/s1-traps.sh"
  local rs_out="" rs_rc=0
  set +e
  rs_out=$( (
    set -eo pipefail
    source "${SANDBOX}/s1-funcs.sh"
    declare -F redact_secrets >/dev/null
    GITLAB_TOKEN='glpat-fake-*?[a]'
    printf 'err=%s' "${GITLAB_TOKEN}" | redact_secrets
  ) 2>&1 )
  rs_rc=$?
  set -e
  assert_eq "T-1 debug=false redact_secrets() returns 0 under set -eo pipefail" "0" "${rs_rc}"
  assert_eq "T-1 redact_secrets() glob-safe + preserves last line without newline" "err=[REDACTED]" "${rs_out}"

  # C6-2: CR/LF-stripped clean token redaction, runtime Step 1 trailing \r\n, and CR/LF-only fail-closed
  local crlf_out="" crlf_rc=0
  set +e
  crlf_out=$( (
    set -eo pipefail
    source "${SANDBOX}/s1-funcs.sh"
    GITLAB_TOKEN=$'glpat-fake-crlf-77\r\n'
    printf 'err=glpat-fake-crlf-77\n' | redact_secrets
  ) 2>&1 )
  crlf_rc=$?
  set -e
  assert_eq "T-1 (C6-2) redact_secrets() CR/LF token returns 0" "0" "${crlf_rc}"
  assert_eq "T-1 (C6-2) redact_secrets() strips CR/LF before matching" "err=[REDACTED]" "${crlf_out}"

  setup_ub_sandbox "t1_crlf_step1"
  EXPECTED_GIT_TOKEN="glpat-fake-crlf-77" FORCE_GIT_STDERR_LEAK="1" run_step1 $'glpat-fake-crlf-77\r\n' "false"
  assert_eq "T-1 (C6-2) trailing CR/LF token stripped for askpass" "true" \
    "$("${REAL_JQ}" -r '.token_verified' "${SANDBOX}/askpass-check.json" 2>/dev/null || echo false)"
  assert_eq "T-1 (C6-2) trailing CR/LF token not leaked in step1.log" "true" \
    "$(no_secret_in_paths "glpat-fake-crlf-77" "${SANDBOX}/step1.log" && echo true || echo false)"
  assert_contains "T-1 (C6-2) trailing CR/LF token redacted in step1.log" "[REDACTED]" "$(cat "${SANDBOX}/step1.log")"

  setup_ub_sandbox "t1_crlf_only"
  run_step1 $'\r\n' "false"
  assert_ne "T-1 (C6-2) CR/LF-only token fails closed" "0" "${STEP1_EXIT}"
}

scenario_t2_http_403_push_failure_no_leak() {
  begin_scenario "T-2: HTTP 403 git push failure leaks zero special-char token and cleans askpass"
  local tok="-glpat-fake-403*?[a]"
  setup_ub_sandbox "t2"
  GIT_WRAPPER_MODE="http_403" run_step1 "${tok}" "false"
  assert_ne "T-2 step-update-bundle exits non-zero on HTTP 403" "0" "${STEP1_EXIT}"
  assert_eq "T-2 git push attempted >= 1" "true" "$([[ "$(cat "${SANDBOX}/git-push-attempts")" -ge 1 ]] && echo true || echo false)"
  assert_eq "T-2 zero token leak across .git/config/logs/results" "true" \
    "$(no_secret_in_paths "${tok}" "${SANDBOX}/captured-git-config" "${SANDBOX}/step1.log" "${SANDBOX}/results" && echo true || echo false)"
  local ap_path=""
  [[ -s "${SANDBOX}/askpass-check.json" ]] && ap_path="$("${REAL_JQ}" -r '.askpass_path' "${SANDBOX}/askpass-check.json")"
  assert_eq "T-2 clone_url is clean token-free oauth2@" \
    "https://oauth2@gitlab.cee.redhat.com/openshift-virtualization/konflux-builds/v4-21/hco-bundle-registry.git" \
    "$("${REAL_JQ}" -r '.clone_url' "${SANDBOX}/askpass-check.json" 2>/dev/null || true)"
  assert_eq "T-2 askpass path was used" "true" "$([[ -n "${ap_path}" ]] && echo true || echo false)"
  assert_eq "T-2 askpass deleted on failure EXIT" "false" "$([[ -n "${ap_path}" && -e "${ap_path}" ]] && echo true || echo false)"

  # T2: invalid namespaces deriving bad VERSION fail closed before git clone
  local bad_ns
  for bad_ns in "invalid-ns" "v4-21/../../evil"; do
    setup_ub_sandbox "t2_badns_$(printf '%s' "${bad_ns}" | tr -c 'a-zA-Z0-9' '_')"
    "${REAL_JQ}" --arg ns "${bad_ns}" '.metadata.namespace = $ns' "${SANDBOX}/snapshot.json" > "${SANDBOX}/snapshot.json.tmp"
    mv "${SANDBOX}/snapshot.json.tmp" "${SANDBOX}/snapshot.json"
    run_step1 "${tok}" "false" "${bad_ns}/hco-bundle-registry-snap-1"
    assert_ne "T-2 (${bad_ns}) exits non-zero" "0" "${STEP1_EXIT}"
    assert_contains "T-2 (${bad_ns}) logs Invalid VERSION" "Invalid VERSION" "$(cat "${SANDBOX}/step1.log")"
    assert_eq "T-2 (${bad_ns}) 0 git clones" "false" "$([[ -s "${SANDBOX}/askpass-check.json" ]] && echo true || echo false)"
  done
}

scenario_t3_askpass_isolation_and_real_git_override() {
  begin_scenario "T-3: Ambient credential.helper overridden by -c credential.helper= without GIT_CONFIG_NOSYSTEM=1"
  local tok="glpat-fake-sp|a&b\\c*d?e[f\$g'h\"i"
  setup_ub_sandbox "t3"
  run_step1 "${tok}" "false"
  if [[ -s "${SANDBOX}/askpass-check.json" ]]; then
    assert_eq "T-3 clone_url is clean token-free oauth2@" \
      "https://oauth2@gitlab.cee.redhat.com/openshift-virtualization/konflux-builds/v4-21/hco-bundle-registry.git" \
      "$("${REAL_JQ}" -r '.clone_url' "${SANDBOX}/askpass-check.json")"
    assert_eq "T-3 GIT_ASKPASS mode 700" "true" "$("${REAL_JQ}" -r '.mode_700' "${SANDBOX}/askpass-check.json")"
    assert_eq "T-3 GIT_TERMINAL_PROMPT=0" "true" "$("${REAL_JQ}" -r '.terminal_prompt_zero' "${SANDBOX}/askpass-check.json")"
    assert_eq "T-3 GIT_CONFIG_GLOBAL=/dev/null" "true" "$("${REAL_JQ}" -r '.global_cfg_null' "${SANDBOX}/askpass-check.json")"
    assert_eq "T-3 GIT_CONFIG_NOSYSTEM not set to 1" "false" "$("${REAL_JQ}" -r '.nosystem_set' "${SANDBOX}/askpass-check.json")"
    assert_eq "T-3 clone passed -c credential.helper=" "true" "$("${REAL_JQ}" -r '.helper_reset' "${SANDBOX}/askpass-check.json")"
    assert_eq "T-3 push passed -c credential.helper=" "true" "$(cat "${SANDBOX}/push-helper-reset" 2>/dev/null || echo false)"
    assert_eq "T-3 special-char token round-tripped via askpass" "true" "$("${REAL_JQ}" -r '.token_verified' "${SANDBOX}/askpass-check.json")"
  else
    fail "T-3 askpass-check.json missing"
  fi
  # Real git subtest proving -c credential.helper= beats dummy global helper WITHOUT GIT_CONFIG_NOSYSTEM=1
  local gcfg="${SANDBOX}/dummy-global.cfg" sent="${SANDBOX}/helper-sentinel" ap="${SANDBOX}/real-ap.sh"
  printf '[credential]\n\thelper = "!sh -c '\''echo HIT > %s; echo username=bad; echo password=bad'\''"\n' "${sent}" > "${gcfg}"
  printf '#!/usr/bin/env bash\ncase "$1" in Username*|username*) printf "%%s\\n" oauth2 ;; Password*|password*) printf "%%s\\n" "$T3_TOK" ;; esac\n' > "${ap}"
  chmod 700 "${ap}"
  local fill_out=""
  fill_out=$(T3_TOK="${tok}" GIT_CONFIG_GLOBAL="${gcfg}" GIT_ASKPASS="${ap}" GIT_TERMINAL_PROMPT=0 \
    "${REAL_GIT}" -c credential.helper= credential fill <<< $'protocol=https\nhost=gitlab.cee.redhat.com\n' 2>/dev/null || true)
  assert_eq "T-3 real git dummy global helper not invoked" "false" "$([[ -e "${sent}" ]] && echo true || echo false)"
  assert_contains "T-3 real git returned special-char token verbatim" "password=${tok}" "${fill_out}"
}

scenario_t4_debug_true_xtrace_and_cleanup() {
  begin_scenario "T-4: DEBUG=true with forced-stderr secret leaks zero credentials and cleans askpass & Helm config"
  local gl_tok="glpat-fake-dbg-9876" q_pw="quay-fake-pw-9876" wh_sec="whsec_dbg_9876"
  local wh_url="https://hooks.slack.com/services/T1/B1/${wh_sec}"
  setup_ub_sandbox "t4"
  FORCE_GIT_STDERR_LEAK="1" run_step1 "${gl_tok}" "true"
  assert_eq "T-4 Step 1 DEBUG=true forced-stderr zero GITLAB_TOKEN leak" "true" \
    "$(no_secret_in_paths "${gl_tok}" "${SANDBOX}/step1.log" "${SANDBOX}/captured-git-config" "${SANDBOX}/results" && echo true || echo false)"
  assert_contains "T-4 Step 1 forced-stderr log shows [REDACTED]" "[REDACTED]" "$(cat "${SANDBOX}/step1.log")"
  local ap_path=""
  [[ -s "${SANDBOX}/askpass-check.json" ]] && ap_path="$("${REAL_JQ}" -r '.askpass_path' "${SANDBOX}/askpass-check.json")"
  assert_eq "T-4 Step 1 askpass path non-empty" "true" "$([[ -n "${ap_path}" ]] && echo true || echo false)"
  assert_eq "T-4 Step 1 askpass deleted on DEBUG=true failure EXIT" "false" "$([[ -n "${ap_path}" && -e "${ap_path}" ]] && echo true || echo false)"

  write_quay_secret "valid" "${q_pw}"
  FORCE_QUAY_STDERR_LEAK="1" run_step2 "${q_pw}" "true"
  assert_eq "T-4 Step 2 DEBUG=true forced-stderr zero QUAY_PASSWORD leak" "true" \
    "$(no_secret_in_paths "${q_pw}" "${SANDBOX}/step2.log" && echo true || echo false)"
  assert_contains "T-4 Step 2 forced-stderr log shows [REDACTED]" "[REDACTED]" "$(cat "${SANDBOX}/step2.log")"
  assert_eq "T-4 Step 2 Helm registry config deleted on EXIT" "false" \
    "$([[ -e "${SANDBOX}/home/.config/helm/registry/config.json" ]] && echo true || echo false)"

  rm -rf "${SANDBOX}/tmp" && mkdir -p "${SANDBOX}/tmp"
  MOCK_CURL_MODE="http_403" MOCK_CURL_STDERR_URL="${wh_url}" run_slack "${wh_url}" "1"
  assert_eq "T-4 Slack set -x zero WEBHOOK_URL secret leak" "true" \
    "$(no_secret_in_paths "${wh_sec}" "${SANDBOX}/slack.log" && echo true || echo false)"
  assert_contains "T-4 Slack forced-stderr log shows [REDACTED]" "[REDACTED]" "$(cat "${SANDBOX}/slack.log")"
  assert_eq "T-4 Slack left zero temp files in TMPDIR" "" "$(ls -A "${SANDBOX}/tmp" 2>/dev/null || true)"
}

scenario_t5_missing_or_null_quay_password() {
  begin_scenario "T-5: Missing or null QUAY_PASSWORD aborts non-zero with 0 helm calls"
  local mode
  for mode in missing_pw null_pw; do
    setup_ub_sandbox "t5_${mode}"
    write_quay_secret "${mode}" ""
    run_step2 "unused-pw" "false"
    assert_ne "T-5 (${mode}) exits non-zero" "0" "${STEP2_EXIT}"
    assert_eq "T-5 (${mode}) 0 helm calls" "0" "$(cat "${SANDBOX}/helm-calls")"
  done
}

scenario_t6_env_ordering_and_zero_inline_params() {
  begin_scenario "T-6: 0 envFrom, secretKeyRef strictly after value:, 0 inline \$(params., kubelet expansion blocked"
  local check_out=""
  if check_out=$(python3 - "${PIPELINE_FILE}" <<'PYEOF'
import re, sys, yaml

doc = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
spec = doc["spec"]
errs = []
needle = chr(36) + "(params."
for sec in ("tasks", "finally"):
    for t in spec.get(sec) or []:
        tname = t.get("name", "?")
        for s in ((t.get("taskSpec") or {}).get("steps") or []):
            sname = s.get("name", "?")
            if s.get("envFrom"):
                errs.append(f"{tname}/{sname} still uses envFrom")
            env = s.get("env") or []
            val_idx = [i for i, e in enumerate(env) if "value" in e]
            sec_idx = [i for i, e in enumerate(env) if e.get("valueFrom")]
            if val_idx and sec_idx and min(sec_idx) <= max(val_idx):
                errs.append(f"{tname}/{sname} secretKeyRef({min(sec_idx)}) before value({max(val_idx)})")
            if sec == "tasks" and needle in (s.get("script") or ""):
                errs.append(f"{tname}/{sname} contains inline {needle}*")
            env_map = {e.get("name"): e for e in env if isinstance(e, dict)}
            if (tname, sname) == ("update-bundle", "update-bundle"):
                sk = ((env_map.get("GITLAB_TOKEN") or {}).get("valueFrom") or {}).get("secretKeyRef") or {}
                if sk.get("name") != "hco-updater-gitlab-token" or sk.get("key") != "GITLAB_TOKEN":
                    errs.append(f"update-bundle/update-bundle GITLAB_TOKEN secretKeyRef mismatch: {sk}")
            elif (tname, sname) == ("update-bundle", "push-release-chart"):
                if sec_idx:
                    errs.append("update-bundle/push-release-chart must have 0 secretKeyRef entries")
                if "GITLAB_TOKEN" in env_map:
                    errs.append("update-bundle/push-release-chart must not define GITLAB_TOKEN")
            elif (tname, sname) == ("slack-webhook-notification", "send-notification"):
                sk = ((env_map.get("WEBHOOK_URL") or {}).get("valueFrom") or {}).get("secretKeyRef") or {}
                if sk.get("name") != "slack-cnv-ci-release" or sk.get("key") != "cnv-ci-release":
                    errs.append(f"slack/send-notification WEBHOOK_URL secretKeyRef mismatch: {sk}")
total_bytes = sum(len((s.get("script") or "").encode("utf-8")) for s in spec["tasks"][0]["taskSpec"]["steps"])
if total_bytes >= 65536:
    errs.append(f"combined task[0] script bytes {total_bytes} >= 65536")
if errs:
    print("; ".join(errs)); sys.exit(1)
print(f"all steps clean, packed={total_bytes}B")
PYEOF
  ); then
    pass "T-6 static envFrom / secretKeyRef ordering / zero inline params (${check_out})"
  else
    fail "T-6 ${check_out}"
  fi

  # Kubelet $(WEBHOOK_URL) expansion probe on Slack finally (must stay literal, not leak URL)
  setup_ub_sandbox "t6_kubelet"
  local wh_sec="whsec_kub_expand_99"
  local nul_f="${SANDBOX}/t6.nul"
  resolve_env_strict "slack_env" '$(WEBHOOK_URL)' "0.0.0-skeleton" "false" "" "https://hooks.slack.com/services/T1/B1/${wh_sec}" > "${nul_f}"
  local snap_val=""
  snap_val=$(bash -c 'while IFS= read -r -d "" e; do if [[ "${e%%=*}" == "SNAPSHOT" ]]; then printf "%s" "${e#*=}"; fi; done < "$1"' _ "${nul_f}")
  assert_eq "T-6 kubelet SNAPSHOT kept literal \$(WEBHOOK_URL)" '$(WEBHOOK_URL)' "${snap_val}"
  assert_not_contains "T-6 kubelet SNAPSHOT did not expand secret" "${wh_sec}" "${snap_val}"
}

scenario_t7_slack_curl_k_dash_and_status_preservation() {
  begin_scenario "T-7: Slack special-char webhook (\", \\, \\r\\n) via curl -K - -sS, zero argv leaks, real 403 & conn_fail 000"
  local wh_clean='https://hooks.slack.com/services/T1/B1/a"b\cd_t7'
  local wh_raw=$'https://hooks.slack.com/services/T1/B1/a"b\\cd_t7\r\n'
  local wh_marker='a"b\cd_t7'

  setup_ub_sandbox "t7_403"
  MOCK_CURL_MODE="http_403" MOCK_CURL_STDERR_URL="${wh_clean}" run_slack "${wh_raw}" "0"
  assert_eq "T-7 (403) exits 0 fail-safe" "0" "${SLACK_EXIT}"
  assert_contains "T-7 (403) logs HTTP 403 (not clobbered to 000)" "HTTP 403" "$(cat "${SANDBOX}/slack.log")"
  assert_eq "T-7 (403) zero URL leak in curl argv" "true" "$(no_secret_in_paths "${wh_marker}" "${SANDBOX}/curl-argv.log" && echo true || echo false)"
  assert_eq "T-7 (403) zero URL leak in jq argv" "true" "$(no_secret_in_paths "${wh_marker}" "${SANDBOX}/jq-argv.log" && echo true || echo false)"
  assert_eq "T-7 (403) zero URL leak in slack.log" "true" "$(no_secret_in_paths "${wh_marker}" "${SANDBOX}/slack.log" && echo true || echo false)"
  local decoded_url=""
  if [[ -s "${SANDBOX}/curl-stdin-cfg" ]]; then
    decoded_url="$("${REAL_JQ}" -Rr 'sub("^url = "; "") | fromjson' "${SANDBOX}/curl-stdin-cfg" 2>/dev/null || true)"
  fi
  assert_eq "T-7 (403) decoded curl -K - URL equals clean webhook" "${wh_clean}" "${decoded_url}"

  setup_ub_sandbox "t7_connfail"
  MOCK_CURL_MODE="conn_fail" MOCK_CURL_STDERR_URL="${wh_clean}" run_slack "${wh_raw}" "0"
  assert_eq "T-7 (conn_fail) exits 0 fail-safe" "0" "${SLACK_EXIT}"
  assert_contains "T-7 (conn_fail) logs HTTP 000" "HTTP 000" "$(cat "${SANDBOX}/slack.log")"
  assert_eq "T-7 (conn_fail) zero URL leak in slack.log" "true" "$(no_secret_in_paths "${wh_marker}" "${SANDBOX}/slack.log" && echo true || echo false)"

  # C1-5: invalid non-HTTPS webhook scheme fails safe with 0 curl invocations
  setup_ub_sandbox "t7_badscheme"
  rm -f "${SANDBOX}/curl-argv.log"
  run_slack "http://hooks.slack.com/services/T1/B1/badscheme" "0"
  assert_eq "T-7 (badscheme) exits 0 fail-safe" "0" "${SLACK_EXIT}"
  assert_contains "T-7 (badscheme) logs invalid scheme warning" "Invalid Slack webhook URL scheme" "$(cat "${SANDBOX}/slack.log")"
  assert_eq "T-7 (badscheme) 0 curl calls" "false" "$([[ -e "${SANDBOX}/curl-argv.log" ]] && echo true || echo false)"
}

extract_ub_artifacts
scenario_t1_happy_path_and_redact_return_zero
scenario_t2_http_403_push_failure_no_leak
scenario_t3_askpass_isolation_and_real_git_override
scenario_t4_debug_true_xtrace_and_cleanup
scenario_t5_missing_or_null_quay_password
scenario_t6_env_ordering_and_zero_inline_params
scenario_t7_slack_curl_k_dash_and_status_preservation

echo "--- ${PASS_COUNT} passed, ${FAIL_COUNT} failed ---"
[[ "${FAIL_COUNT}" -eq 0 ]]
