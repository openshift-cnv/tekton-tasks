#!/usr/bin/env bash
# tests/test_update_bundle_datadog_pin.sh
# @ai-rules:
# 1. [Constraint]: Self-contained offline 4-layer ATDD suite for VMER-2654 S3b; strictly <=100 lines.
# 2. [Pattern]: Verify fbc-post-release parity (U1), update-bundle Datadog contract & 0 debug params (U2), runtime meta/tags (U3), and docs/@ai-rules sync (U4).
# 3. [Gotcha]: Must pass bash -n, UTF-8 & LC_ALL=C locales, and shallow CI checkouts (read datadog task from REPO_ROOT).
set -euo pipefail

REPO_ROOT="${S3B_REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
EXP_SHA="919a7bdf747c382ac229df0ea7cf06b0fbb8ec55"; EXP_URL="https://github.com/openshift-cnv/tekton-tasks.git"
EXP_PATH="datadog/send-datadog-notification.yaml"; TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/s3b-ub-dd.XXXXXX")"
trap 'rm -rf "${TMP_DIR}"' EXIT
PASS_COUNT=0; FAIL_COUNT=0
pass() { printf 'ok - %s\n' "$1"; PASS_COUNT=$((PASS_COUNT + 1)); }
fail() { printf 'not ok - %s\n' "$1"; FAIL_COUNT=$((FAIL_COUNT + 1)); }

py_s3b() {
  python3 - "$1" "$REPO_ROOT" "$EXP_URL" "$EXP_PATH" "$EXP_SHA" "${TMP_DIR}/step.sh" <<'PY' 2>&1
import json, os, re, sys, yaml
mode, root, exp_url, exp_path, exp_sha, out_sh = sys.argv[1:]
read = lambda rel: open(os.path.join(root, rel), encoding="utf-8").read()
load = lambda rel: yaml.safe_load(read(rel))
if mode == "u1":
    dds = [t for t in (load("fbc/fbc-post-release.yaml").get("spec", {}).get("finally") or []) if t.get("name") == "notify-datadog"]
    assert len(dds) == 1 and dds[0].get("taskRef", {}).get("resolver") == "git", "missing git notify-datadog"
    rp = {x["name"]: x["value"] for x in dds[0]["taskRef"].get("params", [])}
    assert rp == {"url": exp_url, "pathInRepo": exp_path, "revision": exp_sha}, f"taskRef mismatch: {rp}"
elif mode in ("u2", "u3"):
    doc = load("pipelines/update-bundle.yaml")
    errs, spec = [], doc.get("spec") or {}
    fin = {t.get("name"): t for t in (spec.get("finally") or [])}
    dd, declared = fin.get("notify-datadog") or {}, {x.get("name") for x in (spec.get("params") or [])}
    rp = {x["name"]: x["value"] for x in ((dd.get("taskRef") or {}).get("params") or [])}
    pm = {x["name"]: str(x.get("value", "")) for x in (dd.get("params") or [])}
    if mode == "u3":
        if rp.get("revision") != exp_sha: raise SystemExit(f"SUT revision {rp.get('revision')!r} != {exp_sha!r}")
        open(out_sh, "w", encoding="utf-8").write(load(exp_path)["spec"]["steps"][0]["script"])
        tags = (pm.get("tags", "").replace("$(tasks.update-bundle.results.application)", "cnv-v4-21")
                .replace("$(tasks.update-bundle.results.bundle-version)", "4.21.8-rhel9.47")
                .replace("$(params.snapshot)", "v4-21-openshift-virtualization-tenant/snap-1"))
        print(f"{pm.get('pipeline-name', '')}\n{tags}"); raise SystemExit(0)
    if doc.get("kind") != "Pipeline" or (doc.get("metadata") or {}).get("name") != "update-bundle": errs.append("invalid Pipeline metadata")
    if not ((fin.get("slack-webhook-notification") or {}).get("taskSpec") or {}).get("steps"):
        errs.append("missing finally.slack-webhook-notification")
    used = set(re.findall(r"\$\(params\.([A-Za-z0-9_-]+)\)", json.dumps(dd)))
    if used - declared: errs.append(f"undeclared params: {sorted(used - declared)}")
    t_res = {(t.get("name"), r.get("name")) for t in (spec.get("tasks") or []) for r in ((t.get("taskSpec") or {}).get("results") or [])}
    bad_res = set(re.findall(r"\$\(tasks\.([A-Za-z0-9_-]+)\.results\.([A-Za-z0-9_-]+)", json.dumps(dd))) - t_res
    if bad_res: errs.append(f"undeclared task results: {sorted(bad_res)}")
    if dd.get("onError") != "continue" or dd.get("timeout") != "5m": errs.append(f"onError={dd.get('onError')!r} timeout={dd.get('timeout')!r}")
    if (dd.get("taskRef") or {}).get("resolver") != "git" or rp != {"url": exp_url, "pathInRepo": exp_path, "revision": exp_sha}:
        errs.append(f"taskRef revision={rp.get('revision')!r} != {exp_sha!r}")
    if "debug" in pm: errs.append("forbidden debug param on notify-datadog")
    req = {"pipeline-name": "update-bundle", "pipeline-status": "$(tasks.status)",
           "pipelinerun-name": "$(context.pipelineRun.name)", "namespace": "$(context.pipelineRun.namespace)"}
    if any(pm.get(k) != v for k, v in req.items()): errs.append(f"params mismatch: {pm}")
    if any(t not in pm.get("tags", "") for t in ("component:hco-bundle-registry", "hco_bundle_version:", "application:", "snapshot:")):
        errs.append(f"tags missing required keys: {pm.get('tags')!r}")
    if errs: raise SystemExit("; ".join(errs))
elif mode == "u4":
    errs, ub = [], read("pipelines/update-bundle.yaml").splitlines()
    if ub[:1] != ["# pipelines/update-bundle.yaml"] or not any(l.startswith("# @ai-rules:") for l in ub[:5]):
        errs.append("pipelines/update-bundle.yaml missing line-1 path or top-5 # @ai-rules:")
    docs = ("pipelines/update-bundle.yaml", "fbc/fbc-post-release.yaml", "README.md", "AGENTS.md", ".cursor/rules/030-update-bundle-pipeline.mdc")
    errs += [f"stale {b} in {r}" for r in docs for b in ("4570fc6", "update-bundle.yaml:885") if b in read(r)]
    errs += [f"{r} missing {s}" for r in ("AGENTS.md", ".cursor/rules/030-update-bundle-pipeline.mdc")
             for s in (exp_sha, "VMER-2555", "VMER-3076", "GIT_ASKPASS", "0 envFrom") if s not in read(r)]
    if errs: raise SystemExit("; ".join(errs))
PY
}

if out=$(py_s3b u1); then pass "U1 fbc/fbc-post-release.yaml finally.notify-datadog pins ${EXP_SHA}"; else fail "U1 ${out}"; fi
if out=$(py_s3b u2); then pass "U2 pipelines/update-bundle.yaml finally.notify-datadog contract (${EXP_SHA}, 0 debug params)"; else fail "U2 ${out}"; fi
if u3_out=$(py_s3b u3); then
  mapfile -t u3_lines <<< "${u3_out}"; u3_pipe="${u3_lines[0]:-}"; u3_tags="${u3_lines[1]:-}"
  mkdir -p "${TMP_DIR}/bin" "${TMP_DIR}/sa" "${TMP_DIR}/tmp"
  printf 'tok' > "${TMP_DIR}/sa/token"; printf 'ca' > "${TMP_DIR}/sa/ca.crt"
  printf '#!/usr/bin/env bash\n[[ " $* " == *" get pipelinerun "* ]] && printf "{}" || printf "{\\"items\\":[]}"\n' > "${TMP_DIR}/bin/kubectl"
  cat > "${TMP_DIR}/bin/curl" <<CEOF
#!/usr/bin/env bash
while [[ \$# -gt 0 ]]; do case "\$1" in -o) printf '{"status":"ok"}' > "\$2"; shift 2;; -d) printf '%s' "\$2" > "${TMP_DIR}/dd.json"; shift 2;; *) shift;; esac; done; printf 202
CEOF
  chmod +x "${TMP_DIR}/bin/kubectl" "${TMP_DIR}/bin/curl"
  t_bytes=0
  if PATH="${TMP_DIR}/bin:${PATH}" TMPDIR="${TMP_DIR}/tmp" KUBE_SA_DIR="${TMP_DIR}/sa" DD_API_KEY="mock_key" DD_SITE="datadoghq.eu" \
      PARAM_PIPELINE_NAME="${u3_pipe}" PARAM_PIPELINE_STATUS="Succeeded" PARAM_PIPELINERUN_NAME="ub-run-1" \
      PARAM_NAMESPACE="v4-21-openshift-virtualization-tenant" PARAM_TAGS="${u3_tags}" PARAM_DEBUG="false" \
      bash "${TMP_DIR}/step.sh" >"${TMP_DIR}/run.log" 2>&1 && [[ -s "${TMP_DIR}/dd.json" ]] && \
      jq -r '.text // ""' "${TMP_DIR}/dd.json" | awk '/^```json:build-status-meta$/{f=1;next}/^```$/{if(f)exit}f' > "${TMP_DIR}/meta.json" && \
      t_bytes=$(jq -r '.text // ""' "${TMP_DIR}/dd.json" | wc -c | tr -d ' ') && \
      jq -e --slurpfile m "${TMP_DIR}/meta.json" --argjson b "${t_bytes}" \
        '$b <= 3900 and $m[0].pipeline == "update-bundle" and $m[0].version == "v4.21" and $m[0].bundleId == "4.21.8-rhel9.47" and (.tags | index("bundle_id:4.21.8-47") != null)' \
        "${TMP_DIR}/dd.json" >/dev/null 2>&1; then
    pass "U3 runtime simulation emits pipeline=update-bundle, version=v4.21, bundleId=4.21.8-rhel9.47, bundle_id:4.21.8-47 (${t_bytes}B <= 3900B)"
  else fail "U3 runtime payload mismatch (bytes=${t_bytes})"; fi
else fail "U3 runtime simulation gated: ${u3_out}"; fi

if out=$(py_s3b u4); then pass "U4 @ai-rules header, zero stale 4570fc6/:885 refs, and VMER-3076/VMER-2555 anchors synced"; else fail "U4 ${out}"; fi
printf -- '--- %d passed, %d failed ---\n' "${PASS_COUNT}" "${FAIL_COUNT}"
[[ "${FAIL_COUNT}" -eq 0 ]]
