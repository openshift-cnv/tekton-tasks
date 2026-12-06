# tests/lib/stubs.sh
# Layer 3 offline sandbox initialization and PATH stubs (kubectl, curl, git, yq).

REAL_GIT="$(command -v git)"
REAL_YQ="$(command -v yq)"

setup_sandbox() {
  local name="$1"
  SANDBOX="${WORK_ROOT}/${name}"
  rm -rf "${SANDBOX}"
  TEKTON_RESULTS_DIR="${SANDBOX}/results"
  SHARED_DIR="${SANDBOX}/shared"
  BARE_FBC_REPO="${SANDBOX}/fbc-remote.git"
  BARE_PAYLOAD_REPO="${SANDBOX}/payload-remote.git"
  mkdir -p "${SANDBOX}/bin" "${TEKTON_RESULTS_DIR}" "${SHARED_DIR}" "${SANDBOX}/home" "${SANDBOX}/tmp"

  "${REAL_GIT}" init -q --bare --initial-branch=main "${BARE_FBC_REPO}"
  "${REAL_GIT}" -C "${BARE_FBC_REPO}" config uploadpack.allowReachableSHA1InWant true
  "${REAL_GIT}" -C "${BARE_FBC_REPO}" config uploadpack.allowAnySHA1InWant true

  "${REAL_GIT}" init -q --bare --initial-branch=main "${BARE_PAYLOAD_REPO}"
  local init_work="${SANDBOX}/init-payload-work"
  "${REAL_GIT}" clone -q "file://${BARE_PAYLOAD_REPO}" "${init_work}" 2>/dev/null
  echo "# cnv-fbc-payloads-new" > "${init_work}/README.md"
  "${REAL_GIT}" -C "${init_work}" add README.md
  GIT_AUTHOR_DATE="2026-11-01T00:00:00Z" GIT_COMMITTER_DATE="2026-11-01T00:00:00Z" \
    "${REAL_GIT}" -C "${init_work}" -c user.name="init" -c user.email="init@redhat.com" \
    commit -q -m "Initial commit"
  "${REAL_GIT}" -C "${init_work}" push -q origin main
  rm -rf "${init_work}"

  GIT_CONFIG_GLOBAL="${SANDBOX}/gitconfig"
  export GIT_CONFIG_NOSYSTEM=1
  "${REAL_GIT}" config --file "${GIT_CONFIG_GLOBAL}" \
    "url.file://${BARE_PAYLOAD_REPO}.insteadOf" \
    "https://x-access-token@github.com/openshift-cnv/cnv-fbc-payloads-new.git"
  "${REAL_GIT}" config --file "${GIT_CONFIG_GLOBAL}" \
    "url.file://${BARE_PAYLOAD_REPO}.pushInsteadOf" \
    "https://x-access-token@github.com/openshift-cnv/cnv-fbc-payloads-new.git"
  "${REAL_GIT}" config --file "${GIT_CONFIG_GLOBAL}" \
    "url.file://${BARE_FBC_REPO}.insteadOf" \
    "${FIXTURE_FBC_REPO_URL}"

  echo "0" > "${SANDBOX}/git-push-attempts"
  echo "0" > "${SANDBOX}/git-fetch-payload-attempts"
  echo "0" > "${SANDBOX}/yq-payload-calls"
  : > "${SANDBOX}/git-ops.log"
  : > "${SANDBOX}/kubectl-calls.jsonl"
  : > "${SANDBOX}/curl-requests.jsonl"
  : > "${SANDBOX}/smartsheet-puts.jsonl"
  : > "${SANDBOX}/slack-posts.jsonl"

  write_default_smartsheet_fixtures
  install_kubectl_stub
  install_curl_stub
  install_git_wrapper
  install_yq_wrapper
}

install_kubectl_stub() {
  cat > "${SANDBOX}/bin/kubectl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

python3 - "${SANDBOX}" "$@" <<'PYEOF'
import json, os, sys, yaml

sandbox = sys.argv[1]
args = sys.argv[2:]

pos = []
out_fmt = "json"
seen_double_dash = False
flag_error = ""
req_timeout = None
has_server = False
logged_args = []
i = 0
while i < len(args):
    a = args[i]
    if a == "--":
        seen_double_dash = True
        logged_args.append("--")
        pos.extend(args[i + 1:])
        logged_args.extend(args[i + 1:])
        break
    if a in ("-n", "--namespace", "-l", "--selector"):
        logged_args.append(a)
        if i + 1 >= len(args) or not args[i + 1].strip():
            flag_error = f"error: flag {a} requires a non-empty value"
            i += 2
            continue
        logged_args.append(args[i + 1])
        i += 2
        continue
    if a.startswith(("--namespace=", "--selector=")):
        logged_args.append(a)
        if not a.split("=", 1)[1].strip():
            flag_error = f"error: flag {a.split('=', 1)[0]} requires a non-empty value"
        i += 1
        continue
    if a == "--request-timeout":
        logged_args.append(a)
        if i + 1 >= len(args) or not args[i + 1].strip() or args[i + 1] == "--":
            flag_error = "error: flag --request-timeout requires a non-empty value"
            if i + 1 < len(args) and args[i + 1] != "--":
                logged_args.append(args[i + 1])
                i += 2
            else:
                i += 1
            continue
        req_timeout = args[i + 1]
        logged_args.append(args[i + 1])
        i += 2
        continue
    if a.startswith("--request-timeout="):
        logged_args.append(a)
        val = a.split("=", 1)[1]
        if not val.strip():
            flag_error = "error: flag --request-timeout requires a non-empty value"
        else:
            req_timeout = val
        i += 1
        continue
    if a == "--server":
        logged_args.append(a)
        if i + 1 >= len(args) or not args[i + 1].strip() or args[i + 1] == "--":
            flag_error = "error: flag --server requires a non-empty value"
            if i + 1 < len(args) and args[i + 1] != "--":
                logged_args.append(args[i + 1])
                i += 2
            else:
                i += 1
            continue
        has_server = True
        logged_args.append(args[i + 1])
        i += 2
        continue
    if a.startswith("--server="):
        logged_args.append(a)
        val = a.split("=", 1)[1]
        if not val.strip():
            flag_error = "error: flag --server requires a non-empty value"
        else:
            has_server = True
        i += 1
        continue
    if a in ("--sort-by", "--certificate-authority", "--kubeconfig"):
        logged_args.extend(args[i:i + 2])
        i += 2
        continue
    if a.startswith(("--sort-by=", "--certificate-authority=", "--kubeconfig=")):
        logged_args.append(a)
        i += 1
        continue
    if a == "-o" and i + 1 < len(args):
        out_fmt = args[i + 1]
        logged_args.extend([a, args[i + 1]])
        i += 2
        continue
    if a.startswith("-o"):
        out_fmt = a[2:] or "json"
        logged_args.append(a)
        i += 1
        continue
    if a.startswith("--output="):
        out_fmt = a.split("=", 1)[1]
        logged_args.append(a)
        i += 1
        continue
    if a.startswith("--token"):
        logged_args.append("--token=[REDACTED]")
        i += 2 if a == "--token" else 1
        continue
    if a.startswith("-"):
        logged_args.append(a)
        i += 1
        continue
    pos.append(a)
    logged_args.append(a)
    i += 1

with open(os.path.join(sandbox, "kubectl-calls.jsonl"), "a", encoding="utf-8") as lf:
    lf.write(json.dumps({"pos": pos, "out_fmt": out_fmt, "seen_double_dash": seen_double_dash, "args": logged_args}) + "\n")

if flag_error:
    sys.stderr.write(flag_error + "\n")
    sys.exit(1)

if req_timeout is not None and req_timeout != "0" and not has_server:
    sys.stderr.write(
        f"E1206 11:36:15.217141      70 memcache.go:265] couldn't get current server API group list: "
        f'Get "http://localhost:8080/api?timeout={req_timeout}": dial tcp [::1]:8080: connect: connection refused\n'
    )
    sys.exit(1)

if os.environ.get("MOCK_KUBECTL_ALL_FAIL") == "1":
    sys.stderr.write("Error from server (Forbidden): RBAC denied\n")
    sys.exit(1)

cmd = pos[0] if len(pos) > 0 else ""
kind = (pos[1] if len(pos) > 1 else "").lower()
name = pos[2] if len(pos) > 2 else ""

if name and "/" in name:
    sys.stderr.write("error: there is no need to specify a resource type as a separate argument\n")
    sys.exit(1)

def emit(obj):
    if "yaml" in out_fmt:
        sys.stdout.write(yaml.safe_dump(obj, sort_keys=False))
    else:
        sys.stdout.write(json.dumps(obj))

if cmd == "get" and kind in ("snapshot", "snapshots"):
    snap_file = os.path.join(sandbox, "fixture-snapshot.json")
    if not os.path.isfile(snap_file) or os.environ.get("MOCK_KUBECTL_CR_PRUNED") == "1":
        sys.stderr.write(f'Error from server (NotFound): snapshots.appstudio.redhat.com "{name}" not found\n')
        sys.exit(1)
    snap = json.load(open(snap_file, encoding="utf-8"))
    if name and snap.get("metadata", {}).get("name") != name:
        sys.stderr.write(f'Error from server (NotFound): snapshots.appstudio.redhat.com "{name}" not found\n')
        sys.exit(1)
    emit(snap)
    sys.exit(0)

if cmd == "get" and kind in ("release", "releases"):
    rel_file = os.path.join(sandbox, "fixture-releases-list.json")
    if not os.path.isfile(rel_file) or os.environ.get("MOCK_KUBECTL_CR_PRUNED") == "1":
        sys.stderr.write("Error from server (NotFound): releases.appstudio.redhat.com not found\n")
        sys.exit(1)
    rel_list = json.load(open(rel_file, encoding="utf-8"))
    if not name:
        emit(rel_list)
        sys.exit(0)
    for item in rel_list.get("items", []):
        if item.get("metadata", {}).get("name") == name:
            emit(item)
            sys.exit(0)
    sys.stderr.write(f'Error from server (NotFound): releases.appstudio.redhat.com "{name}" not found\n')
    sys.exit(1)

if cmd == "get" and kind in ("taskrun", "taskruns", "tr"):
    if os.environ.get("MOCK_KUBECTL_TASKRUN_FAIL") == "1":
        sys.stderr.write("Error from server (Forbidden): taskruns.tekton.dev is forbidden\n")
        sys.exit(1)
    tr_file = os.path.join(sandbox, "fixture-taskruns.json")
    if not os.path.isfile(tr_file):
        emit({"apiVersion": "tekton.dev/v1", "kind": "List", "items": []})
        sys.exit(0)
    emit(json.load(open(tr_file, encoding="utf-8")))
    sys.exit(0)

sys.stderr.write(f"Mock kubectl: unsupported command: {pos}\n")
sys.exit(1)
PYEOF
EOF
  chmod +x "${SANDBOX}/bin/kubectl"
}

install_curl_stub() {
  cat > "${SANDBOX}/bin/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

python3 - "${SANDBOX}" "$@" <<'PYEOF'
import json, os, sys, time

sandbox = sys.argv[1]
args = sys.argv[2:]

method = ""
out_file = ""
write_fmt = ""
fail_flag = False
max_time = None
data_body = ""
has_data = False
has_bearer = False
auth_hdr = ""
url = ""

i = 0
while i < len(args):
    a = args[i]
    if a in ("-X", "--request") and i + 1 < len(args):
        method = args[i + 1].upper()
        i += 2
        continue
    if a.startswith("-X") and len(a) > 2:
        method = a[2:].upper()
        i += 1
        continue
    if a in ("-o", "--output") and i + 1 < len(args):
        out_file = args[i + 1]
        i += 2
        continue
    if a.startswith("-o") and len(a) > 2:
        out_file = a[2:]
        i += 1
        continue
    if a in ("-w", "--write-out") and i + 1 < len(args):
        write_fmt = args[i + 1]
        i += 2
        continue
    if a.startswith("-w") and len(a) > 2:
        write_fmt = a[2:]
        i += 1
        continue
    if a in ("--max-time", "-m") and i + 1 < len(args):
        max_time = float(args[i + 1])
        i += 2
        continue
    if a.startswith("--max-time="):
        max_time = float(a.split("=", 1)[1])
        i += 1
        continue
    if a in ("--connect-timeout", "--retry") and i + 1 < len(args):
        i += 2
        continue
    if a.startswith(("--connect-timeout=", "--retry=")):
        i += 1
        continue
    if a in ("-H", "--header") and i + 1 < len(args):
        hdr = args[i + 1]
        if hdr.lower().startswith("authorization:"):
            auth_hdr = hdr
            val_part = hdr.split(":", 1)[1].strip()
            if val_part.lower().startswith("bearer "):
                tok_part = val_part[7:].strip()
                if len(tok_part) > 0:
                    has_bearer = True
        i += 2
        continue
    if a in ("-d", "--data", "--data-raw", "--data-binary") and i + 1 < len(args):
        raw_d = args[i + 1]
        data_body = open(raw_d[1:], encoding="utf-8").read() if raw_d.startswith("@") else raw_d
        has_data = True
        i += 2
        continue
    if a.startswith(("--data=", "--data-raw=", "--data-binary=")):
        raw_d = a.split("=", 1)[1]
        data_body = open(raw_d[1:], encoding="utf-8").read() if raw_d.startswith("@") else raw_d
        has_data = True
        i += 1
        continue
    if a.startswith("-") and not a.startswith("--"):
        if "f" in a[1:]:
            fail_flag = True
        i += 1
        continue
    if a == "--fail":
        fail_flag = True
        i += 1
        continue
    if a.startswith("--"):
        i += 1
        continue
    if a.startswith(("http://", "https://")):
        url = a
    i += 1

if not method:
    method = "POST" if has_data else "GET"

if "/sheets/" in url and url.endswith("/columns"):
    ep = "smartsheet_columns"
    delay = float(os.environ.get("MOCK_CURL_DELAY_COLUMNS", os.environ.get("MOCK_CURL_DELAY", "0")))
    status = int(os.environ.get("MOCK_SMARTSHEET_COLUMNS_CODE", os.environ.get("MOCK_SMARTSHEET_HTTP_CODE", "200")))
elif "/sheets/" in url and url.endswith("/rows") and method == "PUT":
    ep = "smartsheet_put"
    delay = float(os.environ.get("MOCK_CURL_DELAY_PUT", os.environ.get("MOCK_CURL_DELAY", "0")))
    status = int(os.environ.get("MOCK_SMARTSHEET_PUT_CODE", os.environ.get("MOCK_SMARTSHEET_HTTP_CODE", "200")))
elif "/sheets/" in url:
    ep = "smartsheet_sheet"
    delay = float(os.environ.get("MOCK_CURL_DELAY_SHEET", os.environ.get("MOCK_CURL_DELAY", "0")))
    status = int(os.environ.get("MOCK_SMARTSHEET_SHEET_CODE", os.environ.get("MOCK_SMARTSHEET_HTTP_CODE", "200")))
else:
    ep = "slack_webhook"
    delay = float(os.environ.get("MOCK_CURL_DELAY_SLACK", os.environ.get("MOCK_CURL_DELAY", "0")))
    status = int(os.environ.get("MOCK_SLACK_HTTP_CODE", "200"))

def write_fmt_out(code_str):
    if write_fmt:
        rendered = write_fmt.replace("\\n", "\n").replace("%{http_code}", code_str)
        sys.stdout.write(rendered)

req_log = os.path.join(sandbox, "curl-requests.jsonl")

if max_time is not None and (max_time <= 0 or delay > max_time):
    if max_time > 0:
        time.sleep(max_time)
    with open(req_log, "a", encoding="utf-8") as lf:
        lf.write(json.dumps({"endpoint": ep, "method": method, "max_time": max_time, "exit_code": 28, "has_bearer": has_bearer}) + "\n")
    write_fmt_out("000")
    sys.stderr.write(f"curl: (28) Operation timed out after {int(max(max_time, 0)*1000)} milliseconds\n")
    sys.exit(28)

if delay > 0:
    time.sleep(delay)

if ep.startswith("smartsheet_") and os.environ.get("MOCK_CURL_STDERR_LEAK_PROBE") == "1":
    with open(req_log, "a", encoding="utf-8") as lf:
        lf.write(json.dumps({"endpoint": ep, "method": method, "max_time": max_time, "exit_code": 22, "has_bearer": has_bearer}) + "\n")
    write_fmt_out("000")
    sys.stderr.write(f"curl: (22) URL {url} rejected header {auth_hdr}\n")
    sys.exit(22)

if ep.startswith("smartsheet_") and not has_bearer:
    status = 401

if ep == "smartsheet_columns":
    if "MOCK_SMARTSHEET_COLUMNS_RAW_BODY" in os.environ:
        resp_body = os.environ["MOCK_SMARTSHEET_COLUMNS_RAW_BODY"]
    elif 200 <= status < 300:
        resp_body = open(os.path.join(sandbox, "fixture-smartsheet-columns.json"), encoding="utf-8").read()
    else:
        resp_body = json.dumps({"errorCode": status, "message": "mock columns error"})
elif ep == "smartsheet_sheet":
    if 200 <= status < 300:
        resp_body = open(os.path.join(sandbox, "fixture-smartsheet-sheet.json"), encoding="utf-8").read()
    else:
        resp_body = json.dumps({"errorCode": status, "message": "mock sheet error"})
elif ep == "smartsheet_put":
    if 200 <= status < 300:
        with open(os.path.join(sandbox, "smartsheet-puts.jsonl"), "a", encoding="utf-8") as pf:
            pf.write(data_body.strip() + "\n")
        resp_body = '{"message":"SUCCESS","resultCode":0}'
    else:
        resp_body = json.dumps({"errorCode": status, "message": "mock put error"})
else:
    if 200 <= status < 300:
        with open(os.path.join(sandbox, "slack-posts.jsonl"), "a", encoding="utf-8") as sf:
            sf.write(data_body.strip() + "\n")
        resp_body = "ok"
    else:
        resp_body = "mock slack error"

with open(req_log, "a", encoding="utf-8") as lf:
    lf.write(json.dumps({"endpoint": ep, "method": method, "max_time": max_time, "status": status, "exit_code": 0, "has_bearer": has_bearer}) + "\n")

if not (fail_flag and status >= 400):
    if out_file:
        if out_file != "/dev/null":
            with open(out_file, "w", encoding="utf-8") as of:
                of.write(resp_body)
    else:
        sys.stdout.write(resp_body)

write_fmt_out(f"{status:03d}")

if fail_flag and status >= 400:
    sys.stderr.write(f"curl: (22) The requested URL returned error: {status}\n")
    sys.exit(22)
PYEOF
EOF
  chmod +x "${SANDBOX}/bin/curl"
}

install_git_wrapper() {
  cat > "${SANDBOX}/bin/git" <<EOF
#!/usr/bin/env bash
set -euo pipefail

REAL_GIT="${REAL_GIT}"
subcmd=""
for a in "\$@"; do
  if [[ "\$a" == -* ]]; then
    continue
  fi
  subcmd="\$a"
  break
done

# Enforce 100% offline sandbox safety on remote URL arguments
for a in "\$@"; do
  if [[ "\$a" =~ ^(https?|git|ssh):// ]]; then
    case "\$a" in
      "https://x-access-token@github.com/openshift-cnv/cnv-fbc-payloads-new.git"|\
      "https://github.com/openshift-cnv/cnv-fbc.git")
        ;;
      *)
        echo "offline-blocked:\${subcmd}" >> "\${SANDBOX}/git-ops.log"
        echo "fatal: remote URL blocked by offline test sandbox" >&2
        exit 128
        ;;
    esac
  fi
done

target_repo="local"
for a in "\$@"; do
  if [[ "\$a" == *"cnv-fbc-payloads-new"* ]]; then
    target_repo="payload"
  elif [[ "\$a" == *"cnv-fbc"* ]]; then
    target_repo="fbc"
  fi
done
if [[ "\${target_repo}" == "local" && -f ".git/config" ]]; then
  if grep -q "cnv-fbc-payloads-new" .git/config 2>/dev/null; then
    target_repo="payload"
  elif grep -q "cnv-fbc" .git/config 2>/dev/null; then
    target_repo="fbc"
  fi
fi
echo "\${subcmd}:\${target_repo}" >> "\${SANDBOX}/git-ops.log"

verify_askpass_contract() {
  if [[ "\${GIT_WRAPPER_MODE:-}" == "verify_askpass" && "\${target_repo}" == "payload" ]]; then
    local verified="false" term_zero="false" mode_700="false" ap_path="\${GIT_ASKPASS:-}"
    if [[ "\${GIT_TERMINAL_PROMPT:-}" == "0" ]]; then
      term_zero="true"
    fi
    if [[ -n "\${ap_path}" && -f "\${ap_path}" && -x "\${ap_path}" ]]; then
      if [[ "\$(stat -c '%a' "\${ap_path}")" == "700" ]]; then
        mode_700="true"
      fi
      local tok_out=""
      tok_out="\$("\${ap_path}" "Password for 'https://x-access-token@github.com':" 2>/dev/null || true)"
      if [[ -n "\${EXPECTED_GITHUB_TOKEN:-}" && "\${tok_out}" == "\${EXPECTED_GITHUB_TOKEN}" ]]; then
        verified="true"
      fi
    fi
    jq -n \
      --argjson v "\${verified}" \
      --argjson tz "\${term_zero}" \
      --argjson m7 "\${mode_700}" \
      --arg p "\${ap_path}" \
      '{askpass_verified: \$v, terminal_prompt_zero: \$tz, mode_700: \$m7, askpass_path: \$p}' \
      > "\${SANDBOX}/askpass-check.json"
  fi
}

if [[ "\${subcmd}" == "clone" ]]; then
  verify_askpass_contract
  "\${REAL_GIT}" "\$@"
  if [[ -f "cnv-fbc-payloads-new/.git/config" ]]; then
    cp "cnv-fbc-payloads-new/.git/config" "\${SANDBOX}/captured-git-config"
  fi
  exit 0
fi

if [[ "\${subcmd}" == "fetch" && "\${target_repo}" == "payload" ]]; then
  fcnt=\$(cat "\${SANDBOX}/git-fetch-payload-attempts" 2>/dev/null || echo 0)
  fcnt=\$((fcnt + 1))
  echo "\${fcnt}" > "\${SANDBOX}/git-fetch-payload-attempts"
  if [[ "\${GIT_WRAPPER_MODE:-}" == "race_and_transient_fetch_fail" && "\${fcnt}" -eq 1 ]]; then
    echo "fatal: unable to access origin: simulated transient fetch failure #1" >&2
    exit 128
  fi
  if [[ "\${GIT_WRAPPER_MODE:-}" == "race_once_then_all_fetch_fail" ]]; then
    echo "fatal: unable to access origin: simulated persistent fetch failure #\${fcnt}" >&2
    exit 128
  fi
  exec "\${REAL_GIT}" "\$@"
fi

if [[ "\${subcmd}" == "push" ]]; then
  if [[ -f ".git/config" ]]; then
    cp ".git/config" "\${SANDBOX}/captured-git-config"
  fi
  push_remote="origin"
  seen_push="false"
  for a in "\$@"; do
    if [[ "\$a" == -* ]]; then
      continue
    fi
    if [[ "\${seen_push}" == "false" && "\$a" == "push" ]]; then
      seen_push="true"
      continue
    fi
    if [[ "\${seen_push}" == "true" ]]; then
      push_remote="\$a"
      break
    fi
  done
  resolved_push_url="\$("\${REAL_GIT}" remote get-url --push "\${push_remote}" 2>/dev/null || echo "\${push_remote}")"
  if [[ "\${resolved_push_url}" != file://* ]]; then
    echo "offline-blocked:push-non-file:\${resolved_push_url}" >> "\${SANDBOX}/git-ops.log"
    echo "fatal: git push target '\${resolved_push_url}' did not resolve to a local file:// repository" >&2
    exit 128
  fi
  verify_askpass_contract
  cnt=\$(cat "\${SANDBOX}/git-push-attempts" 2>/dev/null || echo 0)
  cnt=\$((cnt + 1))
  echo "\${cnt}" > "\${SANDBOX}/git-push-attempts"

  case "\${GIT_WRAPPER_MODE:-normal}" in
    race_once|race_and_transient_fetch_fail|race_once_then_all_fetch_fail)
      if [[ "\${cnt}" -eq 1 ]]; then
        race_dir="\${SANDBOX}/race-side-clone"
        rm -rf "\${race_dir}"
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "\${REAL_GIT}" clone -q "file://\${BARE_PAYLOAD_REPO}" "\${race_dir}"
        mkdir -p "\${race_dir}/other-version"
        echo "competing push \$(date +%s)" > "\${race_dir}/other-version/README.md"
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "\${REAL_GIT}" -C "\${race_dir}" add other-version/README.md
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "\${REAL_GIT}" -C "\${race_dir}" -c user.name="racer" -c user.email="racer@redhat.com" \
          commit -q -m "Competing concurrent payload commit"
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "\${REAL_GIT}" -C "\${race_dir}" push -q origin main
      fi
      exec "\${REAL_GIT}" "\$@"
      ;;
    race_same_lane)
      if [[ "\${cnt}" -eq 1 ]]; then
        race_dir="\${SANDBOX}/race-same-lane-clone"
        rm -rf "\${race_dir}"
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "\${REAL_GIT}" clone -q "file://\${BARE_PAYLOAD_REPO}" "\${race_dir}"
        lane_rel="\${RACE_LANE_PATH:-v4-21/lanes/candidate/stage/payload.yaml}"
        remote_ver="\${RACE_REMOTE_BUNDLE_VERSION:-v4.21.30.rhel9-1}"
        mkdir -p "\$(dirname "\${race_dir}/\${lane_rel}")"
        cat > "\${race_dir}/\${lane_rel}" <<RACEEOF
index_image: quay.io/redhat-pending/openshift----redhat-operator-index:v4.21
snapshot_id: competing-snapshot
from_index: registry-proxy.engineering.redhat.com/rh-osbs/iib-pub-pending:v4.21
fbc_fragment: quay.io/redhat-user-workloads/cnv-fbc-tenant/cnv-fbc-v4-21/cnv-fbc-v4-21@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
channel: candidate
hco_bundle_registry_by_sha: registry.redhat.io/container-native-virtualization/hco-bundle-registry-rhel9@sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd
hco_bundle_registry_by_tag: registry.redhat.io/container-native-virtualization/hco-bundle-registry-rhel9:\${remote_ver}
hco_bundle_version: \${remote_ver}
hco_bundle_url: https://quay.io/redhat-user-workloads/cnv-fbc-tenant/hco-bundle-registry-v4-21:\${remote_ver}
minorVersion: \${remote_ver%%-*}
rhelVersion: rhel9
version: v4-21
releasePlan: stage
freightName: competing-snapshot
freightID: null
prNumber: null
firstRelease: false
RACEEOF
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "\${REAL_GIT}" -C "\${race_dir}" add "\${lane_rel}"
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "\${REAL_GIT}" -C "\${race_dir}" -c user.name="racer" -c user.email="racer@redhat.com" \
          commit -q -m "Competing same-lane payload \${remote_ver}"
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "\${REAL_GIT}" -C "\${race_dir}" push -q origin main
      fi
      exec "\${REAL_GIT}" "\$@"
      ;;
    always_reject)
      echo "error: failed to push some refs to 'origin' (simulated rejection #\${cnt})" >&2
      exit 1
      ;;
    low_headroom)
      if [[ "\${cnt}" -eq 1 ]]; then
        sleep 12
      fi
      echo "error: failed to push some refs to 'origin' (simulated slow rejection #\${cnt})" >&2
      exit 1
      ;;
    *)
      exec "\${REAL_GIT}" "\$@"
      ;;
  esac
fi

exec "\${REAL_GIT}" "\$@"
EOF
  chmod +x "${SANDBOX}/bin/git"
}

install_yq_wrapper() {
  cat > "${SANDBOX}/bin/yq" <<EOF
#!/usr/bin/env bash
set -euo pipefail

if [[ -n "\${YQ_FAIL_ON_PAYLOAD_CALL:-}" ]]; then
  for a in "\$@"; do
    if [[ "\$a" == *"payload.yaml" ]]; then
      c=\$(cat "\${SANDBOX}/yq-payload-calls" 2>/dev/null || echo 0)
      c=\$((c + 1))
      echo "\${c}" > "\${SANDBOX}/yq-payload-calls"
      if [[ "\${c}" -eq "\${YQ_FAIL_ON_PAYLOAD_CALL}" ]]; then
        echo "Error: simulated yq failure on payload.yaml call #\${c}" >&2
        exit 1
      fi
      break
    fi
  done
fi

exec "${REAL_YQ}" "\$@"
EOF
  chmod +x "${SANDBOX}/bin/yq"
}
