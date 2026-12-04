---
name: validate-tekton-pipeline
description: Validates Tekton pipeline and task YAML for syntax errors, bash script correctness, and server-side PipelineRun schema compliance. Use when editing pipelines, adding tasks, modifying scripts, or before committing.
---

# Validate Tekton Pipeline

## When to Use

- After editing any `pipelines/**/*.yaml`, `fbc/**/*.yaml`, or `datadog/**/*.yaml` file
- After modifying embedded bash scripts in `script:` blocks
- Before committing or opening a pull request

## Quick Validation

Run all offline checks from the repository root:

### 1. YAML Syntax & Embedded Bash Script Check

```bash
cd "$(git rev-parse --show-toplevel)"
python3 - <<'PYEOF'
import glob, subprocess, sys, tempfile, yaml

files = sorted(
    glob.glob("pipelines/*.yaml")
    + glob.glob("fbc/*.yaml")
    + glob.glob("datadog/*.yaml")
    + glob.glob(".github/workflows/*.yml")
)
for path in files:
    with open(path, encoding="utf-8") as f:
        docs = list(yaml.safe_load_all(f))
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
                        subprocess.run(["bash", "-n", tf.name], check=True)
print(f"Validated {len(files)} YAML files and all embedded bash scripts")
PYEOF
```

### 2. Offline Test Suites

```bash
cd "$(git rev-parse --show-toplevel)"
for test_script in tests/*.sh; do
  bash -n "${test_script}"
  FBC_SKIP_SIBLING_SUITES=1 bash "${test_script}"
done
```

### 3. Server-Side Webhook Dry-Run & Canary Probe

Validate Tekton `v1` admission webhooks against the target cluster by wrapping the pipeline `spec` inside a `PipelineRun` (`spec.pipelineSpec` + `spec.taskRunTemplate.serviceAccountName`) and running `oc create --dry-run=server`:

```bash
yq -n '
  .apiVersion = "tekton.dev/v1" |
  .kind = "PipelineRun" |
  .metadata.generateName = "dryrun-validate-" |
  .metadata.namespace = "cnv-fbc-tenant" |
  .spec.taskRunTemplate.serviceAccountName = "cnv-fbc-postrelease" |
  .spec.pipelineSpec = load("fbc/fbc-post-release.yaml").spec |
  .spec.params = [
    {"name": "snapshot", "value": "cnv-fbc-tenant/example-snap"},
    {"name": "cnv_version", "value": "v4.21"},
    {"name": "releaseplan_id", "value": "cnv-fbc-v4-21-index-releaseplan-stage"},
    {"name": "environment", "value": "stage"}
  ]
' | oc create --dry-run=server -n cnv-fbc-tenant -f -
```

Follow server-side schema verification with a safe-to-fail feature-branch canary `PipelineRun` before merging into active release branches.

## Execution Layer Checks

For steps using the Resilient Execution Layer (`.cursor/rules/020-execution-layer-reference.mdc`), verify:

1. **Explicit exit mode**: Standard fail-fast steps initialize `FINAL_EXIT_CODE=""` (setting `FINAL_EXIT_CODE=0` only at clean completion); fail-safe `FINAL_EXIT_CODE=0` is used only in the four designated non-fatal reporting steps (`fbc/fbc-post-release.yaml` `update-smartsheet` and `finally.slack-webhook-notification`, `fbc/report-fbc-build-status.yaml`, `datadog/send-datadog-notification.yaml`).
2. **Non-masking `$?` capture**: `execution_summary()` captures `local script_exit_code=$?` (and `on_err()` captures `local rc=$?`) on line 1 **before** `{ set +x; } 2>/dev/null`.
3. **Environment-bound parameters & secrets**: Bind parameters (`DEBUG`) via container `env:`, place all `optional: true` `secretKeyRef` entries strictly after `value:` entries, and check `if [[ "${DEBUG:-false}" == "true" ]]; then set -x; fi`.
4. **Credential-free `CMD: $cmd` & quoted redaction**: Pass secrets via exported `GIT_ASKPASS` (`chmod 700`) or environment variables inside single-quoted `$cmd` arguments, guarding secret reads with `_xt` xtrace suppression, `${VAR:+x}`, and quoted `"${tok}"` redaction.
5. **Conditional helper safety**: Multi-statement helpers invoked via `if ! helper_fn` append `|| return 1` to `mkdir -p` and every command inside the helper.
6. **Error-first pure-ASCII tail & packing budget**: `execution_summary()` computes `err_block` (`<=380`B) + `warn_budget` pure-ASCII `=== WARNINGS (count=N) ===` / `=== ERRORS (exit=N) ===` (`<600`B) at the end of stdout, and combined task raw step scripts stay under `65536` bytes (`place-scripts` `MAX_ARG_STRLEN` headroom).

## Helm OCI Chart Lifecycle Checks

For steps that hydrate and push Helm charts (e.g., `push-release-chart`):

```
BUNDLE_VERSION  ->  SEMVER (cut -d'-' -f1)
                ->  RELEASE_NUM (grep -oE '[0-9]+$')
                ->  OS_SUFFIX (cut -d'-' -f2 | cut -d'.' -f1)
                ->  XY (cut -d'.' -f1,2 | tr '.' '-')
```

- [ ] `HYDRATED_CHART_NAME` matches `.name` in `Chart.yaml`
- [ ] `CHART_VERSION` matches `.version` in `Chart.yaml`
- [ ] `PACKAGE_FILE` equals `${HYDRATED_CHART_NAME}-${CHART_VERSION}.tgz`
- [ ] OS suffix guard handles `rhel9`, `rhel10`, `null`, empty, and legacy formats
- [ ] Cross-step `/tekton/results/*` files are initialized upfront and validated before reading

## Pre-Commit Workflow

1. Edit the pipeline/task YAML (pinning images by `@sha256:` digest)
2. Run offline YAML + `bash -n` validation across `spec.tasks`, `spec.finally`, and `spec.steps`
3. Run `tests/*.sh` suites and confirm zero failures
4. Run `PipelineRun` `spec.pipelineSpec` `oc create --dry-run=server` when cluster access is available
5. Commit with `<type>(<scope>): <description>` and `Generated-by: AI` trailer
