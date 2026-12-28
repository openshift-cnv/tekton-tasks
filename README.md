# tekton-tasks

Tekton `v1` pipelines and tasks for OpenShift Virtualization (CNV) Konflux build, post-release GitOps payload promotion, and Datadog/Slack observability.

## Branch & Directory Layout

- **Active release branch:** `fbc-postrelease` (consumed via Tekton git resolver by all **30** Konflux `ReleasePlan`s in `cnv-fbc-tenant` on `stone-prd-rh01`, and resolved live by **854** `stone-prod-p02` `update-bundle` `ReleasePlan`/`ReleasePlanAdmission` CRs running as `SA/hco-updater-sa` across 17 `v*-openshift-virtualization-tenant` namespaces).
- **`fbc/fbc-post-release.yaml`**: Post-release pipeline (`tasks[get-info].timeout: "30m"` inside the live `2h0m0s` pipeline timeout) for FBC index builds -- handles catalog-only `'dummy'` skips, closed-loop `ManagedPipelineProcessed != True` failure reporting (`notify-datadog` `@919a7bd` `v1.2` + hardened Slack `TaskRun`/`Snapshot`/`Release` fallback), shallow `--depth 1` `3x60s` payload clone retries, bounded `cnv-fbc` fetch retries (`3x60s` strict / `2x30s` best-effort), and `GIT_ASKPASS` + `allow_lane_downgrade`-gated Attempt-1+ lane downgrade protection across 5x jittered idempotent `git fetch --depth 1 origin main` push-race sync updates to `openshift-cnv/cnv-fbc-payloads-new`.
- **`pipelines/update-bundle.yaml`**: HCO bundle snapshot hydration and OCI release chart publishing pipeline.
- **`datadog/send-datadog-notification.yaml`**: Shared Datadog `v1.2` (`919a7bd`, `VMER-2649`) event & `1500`B log-tail notification task.
- **`Docs/`**: Pre-refactor inventories and design documentation (`Docs/fbc-post-release-pre-refactor-inventory.md`).
- **`tests/`**: Offline 4-layer ATDD test suites (`tests/*.sh`, `tests/lib/*`).

See [`AGENTS.md`](AGENTS.md) and `.cursor/rules/` for Resilient Execution Layer contracts (fail-fast `FINAL_EXIT_CODE=""` vs 2 designated fail-safe `FINAL_EXIT_CODE=0` steps, `$?` capture before `{ set +x; }`, kubelet-safe `optional: true` `secretKeyRef` ordering after `value:` with `0` `envFrom`, and Tekton `place-scripts` `MAX_ARG_STRLEN` `<65536`B packing vs `4096B` termination-message result limits).

## Local Validation & Testing

```bash
for test_script in tests/*.sh; do
  bash -n "${test_script}"
  FBC_SKIP_SIBLING_SUITES=1 bash "${test_script}"
done
```

## Pre-Merge Cluster Validation & Rollback

1. **Server-side webhook validation (`stone-prd-rh01`):** Wrap `spec.pipelineSpec` and `spec.taskRunTemplate.serviceAccountName: cnv-fbc-postrelease` in a `PipelineRun` and run `oc create --dry-run=server -n cnv-fbc-tenant -f -`.
2. **Feature-branch governance & waivers:** Obtain `@alraj-creator` PR review sign-off for `VMER-1981` (`ManagedPipelineProcessed != True` Slack alert reversal of `7a43cb5`). `Canary B` is permanently waived per `J8` deprecation (`VMER-53`/`VMER-1822`), live `konflux-default` pod runs are waived under Kueue saturation, `pipelines/update-bundle.yaml` credential leaks are fixed under `VMER-3076` (`GIT_ASKPASS`, `0 envFrom`, ordered `secretKeyRef`, Slack `curl -K - -sS`), and execution-layer parity + `pipelines/README.md:60` cleanup are narrowed to `VMER-2555` (PR #2; see `AGENTS.md` §4).
3. **Post-merge rollback:**
   ```bash
   git fetch origin && git switch -c revert-vmer-2552 origin/fbc-postrelease
   git revert --no-edit -m1 <merge-sha>
   git push -u origin revert-vmer-2552
   ```
