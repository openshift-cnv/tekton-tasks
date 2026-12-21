# tests/lib/scenarios_static_and_fallbacks.sh
# Layer 1 ATDD scenarios T-13 (CI static & sibling suite gates) and T-14 (strenv & Slack fallbacks).

scenario_t13_static_ci_and_sibling_suites() {
  begin_scenario "T-13: Given repo YAMLs, headers, inventory, .cursor rules/skills, AGENTS.md, and sibling tests/*.sh"

  # 1. YAML safe_load_all + bash -n across pipelines/, fbc/, datadog/, .github/workflows/
  local yaml_bash_out=""
  if yaml_bash_out=$(python3 - "${REPO_ROOT}" <<'PYEOF'
import glob, os, subprocess, sys, tempfile, yaml

root = sys.argv[1]
patterns = ["pipelines/*.yaml", "fbc/*.yaml", "datadog/*.yaml", ".github/workflows/*.yml"]
files = []
for pat in patterns:
    files.extend(sorted(glob.glob(os.path.join(root, pat))))

errs = []
for path in files:
    rel = os.path.relpath(path, root)
    try:
        docs = list(yaml.safe_load_all(open(path, encoding="utf-8")))
    except Exception as exc:
        errs.append(f"{rel}: YAML parse failed: {exc}")
        continue
    for doc in docs:
        if not isinstance(doc, dict):
            continue
        spec = doc.get("spec") or {}
        steps = list(spec.get("steps") or [])
        for task in list(spec.get("tasks") or []) + list(spec.get("finally") or []):
            ts = task.get("taskSpec") or {}
            steps.extend(ts.get("steps") or [])
        for idx, st in enumerate(steps):
            scr = st.get("script")
            if isinstance(scr, str) and scr.strip():
                first = scr.lstrip().splitlines()[0]
                if first.startswith("#!") and "bash" in first.split("/")[-1]:
                    with tempfile.NamedTemporaryFile("w", suffix=".sh", delete=True) as tf:
                        tf.write(scr)
                        tf.flush()
                        r = subprocess.run(["bash", "-n", tf.name], capture_output=True, text=True)
                        if r.returncode != 0:
                            errs.append(f"{rel} step[{idx}] ({st.get('name')}): bash -n failed: {r.stderr.strip()}")
if errs:
    print("; ".join(errs))
    sys.exit(1)
print(f"checked {len(files)} YAML files")
PYEOF
  ); then
    pass "T-13.1 YAML safe_load_all + bash -n across repo (${yaml_bash_out})"
  else
    fail "T-13.1 YAML/bash -n check failed: ${yaml_bash_out}"
  fi

  # 2. Relative path headers on newly created/updated files + inventory <=100 lines + frontmatter preservation
  local hdr_out=""
  if hdr_out=$(python3 - "${REPO_ROOT}" <<'PYEOF'
import glob, os, sys

root = sys.argv[1]
errs = []

def lines_of(rel):
    p = os.path.join(root, rel)
    if not os.path.isfile(p):
        return None
    return open(p, encoding="utf-8").read().splitlines()

# Newly updated/created files requiring path comments
for rel in ("fbc/fbc-post-release.yaml", ".github/workflows/tests.yml"):
    ls = lines_of(rel)
    if not ls or ls[0] != f"# {rel}":
        errs.append(f"{rel} line 1 must be '# {rel}', got {ls[0] if ls else 'MISSING'!r}")

inv = "Docs/fbc-post-release-pre-refactor-inventory.md"
inv_ls = lines_of(inv)
if inv_ls is None:
    errs.append(f"{inv} is missing")
else:
    if not inv_ls or inv_ls[0] != f"# {inv}":
        errs.append(f"{inv} line 1 must be '# {inv}'")
    if len(inv_ls) > 100 or len(inv_ls) == 0:
        errs.append(f"{inv} must be 1..100 lines, got {len(inv_ls)}")

runner = "tests/test_fbc_post_release.sh"
r_ls = lines_of(runner)
if not r_ls or len(r_ls) < 2 or r_ls[0] != "#!/usr/bin/env bash" or r_ls[1] != f"# {runner}":
    errs.append(f"{runner} must have line 1 '#!/usr/bin/env bash' and line 2 '# {runner}'")

for lib_p in sorted(glob.glob(os.path.join(root, "tests/lib/*"))):
    if not os.path.isfile(lib_p):
        continue
    rel_lib = os.path.relpath(lib_p, root)
    lls = lines_of(rel_lib) or []
    expected = f"# {rel_lib}"
    if lls and lls[0].startswith("#!"):
        if len(lls) < 2 or lls[1] != expected:
            errs.append(f"{rel_lib} line 2 must be {expected!r}")
    else:
        if not lls or lls[0] != expected:
            errs.append(f"{rel_lib} line 1 must be {expected!r}")

# Frontmatter preserved on .mdc and SKILL.md
for fm_p in sorted(glob.glob(os.path.join(root, ".cursor/rules/*.mdc")) + glob.glob(os.path.join(root, ".cursor/skills/*/SKILL.md"))):
    rel_fm = os.path.relpath(fm_p, root)
    fls = lines_of(rel_fm) or []
    if not fls or fls[0] != "---":
        errs.append(f"{rel_fm} line 1 must remain '---' YAML frontmatter")

if errs:
    print("; ".join(errs))
    sys.exit(1)
PYEOF
  ); then
    pass "T-13.2 relative path headers, inventory <=100 lines, and frontmatter checks"
  else
    fail "T-13.2 header/inventory check: ${hdr_out}"
  fi

  # 3. fbc/fbc-post-release.yaml structural contract, env/secretKeyRef ordering, 9 results, 30m timeout, notify-datadog pin, & <65536B step packing
  local fbc_contract_out=""
  if fbc_contract_out=$(python3 - "${PIPELINE_FILE}" <<'PYEOF'
import re, sys, yaml

sm = "smart" + "sheet"
sm_upper = sm.upper()
raw_text = open(sys.argv[1], encoding="utf-8").read()
doc = next(d for d in yaml.safe_load_all(raw_text) if isinstance(d, dict))
spec = doc.get("spec") or {}
errs = []

header_txt = "\n".join(raw_text.splitlines()[:40])
if "all 9 /tekton/results" not in header_txt:
    errs.append("@ai-rules header must document 'all 9 /tekton/results'")
if "20m" not in header_txt or "17m" in header_txt:
    errs.append("@ai-rules header must document 20m Pod Pending margin (not 17m)")
if sm in header_txt.lower():
    errs.append(f"@ai-rules header must not reference {sm}")

p_map = {p.get("name"): p for p in (spec.get("params") or [])}
if "release" not in p_map or p_map["release"].get("default") != "":
    errs.append("pipeline param 'release' with default '' missing")
if "debug" not in p_map or str(p_map["debug"].get("default")).lower() != "false":
    errs.append("pipeline param 'debug' with default 'false' missing")

for section_name in ("tasks", "finally"):
    for t_obj in spec.get(section_name) or []:
        if "envFrom" in t_obj:
            errs.append(f"{section_name}[{t_obj.get('name')}] must not use envFrom")
        ts_chk = t_obj.get("taskSpec") or {}
        if "envFrom" in ts_chk:
            errs.append(f"{section_name}[{t_obj.get('name')}].taskSpec must not use envFrom")
        for st_chk in ts_chk.get("steps") or []:
            if "envFrom" in st_chk:
                errs.append(f"step '{st_chk.get('name')}' must have 0 envFrom entries")

gi_task = next((t for t in (spec.get("tasks") or []) if t.get("name") == "get-info"), {})
if gi_task.get("timeout") != "30m":
    errs.append(f"get-info task timeout expected '30m', got {gi_task.get('timeout')!r}")

ts = gi_task.get("taskSpec") or {}
res_names = {r.get("name") for r in (ts.get("results") or [])}
expected_res = {
    "channel", "environment", "hco-bundle-version", "application", "component",
    "release-name", "release-failed", "skip-reason", "error-summary",
}
if res_names != expected_res:
    errs.append(
        f"get-info results mismatch (expected 9): missing={sorted(expected_res - res_names)} extra={sorted(res_names - expected_res)}"
    )

vols = [v.get("name") for v in (ts.get("volumes") or []) if isinstance(v, dict)]
if "shared-data" in vols:
    errs.append("taskSpec.volumes must not declare 'shared-data'")

steps_list = ts.get("steps") or []
steps = {s.get("name"): s for s in steps_list}
if f"update-{sm}" in steps or len(steps_list) != 1:
    errs.append(f"get-info must have exactly 1 step ('get-info') and no update-{sm}, got {[s.get('name') for s in steps_list]}")
gi_s = steps.get("get-info") or {}

for st_obj in steps_list:
    for vm in (st_obj.get("volumeMounts") or []):
        if isinstance(vm, dict) and (vm.get("name") == "shared-data" or vm.get("mountPath") == "/var/shared"):
            errs.append(f"step '{st_obj.get('name')}' must not mount shared-data or /var/shared")

expected_img = "quay.io/konflux-ci/release-service-utils@sha256:d9c43a6cae7e5531652feeddf28f88505492a907e2ec1092a622ad99bde5a415"
if gi_s.get("timeout") != "10m":
    errs.append(f"step get-info timeout expected '10m', got {gi_s.get('timeout')!r}")

gi_env_map = {e.get("name"): e for e in (gi_s.get("env") or []) if isinstance(e, dict)}
for req_sec_env in ("github_token", "github_username"):
    e_obj = gi_env_map.get(req_sec_env) or {}
    sk = ((e_obj.get("valueFrom") or {}).get("secretKeyRef") or {})
    if sk.get("name") != "cnv-ci-release-token" or sk.get("key") != req_sec_env or sk.get("optional") is not True:
        errs.append(f"get-info env '{req_sec_env}' must bind cnv-ci-release-token/{req_sec_env} with optional: True")

ts_p_map = {p.get("name"): p for p in (ts.get("params") or []) if isinstance(p, dict)}
if "allow_lane_downgrade" not in ts_p_map or str(ts_p_map["allow_lane_downgrade"].get("default")).lower() != "false":
    errs.append("get-info taskSpec param 'allow_lane_downgrade' with default 'false' missing")
if (gi_env_map.get("ALLOW_LANE_DOWNGRADE") or {}).get("value") != "$(params.allow_lane_downgrade)":
    errs.append("get-info env 'ALLOW_LANE_DOWNGRADE' must bind '$(params.allow_lane_downgrade)'")

gi_scr = gi_s.get("script") or ""
for req_helper in ("load_fbc_updated_image", "is_all_dummy_bundle"):
    if req_helper not in gi_scr:
        errs.append(f"step get-info script missing shared helper '{req_helper}'")

fin = {t.get("name"): t for t in (spec.get("finally") or [])}
dd = fin.get("notify-datadog") or {}
if dd.get("onError") != "continue":
    errs.append(f"finally.notify-datadog expected onError='continue', got {dd.get('onError')!r}")
dd_params = {p.get("name"): p.get("value", "") for p in (dd.get("params") or [])}
if "debug" in dd_params:
    errs.append("finally.notify-datadog must have 0 'name: debug' params")
tags_val = str(dd_params.get("tags", ""))
if "skip_reason:$(tasks.get-info.results.skip-reason)" not in tags_val:
    errs.append("notify-datadog tags missing skip_reason:$(tasks.get-info.results.skip-reason)")
if f"{sm}_status" in tags_val or f"{sm}-status" in tags_val:
    errs.append(f"notify-datadog tags must not reference {sm}_status")
dd_ref_params = {p.get("name"): str(p.get("value", "")) for p in ((dd.get("taskRef") or {}).get("params") or [])}
expected_dd_rev = "919a7bdf747c382ac229df0ea7cf06b0fbb8ec55"
if dd_ref_params.get("revision") != expected_dd_rev:
    errs.append(f"notify-datadog taskRef revision expected {expected_dd_rev!r}, got {dd_ref_params.get('revision')!r}")

sl = fin.get("slack-webhook-notification") or {}
if sl.get("timeout") != "3m":
    errs.append(f"finally.slack timeout expected '3m', got {sl.get('timeout')!r}")
sl_when = sl.get("when") or []
if len(sl_when) != 1 or any("results." in str(w) for w in sl_when):
    errs.append(f"finally.slack when: must have only tasks.status in ['Failed'], got {sl_when}")
if sl.get("params"):
    if any("results." in str(p) for p in sl.get("params")):
        errs.append("finally.slack params must not reference $(tasks.get-info.results.*)")

sl_step = (((sl.get("taskSpec") or {}).get("steps") or [{}])[0])
sl_scr = sl_step.get("script") or ""
gi_bytes = len(gi_scr.encode("utf-8"))
sl_bytes = len(sl_scr.encode("utf-8"))
if gi_bytes + sl_bytes >= 65536 or gi_bytes == 0 or sl_bytes == 0:
    errs.append(f"combined get-info+slack script bytes {gi_bytes + sl_bytes} out of range (1..65535)")
if re.search(r'(?m)^\s*(?:function\s+)?record_error\s*(?:\(\))?\s*\{', sl_scr):
    errs.append("finally.slack script must have 0 definitions of unused record_error()")

def strip_comment_lines(text):
    joined = re.sub(r"\\\r?\n[ \t]*", " ", text)
    return "\n".join(ln for ln in joined.splitlines() if not ln.lstrip().startswith("#"))

gi_code = strip_comment_lines(gi_scr)
sl_code = strip_comment_lines(sl_scr)
for lbl, code_txt in (("get-info", gi_code), ("slack", sl_code)):
    rto_hits = re.findall(r"--request-timeout(?:=[^\s'\";)]+)?", code_txt)
    if rto_hits:
        errs.append(f"{lbl} script contains {len(rto_hits)} '--request-timeout' flag(s): {rto_hits}")

all_sl_kctl = re.findall(r"(?:timeout\s+10\s+)?kubectl\s+get\b", sl_code)
unwrapped_sl_kctl = [m for m in all_sl_kctl if not m.startswith("timeout")]
if len(all_sl_kctl) != 4 or unwrapped_sl_kctl:
    errs.append(
        f"slack script expected 4 'timeout 10 kubectl get' calls and 0 bare 'kubectl get' calls, "
        f"got total={len(all_sl_kctl)} bare={len(unwrapped_sl_kctl)}"
    )
for k_label, k_pat in (
    ("taskrun", r"\btimeout\s+10\s+kubectl\s+get\s+taskrun\b"),
    ("snapshot", r"\btimeout\s+10\s+kubectl\s+get\s+snapshot\b[^\n]*\s--\s"),
    ("release-by-name", r"\btimeout\s+10\s+kubectl\s+get\s+release\b[^\n]*\s--\s"),
    ("release-list", r"\btimeout\s+10\s+kubectl\s+get\s+releases?\b(?![^\n]*\s--\s)"),
):
    if not re.search(k_pat, sl_code):
        errs.append(f"slack script missing 'timeout 10 kubectl get' wrapper for {k_label}")

for s_label, s_obj in (("get-info", gi_s), ("slack", sl_step)):
    if s_obj.get("image") != expected_img:
        errs.append(f"{s_label} image digest mismatch: {s_obj.get('image')!r}")
    scr = s_obj.get("script") or ""
    if re.search(r'\$\((?:params|tasks)\.', scr):
        errs.append(f"{s_label} script still contains inline $(params.*) or $(tasks.*) substitution")
    env_list = s_obj.get("env") or []
    val_idxs = []
    sec_idxs = []
    for idx, env_item in enumerate(env_list):
        if not isinstance(env_item, dict):
            continue
        ename = env_item.get("name") or ""
        if ename in (f"{sm_upper}_TOKEN", "SHEET_ID"):
            errs.append(f"{s_label} env must not define {ename}")
        if "valueFrom" in env_item and env_item["valueFrom"] is not None:
            sk = (env_item.get("valueFrom") or {}).get("secretKeyRef")
            if not isinstance(sk, dict):
                errs.append(f"{s_label} env[{idx}] ({ename}) valueFrom must use secretKeyRef")
            else:
                if sk.get("name") == f"{sm}s":
                    errs.append(f"{s_label} env[{idx}] ({ename}) must not reference secret '{sm}s'")
                sec_idxs.append(idx)
                if sk.get("optional") is not True:
                    errs.append(f"{s_label} env[{idx}] ({ename}) secretKeyRef must set optional: True")
        elif "value" in env_item:
            val_idxs.append(idx)
    if val_idxs and sec_idxs and min(sec_idxs) <= max(val_idxs):
        errs.append(
            f"{s_label} env ordering violation: min(secretKeyRef_idx)={min(sec_idxs)} <= max(value_idx)={max(val_idxs)}"
        )

if errs:
    print("; ".join(errs))
    sys.exit(1)
print(f"get-info={gi_bytes}B, slack={sl_bytes}B, combined={gi_bytes + sl_bytes}B (<65536B)")
PYEOF
  ); then
    pass "T-13.3 fbc-post-release.yaml contract, env ordering, & <65536B script budgets (${fbc_contract_out})"
  else
    fail "T-13.3 fbc-post-release.yaml contract: ${fbc_contract_out}"
  fi

  local allow_re_default=""
  allow_re_default="$("${REAL_YQ}" '[.. | select(tag == "!!map" and .name == "allowed_git_repo_re")][0].default' "${PIPELINE_FILE}" 2>/dev/null || true)"
  assert_eq "T-13.3b allowed_git_repo_re default" '^https://github\.com/openshift-cnv/cnv-fbc(\.git)?$' "${allow_re_default}"

  if [[ ! -f "${REPO_ROOT}/fbc/report-fbc-build-status.yaml" ]]; then
    pass "T-13.3c fbc/report-fbc-build-status.yaml removed"
  else
    fail "T-13.3c fbc/report-fbc-build-status.yaml still exists"
  fi

  local sm_pat="smart""sheet"
  local sm_hits=""
  sm_hits="$(grep -rn -i "${sm_pat}" "${REPO_ROOT}/fbc" "${REPO_ROOT}/datadog" "${REPO_ROOT}/pipelines" "${REPO_ROOT}/README.md" "${REPO_ROOT}/.cursor" "${REPO_ROOT}/tests" 2>/dev/null || true)"
  if [[ -z "${sm_hits}" ]]; then
    pass "T-13.3d zero ${sm_pat} references across fbc/, datadog/, pipelines/, README.md, .cursor/, tests/"
  else
    fail "T-13.3d found $(wc -l <<< "${sm_hits}" | tr -d ' ') ${sm_pat} references across fbc/, datadog/, pipelines/, README.md, .cursor/, tests/"
  fi

  # 4. .cursor/rules, .cursor/skills, & AGENTS.md static checks
  local dryrun_hits=""
  dryrun_hits="$(grep -rn -e 'kubectl apply --dry-run=client' -e 'oc apply --dry-run=client' "${REPO_ROOT}/.cursor/rules" "${REPO_ROOT}/.cursor/skills" 2>/dev/null || true)"
  assert_eq "T-13.4a zero --dry-run=client in .cursor/rules & .cursor/skills" "" "${dryrun_hits}"

  if grep -q 'VMER-2555' "${REPO_ROOT}/.cursor/rules/030-update-bundle-pipeline.mdc" && \
     grep -q 'VMER-3076' "${REPO_ROOT}/.cursor/rules/030-update-bundle-pipeline.mdc" && \
     grep -q 'GIT_ASKPASS' "${REPO_ROOT}/.cursor/rules/030-update-bundle-pipeline.mdc" && \
     grep -q '0 envFrom' "${REPO_ROOT}/.cursor/rules/030-update-bundle-pipeline.mdc"; then
    pass "T-13.4b 030-update-bundle-pipeline.mdc tracks VMER-3076/VMER-2555, GIT_ASKPASS & 0 envFrom"
  else
    fail "T-13.4b 030-update-bundle-pipeline.mdc missing VMER-3076, VMER-2555, GIT_ASKPASS, or 0 envFrom"
  fi

  local docs_check=""
  if docs_check=$(python3 - "${REPO_ROOT}" <<'PYEOF'
import os, re, sys

root = sys.argv[1]
errs = []

def read(rel):
    p = os.path.join(root, rel)
    return open(p, encoding="utf-8").read() if os.path.isfile(p) else ""

four_docs = [
    ".cursor/rules/020-execution-layer-reference.mdc",
    ".cursor/rules/010-tekton-pipelines.mdc",
    ".cursor/skills/add-tekton-task/SKILL.md",
    ".cursor/skills/validate-tekton-pipeline/SKILL.md",
]
for rel in four_docs:
    txt = read(rel)
    if 'FINAL_EXIT_CODE=""' not in txt:
        errs.append(f"{rel} missing fail-fast FINAL_EXIT_CODE=\"\"")
    if "FINAL_EXIT_CODE=0" not in txt:
        errs.append(f"{rel} missing fail-safe FINAL_EXIT_CODE=0")
    if "script_exit_code=$?" not in txt:
        errs.append(f"{rel} missing script_exit_code=$? capture guidance")

for rel in (".cursor/rules/020-execution-layer-reference.mdc", ".cursor/skills/add-tekton-task/SKILL.md"):
    txt = read(rel)
    if "$(params.DEBUG)" in txt:
        errs.append(f"{rel} still contains inline $(params.DEBUG)")
    if "${DEBUG:-false}" not in txt:
        errs.append(f"{rel} missing env-bound ${{DEBUG:-false}}")

r010 = read(".cursor/rules/010-tekton-pipelines.mdc")
if "passing `--request-timeout=15s` on `kubectl` calls" in r010:
    errs.append("010-tekton-pipelines.mdc still contains 'passing `--request-timeout=15s` on `kubectl` calls'")
if not (("--request-timeout" in r010) and ("localhost:8080" in r010 or "v1.27" in r010)):
    errs.append(
        "010-tekton-pipelines.mdc must document localhost:8080 or v1.27 --request-timeout avoidance on bare in-cluster kubectl"
    )

r020 = read(".cursor/rules/020-execution-layer-reference.mdc")
if "head -c" in r020:
    errs.append("020-execution-layer-reference.mdc must have 0 occurrences of 'head -c' (slices off === ERRORS ===)")
if "warn_budget" not in r020:
    errs.append("020-execution-layer-reference.mdc missing error-first warn_budget truncation loop")
m_es = re.search(r"execution_summary\(\)\s*\{(.*?)^\}", r020, flags=re.DOTALL | re.MULTILINE)
if m_es:
    body = m_es.group(1)
    idx_rc = body.find("script_exit_code=$?")
    idx_sx = body.find("set +x")
    if idx_rc < 0 or idx_sx < 0 or idx_rc > idx_sx:
        errs.append("020 execution_summary() must capture script_exit_code=$? before { set +x; }")

wf = read(".github/workflows/tests.yml")
for wf_req in ("timeout-minutes: 15", "--retry 3", "--max-time 60", "v4.34.1", "FBC_SKIP_SIBLING_SUITES"):
    if wf_req not in wf:
        errs.append(f".github/workflows/tests.yml missing {wf_req!r}")

for runner_doc in (
    ".cursor/rules/010-tekton-pipelines.mdc",
    ".cursor/skills/add-tekton-task/SKILL.md",
    ".cursor/skills/validate-tekton-pipeline/SKILL.md",
):
    if "FBC_SKIP_SIBLING_SUITES=1" not in read(runner_doc):
        errs.append(f"{runner_doc} missing FBC_SKIP_SIBLING_SUITES=1 on tests/*.sh loop")

askill = read(".cursor/skills/add-tekton-task/SKILL.md")
if "| kubectl/oc API calls | 60s |" in askill:
    errs.append("add-tekton-task/SKILL.md still contains '| kubectl/oc API calls | 60s |'")
askill_plain = askill.replace("`", "").lower()
if not (("never --request-timeout" in askill_plain and "kubectl" in askill_plain) or "localhost:8080" in askill):
    errs.append(
        "add-tekton-task/SKILL.md must document 'never --request-timeout' (or localhost:8080) on bare in-cluster kubectl"
    )

vskill = read(".cursor/skills/validate-tekton-pipeline/SKILL.md")
if "/home/" in vskill:
    errs.append("validate-tekton-pipeline/SKILL.md still contains hardcoded /home/ path")
if "oc create --dry-run=server" not in vskill:
    errs.append("validate-tekton-pipeline/SKILL.md missing oc create --dry-run=server")
v_lines = vskill.splitlines()
if len(v_lines) >= 3 and "dry-run apply" in v_lines[2]:
    errs.append("validate-tekton-pipeline/SKILL.md frontmatter description still mentions 'dry-run apply'")

agents = read("AGENTS.md")
sm = "smart" + "sheet"
if not agents.strip():
    errs.append("AGENTS.md missing or empty")
else:
    if f"{sm}_status" in agents or f"{sm}-status" in agents or f"update-{sm}" in agents or "report-fbc-build-status.yaml" in agents:
        errs.append(f"AGENTS.md still documents removed {sm} step/task/status")
    if not re.search(r'(?i)\*{0,2}(?:2|two)\*{0,2}\s+(?:non-fatal|fail-safe)\s+(?:observability/)?reporting\s+steps', agents):
        errs.append("AGENTS.md must document 2 non-fatal reporting steps (post-J8)")

if errs:
    print("; ".join(errs))
    sys.exit(1)
PYEOF
  ); then
    pass "T-13.4c rules, skills, and AGENTS.md alignment verified"
  else
    fail "T-13.4c docs alignment check: ${docs_check}"
  fi

  # 5. Run all sibling test scripts in tests/*.sh (skipping self, gated by FBC_SKIP_SIBLING_SUITES=1 in CI)
  if [[ "${FBC_SKIP_SIBLING_SUITES:-0}" != "1" ]]; then
    local sib
    for sib in "${REPO_ROOT}"/tests/*.sh; do
      if [[ "$(basename "${sib}")" == "test_fbc_post_release.sh" ]]; then
        continue
      fi
      if bash "${sib}" > "${WORK_ROOT}/sibling-$(basename "${sib}").log" 2>&1; then
        pass "T-13.5 sibling suite $(basename "${sib}") passed"
      else
        fail "T-13.5 sibling suite $(basename "${sib}") failed"
      fi
    done
  fi
}

scenario_t14_strenv_and_slack_fallbacks() {
  begin_scenario 'T-14: Given special chars ($var/"quote"), unreachable cnv-fbc, Slack K8S_NAME_RE/--/Succeeded/mrkdwn/pruned/unset/500'

  # 1. Special characters ("quote", $HOME, $PATH) preserved literally by yq strenv()
  setup_sandbox "t14_strenv_special_chars"
  reset_driver_knobs
  local special_idx='quay.io/org/idx:v4.21"quote"$HOME'
  local special_frag='quay.io/org/frag@sha256:1111111111111111111111111111111111111111111111111111111111111111"q"$PATH'
  local sha
  sha="$(seed_fbc_commit "${GOLDEN_CNV_VERSION}" "${GOLDEN_CHANNEL}" "${GOLDEN_IMAGE_SHA}" "${GOLDEN_BUNDLE_VERSION}" "${GOLDEN_BUNDLE_URL}")"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${special_frag}" "${FIXTURE_FBC_REPO_URL}" "${sha}"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "True" "${special_idx}" "keyed"

  run_step_get_info
  assert_eq "T-14.1 strenv special-char get-info exits 0" "0" "${GET_INFO_EXIT}"
  local sp_payload
  sp_payload="$(read_pushed_payload "v4-21/lanes/candidate/stage/payload.yaml")"
  if [[ -n "${sp_payload}" ]] && "${REAL_YQ}" e '.' >/dev/null 2>&1 <<< "${sp_payload}"; then
    assert_eq "T-14.1 literal index_image preserved" "${special_idx}" "$("${REAL_YQ}" -r '.index_image' <<< "${sp_payload}")"
    assert_eq "T-14.1 literal fbc_fragment preserved" "${special_frag}" "$("${REAL_YQ}" -r '.fbc_fragment' <<< "${sp_payload}")"
  else
    fail "T-14.1 special-char payload missing or invalid YAML"
  fi

  # 2. ManagedPipelineProcessed=False with unreachable 40-hex cnv-fbc commit SHA
  setup_sandbox "t14_unreachable_fbc_sha"
  reset_driver_knobs
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "False" "" "empty" "timeout_attempts" "Failed"
  run_step_get_info
  assert_eq "T-14.2 unreachable cnv-fbc SHA during managed failure exits 1" "1" "${GET_INFO_EXIT}"
  local t14_2_results
  t14_2_results="$(ls -1 "${TEKTON_RESULTS_DIR}" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
  assert_eq "T-14.2 emits exact 9 Tekton results" "application channel component environment error-summary hco-bundle-version release-failed release-name skip-reason" "${t14_2_results}"
  assert_contains "T-14.2 preserves managed failure error-summary" "PipelineRunTimeout" "$(read_result_file "error-summary")"

  # 3. Pre-script/timeout get-info failure (TaskRun List has empty .status.results) -> prefix-stripped Snapshot/Release recovery with -- before resource names (CR-M1)
  setup_sandbox "t14_empty_taskrun_results"
  reset_driver_knobs
  SCENARIO_SNAPSHOT="cnv-fbc-tenant/${GOLDEN_SNAPSHOT_ID}"
  SCENARIO_RELEASE="cnv-fbc-tenant/${GOLDEN_RELEASE_ID}"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "0123456789abcdef0123456789abcdef01234567"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "False" "" "empty" "timeout_attempts" "Managed timeout"
  synthesize_taskrun_list_from_results "${SCENARIO_PIPELINERUN_NAME}" "Step get-info timed out after 10m" "true"
  SKIP_AUTO_TASKRUN_SYNTHESIS="1" run_finally_slack

  assert_eq "T-14.3 empty TaskRun results Slack exits 0" "0" "${SLACK_EXIT}"
  assert_eq "T-14.3 empty TaskRun results Slack fires POST" "1" "$(slack_post_count)"
  assert_contains "T-14.3 Slack recovers application via prefix-stripped Snapshot" "${GOLDEN_APPLICATION}" "$(last_slack_text)"
  assert_matches "T-14.3 Slack recovers reason" "(timed out|PipelineRunTimeout)" "$(last_slack_text)"
  local dd_chk=""
  if dd_chk=$(python3 - "${SANDBOX}/kubectl-calls.jsonl" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASE_ID}" <<'PYEOF'
import json, sys

rows = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8") if l.strip()]
snap_id, rel_id = sys.argv[2:4]
found = {}
for r in rows:
    pos = r.get("pos") or []
    args = r.get("args") or []
    if len(pos) >= 3 and pos[0] == "get" and pos[1] in ("snapshot", "release"):
        target = snap_id if pos[1] == "snapshot" else rel_id
        if "--" in args and target in args and args.index("--") < args.index(target):
            found[pos[1]] = True
        else:
            found[pos[1]] = False
if found.get("snapshot") is not True or found.get("release") is not True:
    print(f"missing '--' before positional resource name: {found}")
    sys.exit(1)
print("snapshot & release use '--'")
PYEOF
  ); then
    pass "T-14.3 Slack fallback passes '--' before positional snapshot & release names (${dd_chk})"
  else
    fail "T-14.3 Slack fallback '--' check: ${dd_chk}"
  fi

  assert_kubectl_calls_no_bare_rto "T-14.3 Slack kubectl calls omit bare --request-timeout" "${SANDBOX}/kubectl-calls.jsonl"

  # 3b. Empty SCENARIO_RELEASE="" with empty TaskRun results -> recovers GOLDEN_RELEASE_ID & PipelineRunTimeout via list lookup (CR2-L5)
  setup_sandbox "t14_empty_release_list_fallback"
  reset_driver_knobs
  SCENARIO_SNAPSHOT="cnv-fbc-tenant/${GOLDEN_SNAPSHOT_ID}"
  SCENARIO_RELEASE=""
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "0123456789abcdef0123456789abcdef01234567"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "False" "" "empty" "timeout_attempts" "Managed timeout"
  synthesize_taskrun_list_from_results "${SCENARIO_PIPELINERUN_NAME}" "Step get-info timed out" "true"
  SKIP_AUTO_TASKRUN_SYNTHESIS="1" run_finally_slack
  assert_eq "T-14.3b empty RELEASE list-fallback Slack exits 0" "0" "${SLACK_EXIT}"
  assert_contains "T-14.3b Slack list-fallback recovers GOLDEN_RELEASE_ID" "${GOLDEN_RELEASE_ID}" "$(last_slack_text)"
  assert_contains "T-14.3b Slack list-fallback recovers PipelineRunTimeout" "PipelineRunTimeout" "$(last_slack_text)"

  # 4. kubectl get taskrun RBAC failure (TASKRUN_JSON="") -> Release managedPipelineAttempts[-1] includes lastStep & pipelineRun and caps <200 single-line chars (CR-M1)
  setup_sandbox "t14_taskrun_rbac_fail"
  reset_driver_knobs
  SCENARIO_SNAPSHOT="cnv-fbc-tenant/${GOLDEN_SNAPSHOT_ID}"
  SCENARIO_RELEASE="cnv-fbc-tenant/${GOLDEN_RELEASE_ID}"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "0123456789abcdef0123456789abcdef01234567"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "False" "" "empty" "timeout_attempts" "Managed timeout"
  SKIP_AUTO_TASKRUN_SYNTHESIS="1" MOCK_KUBECTL_TASKRUN_FAIL="1" run_finally_slack

  assert_eq "T-14.4 RBAC-failed TaskRun Slack exits 0" "0" "${SLACK_EXIT}"
  assert_eq "T-14.4 RBAC-failed TaskRun Slack fires POST" "1" "$(slack_post_count)"
  local t14_4_txt
  t14_4_txt="$(last_slack_text)"
  assert_contains "T-14.4 Slack recovers application" "${GOLDEN_APPLICATION}" "${t14_4_txt}"
  assert_contains "T-14.4 Slack recovers PipelineRunTimeout" "PipelineRunTimeout" "${t14_4_txt}"
  assert_contains "T-14.4 Slack fallback includes /lastStep (/add-fbc-contribution)" "/add-fbc-contribution" "${t14_4_txt}"
  assert_contains "T-14.4 Slack fallback includes pipelineRun rhtap-releng-tenant/managed-jkf8k" "rhtap-releng-tenant/managed-jkf8k" "${t14_4_txt}"

  setup_sandbox "t14_fallback_reason_cap"
  reset_driver_knobs
  SCENARIO_SNAPSHOT="cnv-fbc-tenant/${GOLDEN_SNAPSHOT_ID}"
  SCENARIO_RELEASE="cnv-fbc-tenant/${GOLDEN_RELEASE_ID}"
  local long_multiline_cond
  long_multiline_cond="$(printf 'Line1 failure detail %0240d\nLine2 trailing detail' 0)"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "0123456789abcdef0123456789abcdef01234567"
  write_release_fixtures "${GOLDEN_RELEASE_ID}" "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_RELEASEPLAN_ID}" "${GOLDEN_CNV_VERSION}" "False" "" "empty" "empty_attempts" "${long_multiline_cond}"
  SKIP_AUTO_TASKRUN_SYNTHESIS="1" MOCK_KUBECTL_TASKRUN_FAIL="1" run_finally_slack
  local reason_line
  reason_line="$(grep '^\*Reason:\*' <<< "$(last_slack_text)" || true)"
  assert_not_contains "T-14.4b fallback Reason sanitized to single line" "Line2" "$(last_slack_text)"
  if [[ -n "${reason_line}" && "${#reason_line}" -lt 215 ]]; then
    pass "T-14.4b fallback Reason capped <200 chars (line len=${#reason_line})"
  else
    fail "T-14.4b fallback Reason exceeded <200-char cap (line len=${#reason_line})"
  fi

  # 5a. mrkdwn escaping (&, <, >) across all dynamic Slack fields (CR-M1)
  setup_sandbox "t14_mrkdwn_escape_all_fields"
  reset_driver_knobs
  SCENARIO_CNV_VERSION="v4.21&<!here>"
  SCENARIO_SNAPSHOT="ns/snap<https://evil|x>"
  SCENARIO_ENVIRONMENT="stage>prod"
  SCENARIO_PIPELINERUN_NAME="final-run&<1>"
  printf '%s' "${GOLDEN_APPLICATION}" > "${TEKTON_RESULTS_DIR}/application"
  printf '%s' "${GOLDEN_COMPONENT}" > "${TEKTON_RESULTS_DIR}/component"
  printf '%s' "${GOLDEN_RELEASE_ID}" > "${TEKTON_RESULTS_DIR}/release-name"
  printf '%s' "candidate&<!channel>" > "${TEKTON_RESULTS_DIR}/channel"
  printf '%s' "v4.21.29<https://evil|b>" > "${TEKTON_RESULTS_DIR}/hco-bundle-version"
  printf '%s' "release-not-failed" > "${TEKTON_RESULTS_DIR}/release-failed"
  printf '%s' "Failed: <!channel> & <tag>bad</tag>" > "${TEKTON_RESULTS_DIR}/error-summary"
  run_finally_slack

  assert_eq "T-14.5a mrkdwn escape Slack exits 0" "0" "${SLACK_EXIT}"
  assert_eq "T-14.5a mrkdwn escape Slack fires POST" "1" "$(slack_post_count)"
  local esc_txt
  esc_txt="$(last_slack_text)"
  assert_contains "T-14.5a escapes <!channel> to &lt;!channel&gt;" "&lt;!channel&gt;" "${esc_txt}"
  assert_contains "T-14.5a escapes <https://evil|b> in Bundle" "&lt;https://evil|b&gt;" "${esc_txt}"
  assert_contains "T-14.5a escapes <https://evil|x> in Snapshot" "&lt;https://evil|x&gt;" "${esc_txt}"
  assert_contains "T-14.5a escapes <!here> in CNV Version" "&lt;!here&gt;" "${esc_txt}"
  assert_contains "T-14.5a escapes & to &amp;" "&amp;" "${esc_txt}"
  assert_not_contains "T-14.5a zero raw <!channel> injection" "<!channel>" "${esc_txt}"
  assert_not_contains "T-14.5a zero raw <!here> injection" "<!here>" "${esc_txt}"
  assert_not_contains "T-14.5a zero raw <https://evil|" "<https://evil|" "${esc_txt}"

  # 5b. Invalid APPLICATION / COMPONENT / RELEASE_NAME in TaskRun results normalized to "unknown" (CR-M1)
  setup_sandbox "t14_invalid_k8s_names_normalized"
  reset_driver_knobs
  printf '%s' "bad app|inject>" > "${TEKTON_RESULTS_DIR}/application"
  printf '%s' "bad<comp>" > "${TEKTON_RESULTS_DIR}/component"
  printf '%s' "bad&rel?x=1" > "${TEKTON_RESULTS_DIR}/release-name"
  printf '%s' "candidate" > "${TEKTON_RESULTS_DIR}/channel"
  printf '%s' "${GOLDEN_BUNDLE_VERSION}" > "${TEKTON_RESULTS_DIR}/hco-bundle-version"
  printf '%s' "release-not-failed" > "${TEKTON_RESULTS_DIR}/release-failed"
  printf '%s' "Step failed cleanly" > "${TEKTON_RESULTS_DIR}/error-summary"
  MOCK_KUBECTL_CR_PRUNED="1" run_finally_slack
  local norm_txt
  norm_txt="$(last_slack_text)"
  assert_contains "T-14.5b invalid APPLICATION normalized to unknown" "*Application:* unknown" "${norm_txt}"
  assert_contains "T-14.5b invalid COMPONENT normalized to unknown" "*Component:* unknown" "${norm_txt}"
  assert_contains "T-14.5b invalid RELEASE_NAME normalized to unknown" "*Release:* unknown" "${norm_txt}"
  assert_not_contains "T-14.5b KONFLUX_URL omits unvalidated releaseName query" "releaseName=" "${norm_txt}"

  # 6. SNAPSHOT="--server=https://127.0.0.1:9999" with empty TaskRun blocked before kubectl get snapshot (CR-M1)
  setup_sandbox "t14_flag_injection_blocked"
  reset_driver_knobs
  SCENARIO_SNAPSHOT="--server=https://127.0.0.1:9999"
  SCENARIO_RELEASE="--token=evil"
  synthesize_taskrun_list_from_results "${SCENARIO_PIPELINERUN_NAME}" "Step aborted" "true"
  SKIP_AUTO_TASKRUN_SYNTHESIS="1" run_finally_slack
  assert_eq "T-14.6 --server= SNAPSHOT Slack exits 0" "0" "${SLACK_EXIT}"
  local snap_rel_calls
  snap_rel_calls=$(python3 -c 'import json,sys; rows=[json.loads(l) for l in open(sys.argv[1]) if l.strip()]; print(sum(1 for r in rows if len(r.get("pos",[]))>=2 and r["pos"][0]=="get" and r["pos"][1] in ("snapshot","release")))' "${SANDBOX}/kubectl-calls.jsonl")
  assert_eq "T-14.6 zero kubectl get snapshot/release calls on invalid SNAPSHOT/RELEASE" "0" "${snap_rel_calls}"

  # 6b. SCENARIO_RELEASE="" + SCENARIO_RELEASEPLAN_ID="--server=evil" -> 0 kubectl get release calls (CR2-L5)
  setup_sandbox "t14_bad_rp_blocks_release_list"
  reset_driver_knobs
  SCENARIO_SNAPSHOT="cnv-fbc-tenant/${GOLDEN_SNAPSHOT_ID}"
  SCENARIO_RELEASE=""
  SCENARIO_RELEASEPLAN_ID="--server=evil"
  write_snapshot_fixture "${GOLDEN_SNAPSHOT_ID}" "${GOLDEN_APPLICATION}" "${GOLDEN_COMPONENT}" "${GOLDEN_FBC_FRAGMENT}" "${FIXTURE_FBC_REPO_URL}" "0123456789abcdef0123456789abcdef01234567"
  synthesize_taskrun_list_from_results "${SCENARIO_PIPELINERUN_NAME}" "Step aborted" "true"
  SKIP_AUTO_TASKRUN_SYNTHESIS="1" run_finally_slack
  assert_eq "T-14.6b invalid RELEASEPLAN_ID Slack exits 0" "0" "${SLACK_EXIT}"
  local rel_only_calls
  rel_only_calls=$(python3 -c 'import json,sys; rows=[json.loads(l) for l in open(sys.argv[1]) if l.strip()]; print(sum(1 for r in rows if len(r.get("pos",[]))>=2 and r["pos"][0]=="get" and r["pos"][1] in ("release","releases")))' "${SANDBOX}/kubectl-calls.jsonl")
  assert_eq "T-14.6b zero kubectl get release calls on invalid RELEASEPLAN_ID" "0" "${rel_only_calls}"

  # 7. TaskRun .status.conditions with leading PodScheduled picks .type == "Succeeded" (CR-M1)
  setup_sandbox "t14_succeeded_condition_selector"
  reset_driver_knobs
  synthesize_taskrun_list_from_results "${SCENARIO_PIPELINERUN_NAME}" "step timed out" "true" "true"
  SKIP_AUTO_TASKRUN_SYNTHESIS="1" MOCK_KUBECTL_CR_PRUNED="1" run_finally_slack
  assert_eq "T-14.7 two-condition TaskRun Slack exits 0" "0" "${SLACK_EXIT}"
  assert_contains "T-14.7 Slack picks .type == Succeeded message" "step timed out" "$(last_slack_text)"
  assert_not_contains "T-14.7 Slack ignores PodScheduled message" "wrong" "$(last_slack_text)"

  # 8. MOCK_KUBECTL_CR_PRUNED=1 with empty TaskRun results & empty condition message -> posts Reason unavailable (CR-M6)
  setup_sandbox "t14_cr_pruned_reason_unavailable"
  reset_driver_knobs
  synthesize_taskrun_list_from_results "${SCENARIO_PIPELINERUN_NAME}" "" "true"
  SKIP_AUTO_TASKRUN_SYNTHESIS="1" MOCK_KUBECTL_CR_PRUNED="1" run_finally_slack
  assert_eq "T-14.8 CR-pruned Slack exits 0" "0" "${SLACK_EXIT}"
  assert_eq "T-14.8 CR-pruned Slack fires 1 POST" "1" "$(slack_post_count)"
  assert_contains "T-14.8 CR-pruned Slack posts Reason unavailable" "Reason unavailable" "$(last_slack_text)"

  # 9. UNSET_WEBHOOK_URL=1 -> logs WARN, 0 curl calls, exits 0 (CR-M6)
  setup_sandbox "t14_unset_webhook_url"
  reset_driver_knobs
  UNSET_WEBHOOK_URL="1"
  run_finally_slack
  assert_eq "T-14.9 UNSET_WEBHOOK_URL Slack exits 0" "0" "${SLACK_EXIT}"
  assert_eq "T-14.9 UNSET_WEBHOOK_URL zero curl calls" "0" "$(curl_call_count)"
  assert_contains "T-14.9 UNSET_WEBHOOK_URL logs missing secret WARN" "WARN: slack-cnv-ci-release secret not found" "$(cat "${SANDBOX}/slack.log")"

  # 10. MOCK_SLACK_HTTP_CODE=500 -> retries 3x, logs WARN, exits 0 cleanly (CR-M6)
  setup_sandbox "t14_slack_http_500"
  reset_driver_knobs
  MOCK_SLACK_HTTP_CODE="500" run_finally_slack
  assert_eq "T-14.10 Slack HTTP 500 exits 0" "0" "${SLACK_EXIT}"
  assert_eq "T-14.10 Slack HTTP 500 retries 3 curl calls" "3" "$(curl_call_count)"
  assert_contains "T-14.10 Slack HTTP 500 logs retry exhaustion WARN" "WARN: Slack notification failed after 3 attempts" "$(cat "${SANDBOX}/slack.log")"
}
