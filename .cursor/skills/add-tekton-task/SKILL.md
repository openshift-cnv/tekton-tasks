---
name: add-tekton-task
description: Guides adding a new Tekton pipeline task step using the Resilient Execution Layer template. Includes timeout table, validation checklist, and exec_action patterns. Use when adding tasks, creating pipeline steps, or implementing new automation.
---

# Add Tekton Task

## Prerequisites

Before adding a task, determine:

1. **Target pipeline** -- `pipelines/update-bundle.yaml`, `fbc/fbc-post-release.yaml`, or new file?
2. **Exit mode** -- Standard fail-fast step (`FINAL_EXIT_CODE=""`) or one of the two explicitly designated non-fatal reporting steps (`FINAL_EXIT_CODE=0`)?
3. **External calls** -- What commands does the step invoke (`git`, `helm`, `kubectl`, `curl`) and what step/task timeout budgets apply?

## Step-by-Step

### 1. Add the task entry with `env:` parameter binding (`VMER-1060`)

Bind all Tekton parameters and context values via container `env:` blocks and pin images by `@sha256:` digest:

```yaml
- name: my-new-task
  timeout: "15m"
  runAfter:
    - <previous-task>
  params:
    - name: SNAPSHOT
      value: "$(params.snapshot)"
    - name: debug
      value: "$(params.debug)"
  taskSpec:
    params:
      - name: SNAPSHOT
        type: string
      - name: debug
        type: string
        default: "false"
    results:
      - name: MY_RESULT
        description: What this result contains
    steps:
      - name: run-logic
        image: <image>@sha256:<digest>
        timeout: "10m"
        env:
          - name: SNAPSHOT
            value: "$(params.SNAPSHOT)"
          - name: DEBUG
            value: "$(params.debug)"
        script: |
          #!/usr/bin/env bash
          # Paste the execution layer template below
```

### 2. Apply the Resilient Execution Layer template

Copy from `.cursor/rules/020-execution-layer-reference.mdc`:

```bash
#!/usr/bin/env bash

# ============================================================
# EXECUTION LAYER
# ============================================================
TEKTON_RESULTS_DIR="${TEKTON_RESULTS_DIR:-/tekton/results}"
SCRIPT_START=$(date +%s)
STEP_DEADLINE=$(( SCRIPT_START + ${STEP_BUDGET_SECS:-510} ))
declare -a ACTION_LOG=() WARN_LOG=() ERROR_LOG=()
FINAL_EXIT_CODE=""

# Define record_warn, record_error, exec_action, run_capture, on_err, and execution_summary
# execution_summary() MUST capture `local script_exit_code=$?` on line 1 BEFORE `{ set +x; } 2>/dev/null`

trap on_err ERR
trap execution_summary EXIT

if [[ "${DEBUG:-false}" == "true" ]]; then set -x; fi

# ============================================================
# RUN LOGIC
# ============================================================
set -eo pipefail

# Initialize all declared /tekton/results/* files upfront before any validation or external call
```

### 3. Wrap external calls with `exec_action` and `run_capture`

| Command Type | Timeout |
|-------------|---------|
| kubectl/oc API calls | 15s-30s via outer OS `timeout` / `run_capture` (never `--request-timeout` on bare in-cluster `kubectl`, which triggers `kubectl v1.27.2` `localhost:8080` bypass) |
| git clone | 60s (shallow `--depth 1`); 120s (full) |
| git fetch/push | 45s-60s |
| helm pull/push | 120s |
| helm lint/package | 30s |
| Registry login / validation | 30s |

Keep `CMD: $cmd` free of credentials by passing exported environment variables inside single-quoted `$cmd` strings and using `GIT_ASKPASS` (`chmod 700`) for Git HTTPS authentication:

```bash
export REPO_URL="https://x-access-token@github.com/openshift-cnv/example.git"
if ! exec_action "Clone repository" 120 'git clone "$REPO_URL" /workspace/repo'; then
  record_error "Clone failed"
  exit 1
fi
```

Use `run_capture` when capturing clean JSON/YAML stdout while isolating stderr, and append `|| return 1` to every statement inside multi-command helpers called via `if ! helper_fn`.

### 4. Write results before exit

```bash
printf '%s' "${VALUE}" > "${TEKTON_RESULTS_DIR}/MY_RESULT"
FINAL_EXIT_CODE=0
exit 0
```

### 5. Add pipeline `debug` parameter

```yaml
params:
  - name: debug
    type: string
    default: "false"
    description: Enable debug mode with verbose output (set -x)
```

## Validation After Adding

1. Offline YAML & `bash -n`: Parse with `yaml.safe_load_all` and run `bash -n` on every step in `spec.tasks`, `spec.finally`, and `spec.steps`
2. Offline test suites: Run `for t in tests/*.sh; do bash -n "$t" && FBC_SKIP_SIBLING_SUITES=1 bash "$t"; done`
3. Server-side schema check: Pipe a `PipelineRun` wrapping `spec.pipelineSpec` to `oc create --dry-run=server -n <tenant-ns> -f -`
4. Verify `runAfter` ordering and upfront result initialization

## Checklist

- [ ] Execution layer header (`SCRIPT_START`, `STEP_DEADLINE`, `ACTION_LOG`, `WARN_LOG`, `ERROR_LOG`, `FINAL_EXIT_CODE=""` or allowed fail-safe `FINAL_EXIT_CODE=0`)
- [ ] `local script_exit_code=$?` captured on line 1 of `execution_summary()` before `{ set +x; } 2>/dev/null`
- [ ] Parameters bound via container `env:` (`${DEBUG:-false}`), with all `optional: true` `secretKeyRef` entries placed strictly after `value:` entries
- [ ] Credential-free `exec_action` / `run_capture` calls + `_xt` xtrace suppression and quoted `"${tok}"` redaction around secrets
- [ ] `|| return 1` on all commands inside helpers called under `if !`
- [ ] All results initialized upfront before any exit path
- [ ] Image pinned with `@sha256:` digest
